//
//  BleFloorProvider.swift
//  UWB 를 쓸 수 없는 기기에서 BLE 로 「지금 어느 층인가」를 찾고, 그 층에 전파지도가 있으면 좌표도 낸다.
//  Android `BleFloorProvider.kt` 와 같은 동작이다(iOS 가 사양 — 두 플랫폼이 같은 콜백·같은 코드로 보여야 한다).
//
//  · 재료는 콘솔에 등록된 고정 BLE 기기 목록이다(초기화 때 받아 둔 것 — SessionCoordinator.bleAnchorFloors).
//  · 층: 스캔(BleScanner) → 등록 기기인지 가림(BleAnchorMatcher) → 층 고름(BleFloorDetector — 층마다 지정한
//    마스터 기기가 들리면 그 층) → `didDetectFloor` 로 층 ID 를 올린다. UWB 엔진이 층을 올리는 것과 같은 길이다.
//  · 좌표: 층을 잡으면 그 층의 전파지도를 한 번 받아(BleRadioMap) 계산을 돌리고(BlePositionTracker),
//    `didUpdate` 로 도면 좌표를 올린다. 전파지도가 없거나 쓸 수 없는 층은 층만 알리고 그 사실을 한 번 남긴다(E3010).
//  · 좌표 계산이 실패하거나 숫자가 아닌 값을 내도 앱으로 번지지 않는다 — 그 층의 좌표만 끄고(E3010) 층은 계속 알린다.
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

@MainActor
final class BleFloorProvider: PositioningProvider {

