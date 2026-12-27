//
//  BleFloorProvider.swift
//  UWB 를 쓸 수 없는 기기에서 BLE 로 「지금 어느 층인가」를 찾고, 그 층에 전파지도가 있으면 좌표도 낸다.
//  Android `BleFloorProvider.kt` 와 같은 동작이다(iOS 가 사양 — 두 플랫폼이 같은 콜백·같은 코드로 보여야 한다).
//
//  · 재료는 콘솔에 등록된 고정 BLE 기기 목록이다(SessionCoordinator.bleAnchorFloors — 초기화·begin 때 받고, 콘솔에서 바뀌면
//    다시 받는다). MAC 을 읽을 수 없는 등록 기기는 맞추지 않는다(BleAnchorMatcher).
//  · 콘솔에서 기기·마스터·전파지도를 바꾸면 앱을 다시 켜지 않아도 반영한다 — 코디네이터가 `ble.changed`·재동기화 때
//    reloadAnchors(radioMaps:) 를 부른다. 스캔은 끊지 않고 가림·층 고름만 새로 만들며, 좌표 계산은 필요할 때만 다시 차린다.
//  · 층: 스캔(BleScanner) → 등록 기기인지 가림(BleAnchorMatcher) → 층 고름(BleFloorDetector — 층마다 지정한
//    마스터 기기가 들리면 그 층) → `didDetectFloor` 로 층 ID 를 올린다. UWB 엔진이 층을 올리는 것과 같은 길이다.
//  · 좌표: 층을 잡으면 그 층의 전파지도를 한 번 받아(BleRadioMap) 계산을 돌리고(BlePositionTracker),
//    `didUpdate` 로 도면 좌표를 올린다. 전파지도가 없거나 쓸 수 없는 층은 층만 알리고 그 사실을 한 번 남긴다(E3010).
//  · 좌표 계산이 실패하거나 숫자가 아닌 값을 내도 앱으로 번지지 않는다 — 그 층의 좌표만 끄고(E3010) 층은 계속 알린다.
//  · 흉내 막기(iOS 만 — [matchByName]): iPhone 은 스캔 MAC 을 주지 않아, 광고에 MAC 이 없는 기기(AN500)는 디바이스 이름으로
//    맞추고 아래 셋으로 지킨다. Android 는 MAC 으로만 맞추므로 셋 다 끈다.
//    ① 층은 그 층 기기 둘 이상(마스터가 있으면 마스터 포함)이 함께 들려야 정한다 — BleFloorDetector(minHeard).
//    ② 같은 디바이스 이름을 폰이 본 서로 다른 기기가 그 이름으로 등록된 기기 수(층을 걸쳐 센 수)보다 많이 함께
//       ([nameConflictWindowMs] 안) 광고하면, 그 이름의 등록 기기는 세션 동안 버린다(층·좌표 둘 다). 한 번 남긴다(E3011 `name=… ids=n`).
//       콘솔은 이름 겹침을 같은 층 안에서만 막는다 — 다른 층에 같은 이름이 정당하게 있으면 그 수만큼은 겹침이 아니다.
//    ③ 전파지도와 계속 크게 어긋나는 기기는 세션 동안 좌표 계산에서 뺀다 — BlePositionTracker. 한 번 남긴다(E3011 `reason=outlier`).
//  · **구역 이벤트는 내지 않는다.**
//  · 전파지도·계산기 준비는 칸 수에 따라 오래 걸린다 — 메인(앱 화면) 밖에서 하고, 끝난 뒤 메인에서 아직 그 층인지 보고 켠다.
//  · 상태는 메인 한 스레드에서만 만진다. 스캔·센서 콜백도 메인으로 온다.
//

import Foundation

/// 되풀이 일을 거는 곳 — 운영은 메인 Task 의 sleep, 테스트는 손으로 돌린다.
@MainActor
protocol BleTicker: AnyObject {
    /// `ms` 마다 `action` 을 부른다. 돌려준 것을 `cancel()` 하면 멈춘다.
    func every(_ ms: Int64, _ action: @escaping @MainActor () -> Void) -> BleTickHandle
}

@MainActor
protocol BleTickHandle: AnyObject { func cancel() }

/// 운영 — 메인 액터 위 Task 가 sleep 하며 부른다.
@MainActor
final class TaskBleTicker: BleTicker {
    private final class Handle: BleTickHandle {
        var task: Task<Void, Never>?
        func cancel() { task?.cancel(); task = nil }
    }

    func every(_ ms: Int64, _ action: @escaping @MainActor () -> Void) -> BleTickHandle {
        let h = Handle()
        h.task = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                if Task.isCancelled { break }
                action()
            }
        }
        return h
    }
}

/// 등록 목록을 다시 읽을 때 받아 둔 전파지도를 어떻게 할지. Android `BleRadioMapReload` 와 같다.
enum BleRadioMapReload: Equatable {
    /// 기기가 바뀐 층의 것만 버린다.
    case keep
    /// 모두 버린다(쓸 수 없다고 적어 둔 층도) — 다음에 그 층을 잡을 때 다시 받는다. 지금 도는 좌표 계산은 그대로 둔다.
    /// 재동기화(재연결·놓친 이벤트) 때 쓴다: 바뀌었는지 모르는데 재연결마다 계산을 다시 차리면 좌표가 끊긴다.
    case forget
    /// 모두 버리고, 잡은 층은 지금 다시 받아 좌표 계산을 새로 시작한다 — `ble.changed` 때 쓴다(무언가 바뀌었다).
    /// 이벤트는 테넌트 전체로 오고 어느 층인지 싣지 않는다 — 층을 가리지 않는다.
    case refetch
}

/// 콘솔에서 바뀐 BLE 등록 기기·전파지도를 스캔을 끊지 않고 반영하는 provider — 코디네이터가 `ble.changed`·재동기화 때 부른다.
/// BleFloorProvider 만 따른다(ExitsZoneBeforeBackground 와 같은 모양). Android `BleAnchorsReloadable` 과 같다.
@MainActor
protocol BleAnchorsReloadable: AnyObject {
    /// 등록 목록을 다시 읽어 반영하고, 받아 둔 전파지도는 `radioMaps` 대로 한다. 돌고 있지 않으면 아무 일도 하지 않는다.
    func reloadAnchors(radioMaps: BleRadioMapReload)
}

@MainActor
final class BleFloorProvider: PositioningProvider, BleAnchorsReloadable, PositioningSignalSource {

    weak var delegate: PositioningProviderDelegate?

    /// 이 provider 가 낸 좌표는 BLE 로 잡은 것이다 — 서버 점마다 `signal: "ble"`.
    let positioningSignal: PositioningSignal = .ble

    /// 진행 로그가 나갈 곳 — SDK 가 표준 디버그 훅에 잇는다.
    var logSink: ((LogLevel, String) -> Void)?

    /// 스캔 중인가.
    private(set) var isRunning = false

    /// 지금 잡은 층. 못 잡았으면 nil.
    private(set) var detectedFloor: BleAnchorFloor?

    private(set) var isPaused = false

    /// 좌표를 계산하는 중인가.
    var isPositioning: Bool { tracker != nil }

    // MARK: - 의존

    private let anchors: () -> [BleAnchorFloor]
    private let scanner: BleScanner
    /// 디바이스 이름으로도 맞추고 흉내 막기(①②③)를 켠다 — iOS 는 켠다(BleAnchorMatcher.matchByNameDefault).
    /// 끄면 Android 와 같은 규칙이다(MAC 으로만 · 막기 없음).
    let matchByName: Bool
    private let ticker: BleTicker
    private let nowMs: () -> Int64
    private let radioMap: ((String, String) async throws -> ResRadioMap?)?
    private let motion: (() -> MotionSource)?
    private let wallClock: () -> Date
    /// 무거운 준비(전파지도·계산기)를 돌릴 곳. 운영은 메인 밖, 테스트는 그 자리에서.
    private let compute: (@escaping @Sendable () -> Any) async -> Any
    /// 전파지도를 다시 받기 전 기다리기(ms). 운영은 진짜 시간, 테스트는 손으로 돌리는 시계.
    private let sleep: (Int64) async -> Void

    /// - Parameters:
    ///   - anchors: 지금 세션이 받아 둔 등록 목록 — 시작할 때와 reloadAnchors 때마다 묻는다(키를 바꾸면 세션이 새로 만들어진다).
    ///   - radioMap: 한 층의 전파지도를 서버에서 받는다(건물 ID·층 ID). 받을 길이 없으면 nil 을 돌려준다.
    ///     이 값이나 `motion` 이 없으면 층까지만 찾는다.
    ///   - motion: 좌표 계산이 쓸 움직임 입력을 새로 만든다.
    ///   - matchByName: 디바이스 이름 맞추기와 흉내 막기(①②③) — 기본은 iOS 값(켬).
    init(anchors: @escaping () -> [BleAnchorFloor],
         scanner: BleScanner,
         matchByName: Bool = BleAnchorMatcher.matchByNameDefault,
         ticker: BleTicker? = nil,
         nowMs: @escaping () -> Int64 = { BleClock.nowMs() },
         radioMap: ((String, String) async throws -> ResRadioMap?)? = nil,
         motion: (() -> MotionSource)? = nil,
         wallClock: @escaping () -> Date = { Date() },
         compute: @escaping (@escaping @Sendable () -> Any) async -> Any = { work in
             await Task.detached(priority: .userInitiated) { work() }.value
         },
         sleep: @escaping (Int64) async -> Void = { ms in try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }) {
        self.anchors = anchors
        self.scanner = scanner
        self.matchByName = matchByName
        self.ticker = ticker ?? TaskBleTicker()
        self.nowMs = nowMs
        self.radioMap = radioMap
        self.motion = motion
        self.wallClock = wallClock
        self.compute = compute
        self.sleep = sleep
    }

    /// 운영 기본 — 지금 세션의 등록 목록 · CoreBluetooth · CoreMotion · 콘솔 전파지도.
    static func makeDefault() -> PositioningProvider {
        #if canImport(CoreBluetooth) && os(iOS)
        let p = BleFloorProvider(
            anchors: { OneS1ght.coordinatorRef?.bleAnchorFloors ?? [] },
            scanner: CoreBluetoothBleScanner(),
            radioMap: { b, f in try await OneS1ght.coordinatorRef?.radioMap(buildingId: b, floorId: f) },
            motion: Self.defaultMotion)
        p.logSink = { level, line in OneS1ght.onDebugLog?(level, line) }
        return p
        #else
        return BleFloorProvider(anchors: { [] }, scanner: NoBleScanner())
        #endif
    }

    #if canImport(CoreMotion) && os(iOS)
    // compassWhileWalking(걷는 동안에도 나침반으로 도면 기준 방향을 다시 맞춤) — iOS 만 켠다.
    private static let defaultMotion: (() -> MotionSource)? = { CoreMotionPdrTracker(compassWhileWalking: true) }
    #else
    private static let defaultMotion: (() -> MotionSource)? = nil
    #endif

    // MARK: - 상태