    weak var delegate: PositioningProviderDelegate?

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
    ///   - anchors: 지금 세션이 받아 둔 등록 목록 — 시작할 때마다 묻는다(키를 바꾸면 세션이 새로 만들어진다).
    ///   - radioMap: 한 층의 전파지도를 서버에서 받는다(건물 ID·층 ID). 받을 길이 없으면 nil 을 돌려준다.
    ///     이 값이나 `motion` 이 없으면 층까지만 찾는다.
    ///   - motion: 좌표 계산이 쓸 움직임 입력을 새로 만든다.
    init(anchors: @escaping () -> [BleAnchorFloor],
         scanner: BleScanner,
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
    private static let defaultMotion: (() -> MotionSource)? = { CoreMotionPdrTracker() }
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

    /// 받아 둔 전파지도(건물/층) — 층을 잃었다 다시 잡아도 또 받지 않는다. 좌표를 못 내는 층은 nil 로 적어 둔다.
    private var maps: [String: BleRadioMap?] = [:]
    private var mapTask: Task<Void, Never>?
    private var tickLoop: BleTickHandle?
    private var tracker: BlePositionTracker?
    private var trackerMap: BleRadioMap?
    /// 좌표를 계산 중인 층의 번호(floors 순서). 계산 중이 아니면 -1.
    private var trackerFloor = -1

    /// 스캔을 건(다시 건) 시각 — 스캔이 조용히 멈췄는지 보는 기준.
    private var scanStartedMs: Int64 = 0
    private let watchdog = BleScanWatchdog()

    // MARK: - PositioningProvider

    func start() {
        if isRunning { return }
        let list = anchors().filter { !$0.buildingId.isEmpty && !$0.floorId.isEmpty && !$0.anchors.isEmpty }
        if list.isEmpty {
            // 등록된 기기가 없으면 층을 고를 근거가 없다 — 다시 켜 봐도 같다.
            fail(.floorNotDetected, "ble anchors=0", retryable: false)
            return
        }
        floors = list
        matcher = BleAnchorMatcher(floors: list)
        // 층마다 마스터 기기(콘솔에서 지정, 층마다 한 대) — 들리면 그 층으로 바로 정한다.
        detector = BleFloorDetector(anchorCounts: list.map { $0.anchors.count },
                                    masters: list.map { f in f.anchors.firstIndex(where: { $0.isMaster }) ?? -1 })
        heard.removeAll()

        if let failure = startScan() {
            clear()
            // 셋 다 사람이 풀어야 한다(Bluetooth 켜기 · 권한 허용 · 기기) — 다시 켜 보지 않는다.
            fail(failure, "ble scan", retryable: false)
            return
        }

        isRunning = true
        searchingSinceMs = nowMs()
        warnedNotDetected = false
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

    // 일시정지는 좌표를 내보내는 것만 멈춘다 — 스캔과 계산은 계속 돈다(층과 자리를 잃지 않게).
    func pause() { isPaused = true }
    func resume() { isPaused = false }

    // MARK: - 스캔 결과

    private func onAdvert(_ adv: BleAdvert) {
        guard isRunning, adv.rssi != Self.rssiUnknown, let hits = matcher?.match(adv), !hits.isEmpty else { return }
        let now = nowMs()
        for hit in hits {
            detector?.onHit(floor: hit.floor, anchor: hit.anchor, rssi: adv.rssi, nowMs: now)
            heard.insert(Int64(hit.floor) << 32 | Int64(hit.anchor))
            if hit.floor == trackerFloor, let map = trackerMap, let t = tracker {
                let anchor = floors[hit.floor].anchors[hit.anchor]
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
                beginPositioning(floor, floorIndex: floorIndex)
            } else {
                // 잡았던 층의 기기가 더 안 들린다 — 다시 찾는다. 미탐지 알림도 여기서부터 다시 잰다.
                searchingSinceMs = now
                warnedNotDetected = false
                log(.warn, SdkLocalized.text("ble.floorLost"))
                delegate?.provider(self, didDetectFloor: nil)
            }
        }
        if floor == nil, !warnedNotDetected, now - searchingSinceMs >= Self.floorDetectDelayMs {
            // 한 번만 알린다 — 같은 줄이 로그를 덮지 않게.
            warnedNotDetected = true
            delegate?.provider(self, didReport: .floorNotDetected,
                               context: "ble anchors=\(floors.reduce(0) { $0 + $1.anchors.count }) heard=\(heard.count) after=\(Self.floorDetectDelayMs / 1000)s")
        }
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
    private func beginPositioning(_ floor: BleAnchorFloor, floorIndex: Int) {
        guard let fetch = radioMap, let makeMotion = motion else { return }
        let key = floor.buildingId + "/" + floor.floorId
        // nil 로 적어 둔 층 = 좌표를 낼 수 없다(다시 켜기 전까지 다시 걸지 않는다).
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
            let built = await compute { BlePositionTracker(map: map, motion: source) }
            guard !Task.isCancelled, self.isRunning, self.detectedFloor == floor,
                  let t = built as? BlePositionTracker else { return }
            self.startTracker(floor, floorIndex: floorIndex, map: map, tracker: t)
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
                // 다시 받아도 같다 — 이 층은 층만 알린다. 다시 켜기 전까지 한 번만 남긴다(maps 에 nil 로 적어 둔다).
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
    private func startTracker(_ floor: BleAnchorFloor, floorIndex: Int, map: BleRadioMap, tracker t: BlePositionTracker) {
        t.start()
        tracker = t
        trackerMap = map
        trackerFloor = floorIndex
        watchdog.reset()
        log(.info, SdkLocalized.format("ble.positionStart", floor.floorId, map.index.cellCount, map.deviceCount))
        tickLoop = ticker.every(BlePositionTracker.tickMs) { [weak self] in self?.tick(floor) }
    }

    /// 좌표 한 번 — `BlePositionTracker.tickMs` 마다.
    func tick(_ floor: BleAnchorFloor) {
        guard let t = tracker else { return }
        let now = nowMs()
        if let fix = t.tick(nowMs: now) {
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
        // 스캔은 오래 켜 두면 조용히 멈추는 기기가 있다 — 한동안 안 들리거나 오래 돌았으면 다시 건다.
        if watchdog.shouldRestart(nowMs: now, lastAnchorPacketMs: t.lastPacketMs, scanStartedMs: scanStartedMs)
            || watchdog.shouldRefresh(nowMs: now, scanStartedMs: scanStartedMs) {
            restartScan()
        }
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
    /// 다시 켜기 전까지 이 층에서 계산을 다시 걸지 않는다(같은 지도면 같은 자리에서 또 멈춘다).
    private func giveUpPositioning(_ floor: BleAnchorFloor, reason: String) {
        endPositioning()
        maps[floor.buildingId + "/" + floor.floorId] = .some(nil)
        log(.warn, SdkLocalized.format("ble.mapUnavailable", floor.floorId, reason))
        delegate?.provider(self, didReport: .radioMapUnavailable, context: "floor=\(floor.floorId) reason=\(reason)")
    }

    // MARK: - 스캔

    /// 스캔을 건다. 못 걸었으면 그 사유(코드), 걸렸으면 nil.
    private func startScan() -> SdkErrorCode? {
        let started = scanner.start(onAdvert: { [weak self] in self?.onAdvert($0) },
                                    onFailed: { [weak self] in self?.onScanFailed($0) })
        scanStartedMs = nowMs()
        return Self.code(for: started)
    }

    private func restartScan() {
        scanner.stop()
        guard let failure = startScan() else { return }
        // 그 사이 Bluetooth 가 꺼졌거나 권한이 회수됐다 — 처음 켤 때 못 건 것과 같이 다룬다.
        isRunning = false
        clear()
        loseFloor()
        fail(failure, "ble scan restart", retryable: false)
    }

    private func clear() {
        loop?.cancel()
        loop = nil
        matcher = nil
        detector = nil
        endPositioning()
        maps.removeAll()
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
        case .permissionDenied: return .permissionDenied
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
}

/// 스캐너가 없는 환경(맥 빌드)의 자리 — 늘 미지원이다.
@MainActor
final class NoBleScanner: BleScanner {
    func start(onAdvert: @escaping (BleAdvert) -> Void, onFailed: @escaping (BleScanFailure) -> Void) -> BleScanStart {
        .unsupported
    }
    func stop() {}
}