    private var floors: [BleAnchorFloor] = []
    private var matcher: BleAnchorMatcher?
    private var detector: BleFloorDetector?
    private var loop: BleTickHandle?

    /// 층을 찾기 시작한(또는 잃은) 시각 — 미탐지 알림(E3007)의 기준.
    private var searchingSinceMs: Int64 = 0
    private var warnedNotDetected = false

    /// 이번 스캔에서 한 번이라도 들린 등록 기기(층 번호·기기 번호).
    private var heard = Set<Int64>()

    /// 받아 둔 전파지도(건물/층) — 층을 잃었다 다시 잡아도, 멈췄다 다시 켜도(백그라운드에 다녀와도) 또 받지 않는다.
    /// 좌표를 못 내는 층은 nil 로 적어 둔다. 버리는 것은 reloadAnchors 의 `.forget`·`.refetch` 와 등록 기기가 바뀐 층뿐이다.
    private var maps: [String: BleRadioMap?] = [:]
    private var mapTask: Task<Void, Never>?
    private var tickLoop: BleTickHandle?
    private var tracker: BlePositionTracker?
    private var trackerMap: BleRadioMap?
    /// 좌표를 계산 중인 층의 번호(floors 순서). 계산 중이 아니면 -1.
    private var trackerFloor = -1

    /// 스캔을 건(다시 건) 시각 — 스캔이 조용히 멈췄는지 보는 기준.
    private var scanStartedMs: Int64 = 0
    /// 등록 기기로 맞춘 광고를 마지막으로 받은 시각 — 스캔이 살아 있는지 보는 기준(evaluate). 좌표 계산과 상관없이 잰다.
    private var lastAnchorAdvertMs: Int64 = 0
    private let watchdog = BleScanWatchdog()

    /// 마지막으로 남긴 「MAC 없는 등록 기기」 수 — 같은 수를 되풀이해 남기지 않는다.
    private var warnedWithoutMac = 0

    /// ② 디바이스 이름(BleAnchorMatcher.nameKey)마다 그 이름으로 들린 기기 식별자와 그 마지막 시각 — 이번 세션.
    private var nameSightings: [String: [UUID: Int64]] = [:]
    /// ② 디바이스 이름(nameKey)마다 그 이름으로 등록된 기기 수 — 층을 걸쳐 센다(등록 목록을 읽을 때마다 다시 센다).
    private var registeredPerName: [String: Int] = [:]
    /// ② 이름이 겹쳐 이번 세션 동안 버린 등록 기기(ID). 들려도 층·좌표에 쓰지 않는다.
    private var conflicted = Set<Int64>()
    /// ③ 계속 어긋나 이번 세션 동안 좌표 계산에서 뺀 등록 기기(ID).
    private var outliers = Set<Int64>()

    // MARK: - PositioningProvider

    func start() {
        if isRunning { return }
        let raw = anchors()
        let (list, withoutMac) = Self.usable(raw)
        if list.isEmpty {
            // 등록된 기기가 없으면 층을 고를 근거가 없다 — 다시 켜 봐도 같다.
            fail(.floorNotDetected, "ble anchors=0", retryable: false)
            return
        }
        // 받아 둔 전파지도는 멈췄다 다시 켜도 그대로 쓴다 — 그사이 등록 기기가 바뀐 층의 것만 버린다(그 층의 기기로 차린 지도다).
        keepMaps(from: floors, to: list)
        floors = list
        matcher = BleAnchorMatcher(floors: list, matchByName: matchByName)
        detector = makeDetector(list)
        heard.removeAll()
        nameSightings.removeAll()
        registeredPerName = Self.registeredPerName(raw)
        conflicted.removeAll()
        outliers.removeAll()
        warnedWithoutMac = 0
        warnWithoutMac(withoutMac)

        if let failure = startScan() {
            clear()
            // 넷 다 사람이 풀어야 한다(Bluetooth 켜기 · 권한 허용 · 기기 · 앱 Info.plist) — 다시 켜 보지 않는다.
            fail(failure, ["ble scan", scanStartReason].compactMap { $0 }.joined(separator: " "), retryable: false)
            return
        }

        isRunning = true
        searchingSinceMs = nowMs()
        warnedNotDetected = false
        lastAnchorAdvertMs = 0
        watchdog.reset()
        log(.info, SdkLocalized.format("ble.floorSearch", list.reduce(0) { $0 + $1.anchors.count }, list.count))
        loop = ticker.every(BleFloorDetector.evaluateEveryMs) { [weak self] in self?.evaluate() }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        scanner.stop()
        clear()
        loseFloor()
    }

    /// 받아 둔 전파지도를 모두 버린다 — 앱이 `begin()` 으로 직접 켤 때만 부른다(멈춰 있을 때만). Android `forgetRadioMaps` 와 같다.
    /// 측위를 끈 동안 온 `ble.changed` 는 코디네이터가 버리므로, 그 사이 콘솔에서 전파지도만 바꿨으면(맞춤 위치·정북) 들고 있던
    /// 지도가 옛것이다. 앱이 배경에 다녀오는 멈춤·켜기는 이걸 부르지 않아 지도를 다시 받지 않는다.
    func forgetRadioMaps() {
        guard !isRunning else { return }
        maps.removeAll()
    }

    // 일시정지는 좌표를 내보내는 것만 멈춘다 — 스캔과 계산은 계속 돈다(층과 자리를 잃지 않게).
    func pause() { isPaused = true }
    func resume() { isPaused = false }

    // MARK: - 스캔 결과

    private func onAdvert(_ adv: BleAdvert) {
        guard isRunning, adv.rssi != Self.rssiUnknown, let hits = matcher?.match(adv), !hits.isEmpty else { return }
        let now = nowMs()
        lastAnchorAdvertMs = now   // 스캔이 살아 있다 — 버린 기기(②)의 광고여도 스캔은 돈다
        // ② 이름으로 맞춘 광고(같은 이름이 여러 층에 등록돼 있으면 그 층들 모두 hit)는 이름 하나로 센다.
        if let name = adv.name, let peripheral = adv.peripheralId, hits.contains(where: { $0.byName }) {
            noteNameSighting(name, hits, peripheral, now)
        }
        for hit in hits {
            guard floors.indices.contains(hit.floor), floors[hit.floor].anchors.indices.contains(hit.anchor) else { continue }
            let anchor = floors[hit.floor].anchors[hit.anchor]
            if conflicted.contains(anchor.id) { continue }   // ② 흉내 의심 — 층에도 좌표에도 쓰지 않는다
            detector?.onHit(floor: hit.floor, anchor: hit.anchor, rssi: adv.rssi, nowMs: now)
            heard.insert(Int64(hit.floor) << 32 | Int64(hit.anchor))
            if hit.floor == trackerFloor, let map = trackerMap, let t = tracker {
                t.onPacket(anchorIndex: map.anchorIndex(anchor.id), atMs: adv.atMs, rssi: adv.rssi, nowMs: now)
            }
        }
    }

    /// 층을 다시 고른다 — `BleFloorDetector.evaluateEveryMs` 마다.
    func evaluate() {
        guard let d = detector else { return }
        let now = nowMs()
        let floorIndex = d.evaluate(nowMs: now)
        let floor = floors.indices.contains(floorIndex) ? floors[floorIndex] : nil
        if floor != detectedFloor {
            detectedFloor = floor
            endPositioning()   // 층이 바뀌었거나 잃었다 — 앞 층의 계산은 끝낸다
            if let floor {
                log(.info, SdkLocalized.format("ble.floorDetected", floor.floorId) + (d.byMaster ? " (master)" : ""))
                delegate?.provider(self, didDetectFloor: floor.floorId)
                beginPositioning(floor)
            } else {
                // 잡았던 층의 기기가 더 안 들린다 — 다시 찾는다.
                announceFloorLost(nowMs: now)
            }
        }
        if floor == nil, !warnedNotDetected, now &- searchingSinceMs >= Self.floorDetectDelayMs {
            // 한 번만 알린다 — 같은 줄이 로그를 덮지 않게.
            warnedNotDetected = true
            delegate?.provider(self, didReport: .floorNotDetected,
                               context: "ble anchors=\(floors.reduce(0) { $0 + $1.anchors.count }) heard=\(heard.count) after=\(Self.floorDetectDelayMs / 1000)s")
        }
        // 스캔은 오래 켜 두면 조용히 멈추는 기기가 있다 — 등록 기기가 한동안 안 들리거나 오래 돌았으면 다시 건다.
        // 층·좌표 계산과 상관없이 여기서 본다: 예전엔 좌표 계산(tick) 안에서만 봐, 전파지도가 없는 층·지도를 받는 중·층을
        // 못 잡은 동안에는 멈춘 스캔을 다시 켜지 않았다(2026-12-21 리뷰 ②). 다시 걸다 실패하면 restartScan 이 멈춘다 — 맨 끝에 둔다.
        if watchdog.shouldRestart(nowMs: now, lastAnchorPacketMs: lastAnchorAdvertMs, scanStartedMs: scanStartedMs)
            || watchdog.shouldRefresh(nowMs: now, scanStartedMs: scanStartedMs) {
            restartScan()
        }
    }

    /// ② 디바이스 이름으로 맞춘 광고 — 그 이름을 광고한 기기(폰이 본 식별자)를 이름마다 적어 두고, [nameConflictWindowMs] 안에
    /// 함께 들린 서로 다른 기기가 **그 이름으로 등록된 기기 수(층을 걸쳐 센 수)보다 많으면** 그 이름의 등록 기기를 모두 세션 동안
    /// 버린다. 다른 층에 같은 이름이 정당하게 있으면(콘솔은 같은 층 안에서만 겹침을 막는다) 그 수만큼은 겹침이 아니다.
    /// 주소를 바꿔 가며 광고하는 기기는 식별자가 바뀌어도 옛 것이 곧 조용해지므로 겹침으로 치지 않는다 — **함께** 들릴 때만 센다.
    private func noteNameSighting(_ name: String, _ hits: [BleAnchorMatcher.Hit], _ peripheral: UUID, _ now: Int64) {
        var named: [(hit: BleAnchorMatcher.Hit, anchor: BleAnchor)] = []
        for hit in hits where hit.byName {
            guard floors.indices.contains(hit.floor), floors[hit.floor].anchors.indices.contains(hit.anchor) else { continue }
            named.append((hit, floors[hit.floor].anchors[hit.anchor]))
        }
        guard let first = named.first, named.contains(where: { !conflicted.contains($0.anchor.id) }) else { return }
        let key = BleAnchorMatcher.nameKey(name)
        var seen = (nameSightings[key] ?? [:]).filter { now &- $0.value < Self.nameConflictWindowMs }
        seen[peripheral] = now
        nameSightings[key] = seen
        let registered = Swift.max(registeredPerName[key] ?? 0, named.count)
        guard seen.count > registered else { return }
        nameSightings[key] = nil
        for (hit, anchor) in named {
            conflicted.insert(anchor.id)
            if hit.floor == trackerFloor, let t = tracker, let map = trackerMap { t.exclude(anchorIndex: map.anchorIndex(anchor.id)) }
        }
        log(.warn, SdkLocalized.format("ble.nameConflict", first.anchor.name, seen.count))
        delegate?.provider(self, didReport: .bleDeviceUnverified, context: "name=\(first.anchor.name) ids=\(seen.count)")
    }

    /// 잡았던 층을 잃었다고 알리고 다시 찾는다. 미탐지 알림도 여기서부터 다시 잰다. (층과 계산은 부르는 쪽이 이미 내려놓았다.)
    private func announceFloorLost(nowMs now: Int64) {
        searchingSinceMs = now
        warnedNotDetected = false
        log(.warn, SdkLocalized.text("ble.floorLost"))
        delegate?.provider(self, didDetectFloor: nil)
    }

    /// 스캔이 도중에 죽었다.
    private func onScanFailed(_ failure: BleScanFailure) {
        guard isRunning else { return }
        isRunning = false
        clear()
        loseFloor()
        switch failure {
        case .stopped(let why):
            // Bluetooth 꺼짐 · 권한 회수 · 미지원 — 사람이 풀어야 한다.
            let code = Self.code(for: why) ?? .deviceNotSupported
            delegate?.provider(self, didReport: code, context: "ble scan stopped")
            delegate?.provider(self, didStopUnexpectedly: false, context: "ble scan stopped")
        case .other(let code):
            // 코어가 잠시 뒤 다시 켜 본다.
            delegate?.provider(self, didStopUnexpectedly: true, context: "ble scan failed code=\(code)")
        }
    }

    // MARK: - 좌표

    /// 이 층의 전파지도를 (없으면 받아서) 좌표 계산을 켠다. 좌표를 낼 수 없는 층이면 아무 일도 하지 않는다.
    private func beginPositioning(_ floor: BleAnchorFloor) {
        guard let fetch = radioMap, let makeMotion = motion else { return }
        let key = Self.key(floor)
        // nil 로 적어 둔 층 = 좌표를 낼 수 없다(목록·전파지도를 다시 읽기 전까지 다시 걸지 않는다 — maps 주석).
        if let cached = maps[key], cached == nil { return }
        let compute = self.compute
        mapTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let cached: BleRadioMap?? = self.maps[key]
            let map: BleRadioMap
            if let c = cached, let ready = c {
                map = ready
            } else if let loaded = await self.loadMap(fetch, floor: floor, key: key) {
                map = loaded
            } else {
                return
            }
            if Task.isCancelled { return }
            let source = makeMotion()
            let excludeOutliers = self.matchByName   // ③ — iOS 만 켠다
            let built = await compute {
                // snapAfterStart(켠 직후 약 3초는 점을 바로 붙임) · omniMapOnly(네 방향 평균 지도만 씀)
                // · fastWalkCap(걷는 동안 점의 속도 한도를 올림) — iOS 만 켠다.
                BlePositionTracker(
                    map: map, motion: source, excludeOutliers: excludeOutliers,
                    snapAfterStart: true, omniMapOnly: true, fastWalkCap: true
                )
            }
            guard !Task.isCancelled, self.isRunning, self.detectedFloor == floor,
                  let t = built as? BlePositionTracker else { return }
            self.startTracker(floor, map: map, tracker: t)
        }
    }

    /// 전파지도를 받아 계산 모양으로 바꾼다. 못 쓰는 층이면 그 사실을 남기고 nil. 통신·서버 문제면 층을 잡고 있는 동안 다시 받는다.
    private func loadMap(_ fetch: (String, String) async throws -> ResRadioMap?, floor: BleAnchorFloor,
                         key: String) async -> BleRadioMap? {
        var announcedRetry = false
        while !Task.isCancelled {
            var outcome: BleRadioMap.Outcome?   // nil = 잠깐의 통신·서버 문제
            do {
                if let res = try await fetch(floor.buildingId, floor.floorId) {
                    let anchors = floor.anchors
                    outcome = await compute { BleRadioMap.from(res, anchors: anchors) } as? BleRadioMap.Outcome
                } else {
                    outcome = .unusable(reason: "no session")
                }
            } catch ApiError.network {
                outcome = nil
            } catch ApiError.server {
                outcome = nil
            } catch is CancellationError {
                return nil
            } catch {
                // 옛 서버(404)·권한 밖의 층·읽을 수 없는 응답 — 다시 받아도 같다. 사유는 종류 이름만 남긴다.
                outcome = .unusable(reason: Self.errorName(error))
            }
            guard isRunning, detectedFloor == floor else { return nil }
            switch outcome {
            case nil:
                if !announcedRetry {
                    announcedRetry = true
                    log(.warn, SdkLocalized.format("ble.mapFetchRetry", floor.floorId))
                }
                await sleep(Self.mapRetryMs)
            case .unusable(let reason)?:
                // 다시 받아도 같다 — 이 층은 층만 알린다. 목록·전파지도를 다시 읽기 전까지 한 번만 남긴다(maps 에 nil 로 적어 둔다).
                maps[key] = .some(nil)
                log(.warn, SdkLocalized.format("ble.mapUnavailable", floor.floorId, reason))
                delegate?.provider(self, didReport: .radioMapUnavailable, context: "floor=\(floor.floorId) reason=\(reason)")
                return nil
            case .ready(let map)?:
                maps[key] = .some(map)
                return map
            }
        }
        return nil
    }

    /// 차려 둔 계산기를 켠다(센서 등록 — 메인). 켜다 실패하면 이 층은 층만 알린다.
    /// 층 번호는 켜는 이때 찾는다 — 전파지도를 받는 사이 등록 목록이 바뀌어(reloadAnchors) 번호가 밀렸을 수 있다.
    private func startTracker(_ floor: BleAnchorFloor, map: BleRadioMap, tracker t: BlePositionTracker) {
        guard let floorIndex = floors.firstIndex(of: floor) else { t.stop(); return }
        // 이번 세션에서 버린 기기(② 이름 겹침 · ③ 계속 어긋남)는 새 계산에도 넣지 않는다.
        for anchor in floor.anchors where conflicted.contains(anchor.id) || outliers.contains(anchor.id) {
            t.exclude(anchorIndex: map.anchorIndex(anchor.id))
        }
        t.start()
        tracker = t
        trackerMap = map
        trackerFloor = floorIndex
        log(.info, SdkLocalized.format("ble.positionStart", floor.floorId, map.index.cellCount, map.deviceCount))
        tickLoop = ticker.every(BlePositionTracker.tickMs) { [weak self] in self?.tick(floor) }
    }

    /// 좌표 한 번 — `BlePositionTracker.tickMs` 마다.
    func tick(_ floor: BleAnchorFloor) {
        guard let t = tracker else { return }
        let now = nowMs()
        let fix = t.tick(nowMs: now)
        for index in t.drainOutliers() { reportOutlier(floor, anchorIndex: index) }
        if let fix {
            // 숫자가 아닌 좌표는 앱·서버로 내보내지 않는다. 한 번 깨진 계산은 저절로 돌아오지 않는다.
            guard fix.x.isFinite, fix.y.isFinite else {
                giveUpPositioning(floor, reason: "calc non-finite")
                return
            }
            // 높이는 재지 않는다 — 0 으로 둔다.
            if !isPaused {
                delegate?.provider(self, didUpdate: Coordinates(x: fix.x, y: fix.y, z: 0), floorId: floor.floorId,
                                   at: wallClock())
            }
        }
        // 스캔 감시는 여기서 하지 않는다 — evaluate 가 provider 가 받은 광고로 본다(두 번 다시 걸지 않게).
    }

    /// ③ 계산기가 계속 어긋나는 기기를 뺐다 — 이번 세션 동안 빼 두고 한 번 남긴다.
    private func reportOutlier(_ floor: BleAnchorFloor, anchorIndex: Int) {
        guard let map = trackerMap, let anchor = floor.anchors.first(where: { map.anchorIndex($0.id) == anchorIndex }),
              !outliers.contains(anchor.id) else { return }
        outliers.insert(anchor.id)
        log(.warn, SdkLocalized.format("ble.outlierExcluded", anchor.name))
        delegate?.provider(self, didReport: .bleDeviceUnverified, context: "name=\(anchor.name) reason=outlier")
    }

    private func endPositioning() {
        mapTask?.cancel()
        mapTask = nil
        tickLoop?.cancel()
        tickLoop = nil
        let t = tracker
        tracker = nil
        trackerMap = nil
        trackerFloor = -1
        t?.stop()
    }

    /// 좌표 계산이 쓸 수 없는 값을 냈다 — 앱을 죽이지 않고 이 층의 좌표만 끈다. 층은 계속 알린다.
    /// 목록·전파지도를 다시 읽기 전까지 이 층에서 계산을 다시 걸지 않는다(같은 지도면 같은 자리에서 또 멈춘다).
    private func giveUpPositioning(_ floor: BleAnchorFloor, reason: String) {
        endPositioning()
        maps[Self.key(floor)] = .some(nil)
        log(.warn, SdkLocalized.format("ble.mapUnavailable", floor.floorId, reason))
        delegate?.provider(self, didReport: .radioMapUnavailable, context: "floor=\(floor.floorId) reason=\(reason)")
    }

    // MARK: - 콘솔 변경 반영 (BleAnchorsReloadable)

    /// 콘솔에서 등록 기기(추가·수정·삭제·마스터)나 전파지도가 바뀌었다 — **스캔을 끊지 않고** 반영한다.
    ///
    /// · 등록 목록을 `anchors()` 에서 다시 읽어 가림·층 고름을 새로 만든다. 남은 기기의 최근 세기와 층 판정은 이어 간다
    ///   (BleFloorDetector.carryOver) — 바뀐 마스터는 다음 판정부터 쓴다.
    /// · 잡은 층이 목록에서 사라졌으면 층을 잃은 것으로 알린다(`didDetectFloor(nil)`). 층은 남았는데 그 층의 기기가
    ///   바뀌었으면 층은 그대로 두고 좌표 계산만 새로 차린다(전파지도도 다시 받는다 — 옛 기기로 만든 지도라서).
    /// · 받아 둔 전파지도는 `radioMaps` 대로 한다(BleRadioMapReload). 버릴 때는 쓸 수 없다고 적어 둔 층도 버린다(새로 올렸을
    ///   수 있다). `.refetch` 면 잡은 층의 좌표 계산을 끝내고 전파지도를 다시 받아 새로 시작한다.
    /// · 목록이 비었으면 처음 켤 때 기기가 없는 것과 같이 멈춘다(`ble anchors=0`).
    func reloadAnchors(radioMaps: BleRadioMapReload = .keep) {
        guard isRunning else { return }
        let raw = anchors()
        let (list, withoutMac) = Self.usable(raw)
        if list.isEmpty {
            isRunning = false
            scanner.stop()
            clear()
            loseFloor()
            fail(.floorNotDetected, "ble anchors=0", retryable: false)
            return
        }
        warnWithoutMac(withoutMac)
        registeredPerName = Self.registeredPerName(raw)
        var restart = false
        if list != floors { restart = replaceFloors(with: list) }
        if radioMaps != .keep { maps.removeAll() }
        if radioMaps == .refetch { restart = true }
        if restart, let floor = detectedFloor {
            endPositioning()
            beginPositioning(floor)
        }
    }

    /// 새 등록 목록으로 갈아 끼운다. 돌려주는 값 = 잡은 층의 좌표 계산을 새로 차려야 하는가(그 층의 기기가 바뀌었다).
    private func replaceFloors(with list: [BleAnchorFloor]) -> Bool {
        let old = floors
        // 옛 층 번호(같은 건물·층 ID) · 옛 기기 번호(같은 ID·MAC·디바이스 이름 — 같은 신호원)를 새 번호마다 찾는다.
        var oldIndexByKey: [String: Int] = [:]
        for (i, f) in old.enumerated() where oldIndexByKey[Self.key(f)] == nil { oldIndexByKey[Self.key(f)] = i }
        var floorOf = [Int](repeating: BleFloorDetector.NONE, count: list.count)
        var anchorOf: [[Int]] = []
        for (nf, floor) in list.enumerated() {
            guard let of = oldIndexByKey[Self.key(floor)] else {
                anchorOf.append([Int](repeating: BleFloorDetector.NONE, count: floor.anchors.count))
                continue
            }
            floorOf[nf] = of
            let oldAnchors = old[of].anchors
            anchorOf.append(floor.anchors.map { a in
                oldAnchors.firstIndex { $0.id == a.id && $0.mac == a.mac && $0.name == a.name } ?? BleFloorDetector.NONE
            })
        }
        let fresh = makeDetector(list)
        if let d = detector { fresh.carryOver(from: d, floorOf: floorOf, anchorOf: anchorOf) }
        var nextHeard = Set<Int64>()
        for (nf, row) in anchorOf.enumerated() where floorOf[nf] >= 0 {
            for (na, oa) in row.enumerated() where oa >= 0 && heard.contains(Int64(floorOf[nf]) << 32 | Int64(oa)) {
                nextHeard.insert(Int64(nf) << 32 | Int64(na))
            }
        }
        keepMaps(from: old, to: list)
        floors = list
        matcher = BleAnchorMatcher(floors: list, matchByName: matchByName)
        detector = fresh
        heard = nextHeard
        log(.info, SdkLocalized.format("ble.anchorsReloaded", list.reduce(0) { $0 + $1.anchors.count }, list.count))

        guard let current = detectedFloor else { return false }
        guard let next = list.first(where: { Self.key($0) == Self.key(current) }) else {
            // 잡았던 층이 목록에서 지워졌다 — 층을 잃은 것으로 알리고 다시 찾는다.
            detectedFloor = nil
            endPositioning()
            announceFloorLost(nowMs: nowMs())
            return false
        }
        detectedFloor = next
        if next.anchors != current.anchors { return true }
        // 그대로인 층 — 앞에 층이 끼거나 빠져 번호만 바뀌었을 수 있다.
        if tracker != nil, let index = list.firstIndex(of: next) { trackerFloor = index }
        return false
    }

    /// 받아 둔 전파지도는 기기가 그대로인 층의 것만 남긴다 — 지도는 그 층의 등록 기기로 차린 것이다(같은 건물·층 ID 의 첫 층끼리 본다).
    private func keepMaps(from old: [BleAnchorFloor], to list: [BleAnchorFloor]) {
        var oldByKey: [String: BleAnchorFloor] = [:]
        for f in old where oldByKey[Self.key(f)] == nil { oldByKey[Self.key(f)] = f }
        var kept: [String: BleRadioMap?] = [:]
        for f in list {
            let key = Self.key(f)
            if let o = oldByKey[key], o.anchors == f.anchors, let cached = maps[key] { kept[key] = cached }
        }
        maps = kept
    }

    /// MAC 을 읽을 수 없는 등록 기기가 있으면 그 수를 한 번 남긴다(콘솔에서 MAC 을 넣어야 쓰인다).
    private func warnWithoutMac(_ count: Int) {
        guard count > 0, count != warnedWithoutMac else { return }
        warnedWithoutMac = count
        log(.warn, SdkLocalized.format("ble.anchorsWithoutMac", count))
    }

    /// 이 등록 목록으로 BLE 측위를 켤 수 있는가 — [usable] 로 거른 층이 하나라도 있다. begin() 이 provider 를 고르기 전에
    /// 본다(provider 와 같은 거르기 — 따로 두면 begin 은 BLE 로 갔는데 provider 는 켜자마자 닫는 일이 생긴다).
    static func hasUsableAnchors(_ raw: [BleAnchorFloor]) -> Bool {
        !usable(raw).floors.isEmpty
    }

    /// 쓸 수 있는 등록 목록 — 건물·층 ID 가 있고 MAC 을 읽을 수 있는 기기가 한 대라도 있는 층만 남긴다.
    /// MAC 없는 기기는 층 안에 그대로 둔다(맞추지만 않는다 — 전파지도가 디바이스 이름을 쓴다). 두 번째 값 = MAC 없는 기기 수.
    /// start()·reloadAnchors()·begin()(hasUsableAnchors) 이 모두 이 하나로 거른다.
    static func usable(_ raw: [BleAnchorFloor]) -> (floors: [BleAnchorFloor], withoutMac: Int) {
        var withoutMac = 0
        let list = raw.filter { f in
            guard !f.buildingId.isEmpty, !f.floorId.isEmpty else { return false }
            let macs = f.anchors.filter { BleAnchorMatcher.parseMac($0.mac) != nil }.count
            withoutMac += f.anchors.count - macs
            return macs > 0
        }
        return (list, withoutMac)
    }

    /// ② 디바이스 이름(nameKey)마다 그 이름으로 등록된 서로 다른 기기 수 — 층을 걸쳐, MAC 이 없는 기기도 센다(맞추지 않을 뿐
    /// 같은 이름으로 광고는 한다). 이름이 빈 기기는 이름으로 맞추지 않으므로 세지 않는다.
    private static func registeredPerName(_ raw: [BleAnchorFloor]) -> [String: Int] {
        var ids: [String: Set<Int64>] = [:]
        for floor in raw {
            for anchor in floor.anchors {
                let key = BleAnchorMatcher.nameKey(anchor.name)
                if !key.isEmpty { ids[key, default: []].insert(anchor.id) }
            }
        }
        return ids.mapValues { $0.count }
    }

    /// 층마다 마스터 기기(콘솔에서 지정, 층마다 한 대) — 들리면 그 층으로 바로 정한다.
    /// ① (iOS) 층마다 함께 들렸어야 하는 기기 수 = min(2, 그 층에서 맞출 수 있는(MAC 있는) 기기 수).
    private func makeDetector(_ list: [BleAnchorFloor]) -> BleFloorDetector {
        BleFloorDetector(anchorCounts: list.map { $0.anchors.count },
                         masters: list.map { f in f.anchors.firstIndex(where: { $0.isMaster }) ?? BleFloorDetector.NONE },
                         minHeard: matchByName
                            ? list.map { f in min(2, f.anchors.filter { BleAnchorMatcher.parseMac($0.mac) != nil }.count) }
                            : nil)
    }

    private static func key(_ floor: BleAnchorFloor) -> String { floor.buildingId + "/" + floor.floorId }

    // MARK: - 스캔

    /// 스캔을 건다. 못 걸었으면 그 사유(코드), 걸렸으면 nil.
    private func startScan() -> SdkErrorCode? {
        let started = scanner.start(onAdvert: { [weak self] in self?.onAdvert($0) },
                                    onFailed: { [weak self] in self?.onScanFailed($0) })
        scanStartedMs = nowMs()
        if started == .usageDescriptionMissing {
            // 앱 설정 문제 — 앱이 고쳐야 한다. 스캔은 걸지 않았다(걸었으면 iOS 가 앱을 끝냈다).
            log(.error, SdkLocalized.text("uwb.err9"))
            scanStartReason = "reason=info_plist_missing key=\(BleBluetoothUsage.key)"
        } else {
            scanStartReason = nil
        }
        return Self.code(for: started)
    }

    /// 마지막으로 스캔을 못 건 까닭(오류 문맥에 붙인다). 없으면 nil.
    private var scanStartReason: String?

    private func restartScan() {
        scanner.stop()
        guard let failure = startScan() else { return }
        // 그 사이 Bluetooth 가 꺼졌거나 권한이 회수됐다 — 처음 켤 때 못 건 것과 같이 다룬다.
        isRunning = false
        clear()
        loseFloor()
        fail(failure, "ble scan restart", retryable: false)
    }

    /// 스캔에 딸린 것을 거둔다. 받아 둔 전파지도(maps)는 그대로 둔다 — 다시 켤 때 또 받지 않게(maps 주석).
    private func clear() {
        loop?.cancel()
        loop = nil
        matcher = nil
        detector = nil
        endPositioning()
    }

    private func loseFloor() {
        guard detectedFloor != nil else { return }
        detectedFloor = nil
        delegate?.provider(self, didDetectFloor: nil)
    }

    private func fail(_ code: SdkErrorCode, _ context: String, retryable: Bool) {
        delegate?.provider(self, didReport: code, context: context)
        delegate?.provider(self, didStopUnexpectedly: retryable, context: context)
    }

    private func log(_ level: LogLevel, _ line: String) { logSink?(level, line) }

    static func code(for start: BleScanStart) -> SdkErrorCode? {
        switch start {
        case .ok: return nil
        case .bluetoothOff: return .bluetoothOff
        case .permissionDenied, .usageDescriptionMissing: return .permissionDenied
        case .unsupported: return .deviceNotSupported
        }
    }

    private static func errorName(_ error: Error) -> String {
        if let api = error as? ApiError {
            switch api {
            case .notFound: return "NotFound"
            case .forbidden: return "Forbidden"
            case .invalidKey: return "InvalidKey"
            case .unprocessable: return "Unprocessable"
            case .decoding: return "Decoding"
            case .server: return "Server"
            case .network: return "Network"
            }
        }
        return String(describing: type(of: error))
    }

    // MARK: - 상수

    /// 스캔을 켰는데 이만큼 지나도록 층이 안 잡히면 E3007 을 남긴다(UWB 쪽과 같은 20초).
    static let floorDetectDelayMs: Int64 = 20_000
    /// 스캔이 세기를 모를 때 주는 값.
    static let rssiUnknown = 127
    /// 전파지도를 못 받았을 때(통신·서버 문제) 다시 받아 보기까지.
    static let mapRetryMs: Int64 = 10_000
    /// ② 같은 디바이스 이름을 서로 다른 기기 둘이 이 안(ms)에 함께 광고하면 겹침으로 본다.
    static let nameConflictWindowMs: Int64 = 10_000
}

/// 스캐너가 없는 환경(맥 빌드)의 자리 — 늘 미지원이다.
@MainActor
final class NoBleScanner: BleScanner {
    func start(onAdvert: @escaping (BleAdvert) -> Void, onFailed: @escaping (BleScanFailure) -> Void) -> BleScanStart {
        .unsupported
    }
    func stop() {}
}
