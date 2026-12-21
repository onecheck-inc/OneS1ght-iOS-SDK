//
//  FloorSession.swift
//  측위 세션 — 앱이 측위를 켜고 끄고 이벤트를 받는 인스턴스.
//
//  · 만들 때 인자가 없다 — 층은 setFloorMap 으로 정하거나(선택), 엔진이 BLE 로 찾는다(onFloorDetected).
//  · **싱글턴** — UWB 라디오·판정 엔진·좌표 버퍼가 기기당 하나뿐이라
//    세션이 여럿이면 물리적으로 충돌한다. floorSession() 은 항상 같은 인스턴스를 준다.
//  · 가동 중 setFloorMap 을 다시 부르면 이 세션이 새 층으로 갈아탄다(재생성 불필요).
//  · begin/end 로 이름 지은 이유 — `in` 은 Swift 예약어라 백틱 없이 못 쓰고,
//    enter/exit 는 존 이벤트(onZoneEnter/onZoneExit)와 단어가 겹친다.
//

import Foundation

@MainActor
public final class FloorSession {

    // MARK: - 이벤트 수신

    /// 구역 진입 — 온디바이스 판정 즉시 (서버 왕복 없음)
    public var onZoneEnter: ((Zone) -> Void)?
    /// 구역 이탈
    public var onZoneExit: ((Zone) -> Void)?
    /// 구역 체류 — dwellSeconds 도달 시 1회 (반복 발화 없음 — 서버 시책 중복 방지)
    public var onZoneDwell: ((Zone, TimeInterval) -> Void)?
    /// 실시간 좌표 (도면 로컬 미터) — 지도에 내 위치를 그리는 표준 훅
    public var onPosition: ((Coordinates) -> Void)?
    /// 존 이벤트 서버 응답의 개인화 액션 — (zoneId, [Trigger])
    public var onTriggers: ((String, [Trigger]) -> Void)?

    /// 엔진이 층을 잡았다(층 ID) / 잃었다(`nil`).
    ///
    /// 갱신된 로케이터는 BLE 로 자기 층을 알리므로, 엔진은 `begin()` 뒤 1~2초 안에 층을 스스로 찾는다.
    /// 넘어오는 ID 는 `floors(buildingId:)` 가 주는 `Floor.id` 와 같은 값이다 — 그 층으로 `setFloorMap` 하면 된다.
    /// (0.1.24 까지 README 가 이 콜백을 안내했지만 실제로는 없었다 — 2026-10-02 감사 S6.)
    public var onFloorDetected: ((String?) -> Void)?

    /// 측위 세션이 닫혔다 — `end()` 를 불렀거나(`.ended`), 엔진이 다시 켜지지 않아 SDK 가 닫았다(`.engineFailed`).
    ///
    /// `.engineFailed` 면 `isRunning` 이 false 다 — 원인(권한·Bluetooth 등)을 풀면 `begin()` 으로 다시 연다.
    /// 이 콜백이 없던 동안 SDK 가 세션을 닫아도 앱 화면은 「찾는 중」 에 머물렀다(S6).
    public var onStopped: ((StopReason) -> Void)?

    /// 세션이 닫힌 이유.
    ///
    /// ⚠️ 새 이유가 늘 수 있다 — `switch` 에는 `@unknown default` 를 둘 것.
    public enum StopReason: Equatable, Sendable {
        /// 앱이 `end()` 를 불렀다(또는 `reset()`·키 교체).
        case ended
        /// 엔진이 스스로 꺼졌고 다시 켜지지 않아 SDK 가 세션을 닫았다. `E4001`·`E2003`·`E2004` 등이 함께 남는다.
        case engineFailed
    }

    /// 콘솔에서 무언가 바뀌었다 — 지도를 다시 그리거나 구역을 다시 받을 때 쓴다.
    ///
    /// **SDK 는 이 신호로 아무것도 하지 않는다.** 무엇을 다시 받을지는 앱이 정한다.
    /// 보통은 이렇게 쓴다:
    ///
    /// - `.zonesChanged` / `.resyncNeeded` → `OneS1ght.refreshZones()` 로 구역을 다시 받는다.
    ///   ⚠️ **연속해서 오면 접어라(권장 1초).** 구역을 다시 물릴 때마다 진출입 판정이 처음부터
    ///   시작돼, 접지 않으면 쿠폰이 난사되고 체류 타이머가 매번 초기화된다.
    /// - `.rulesChanged` → **지금 들어가 있는 구역이 있으면 그 구역의 이벤트를 한 번 다시 조회하라.**
    ///   시책을 켜는 경로 중 활성화·연결은 구역을 만들지 않아 판정이 재시작되지 않는다 —
    ///   이 신호를 무시하면 구역 안에 이미 서 있는 사람은 나갔다 들어와야 시책을 받는다.
    ///   서버가 세션별 수신기록으로 중복을 막으므로 몇 번을 조회해도 안전하다.
    public var onConfigChanged: ((ConfigChange) -> Void)?

    // MARK: - 상태

    /// 이 세션이 보고 있는 층 — setFloorMap 이 정한 값. nil 이면 층 미지정.
    public var floor: Floor? { coordinator?.currentFloor }

    /// 측위 가동 중인가
    public var isRunning: Bool { coordinator?.isRunning ?? false }

    // MARK: - 제어

    /// 측위 시작 (매장 진입 시). 어느 방식으로 측위할지는 이때 기기를 보고 한 번 정한다(도중에 바뀌지 않는다).
    ///
    /// - UWB 를 쓸 수 있는 기기(iOS 27 이상 + UWB(DL-TDoA) 지원) → 내장 UWB 측위. **이때 BLE 는 보지 않는다.**
    /// - UWB 를 못 쓰는 기기(iOS 27 미만, 또는 UWB 미지원) → 콘솔에 등록된 고정 BLE 기기가 있으면 BLE 로 간다.
    ///   BLE 스캔으로 층을 찾아 `onFloorDetected` 로 알리고, 그 층에 BLE 전파지도가 있으면 좌표도 낸다(없으면 층만).
    ///   이 경우 구역 이벤트는 아직 나오지 않는다. 등록 기기 목록은 begin 마다 새로 받고, 측위 중에 콘솔에서 바꾸면
    ///   앱을 다시 켜지 않아도 반영된다. Android `FloorSession.begin()` 과 같은 규칙이다.
    /// - UWB 를 못 쓰고 쓸 수 있는 등록 BLE 기기(MAC 이 있는 기기)도 없으면 전과 같은 오류다 — iOS 27 미만 →
    ///   `.osVersionTooLow` · UWB 미지원 → `.deviceNotSupported`.
    /// - throws: .notInitialized / .notIdentified / .deviceNotSupported / .osVersionTooLow
    public func begin() async throws {
        if let blocked = Self.uwbBlockReason() {
            // UWB 를 못 쓰는 기기 — 등록된 고정 BLE 기기가 있을 때만 BLE 로 간다. 없으면 전과 같은 오류다.
            guard let coordinator else { throw blocked }
            // 초기화가 덜 끝났으면(initialize 때 서버가 잠깐 안 됐다) UWB 갈래(begin(provider:))와 같은 순단 회복을 먼저 한다.
            // 못 하면 그 오류를 그대로 던진다(UWB 갈래와 같다). 예전엔 덜 끝난 채 목록을 안 받고 판단해 기기 오류를 던졌다.
            if !coordinator.isPrepared { try await coordinator.prepare() }
            // 켤 때마다 새로 받는다 — 앱을 켜 둔 채(측위는 안 하는 동안) 콘솔에서 바꾼 것도 반영한다. 못 받으면 받아 둔 목록이다.
            // 옛 서버(404)로 적어 둔 것도 begin 때는 다시 묻는다(그새 서버가 올라왔을 수 있다).
            await coordinator.refreshBleAnchorsForBegin()
            // provider 와 같은 거르기로 본다 — 목록이 비지 않아도 쓸 수 있는 기기가 없으면 provider 가 켜자마자 닫는다.
            guard let floors = coordinator.bleAnchorFloors, BleFloorProvider.hasUsableAnchors(floors) else { throw blocked }
            let ble = bleProvider ?? Self.bleProviderFactory()
            bleProvider = ble
            // 앱이 직접 켜는 것 — 받아 둔 전파지도는 버리고 새로 받는다(측위를 끈 동안 콘솔에서 바뀐 맞춤 위치·정북을 놓치지 않게).
            // 배경에 다녀오는 멈춤·켜기는 이 길을 타지 않아 지도를 다시 받지 않는다.
            (ble as? BleFloorProvider)?.forgetRadioMaps()
            try await begin(provider: ble)
            return
        }
        #if os(iOS)
        if #available(iOS 27.0, *) {
            let hub = (builtInProvider as? UwbPositioningProvider) ?? UwbPositioningProvider()
            builtInProvider = hub
            // 라이선스는 begin(provider:) 가 넣는다 — 주입 경로도 같은 대우를 받아야 하므로
            // 한 곳에 모았다. 여기서 또 넣으면 두 자리가 갈라진다.
            // 구역 이벤트도 delegate(didEmit)로 코어를 거쳐 온다 — 어느 provider 로 시작해도 같은 길이다(K14).
            hub.onLog = { level, line in OneS1ght.onDebugLog?(level, line) }   // 엔진 로그 → 표준 디버그 훅
            try await begin(provider: hub)
            return
        }
        #endif
        throw SdkError.deviceNotSupported
    }

    /// 이 기기가 내장(UWB) 측위를 못 쓰는 이유. 쓸 수 있으면 nil.
    ///
    /// ⚠️ 이 가드(iOS 27)는 지우지 말 것. 엔진 공급사가 배포 타깃을 낮춰 주면 그 순간 실제 방어선이 된다.
    ///    시뮬레이터는 여기서 막힌다(UWB 칩 없음) — 테스트는 begin(provider:) 로 Mock 을 넣거나 아래 자리를 바꾼다.
    static func uwbBlockReason() -> SdkError? {
        if let override = uwbBlockOverride { return override }
        #if os(iOS)
        guard #available(iOS 27.0, *) else { return .osVersionTooLow }
        return UwbPositioningProvider.isSupported ? nil : .deviceNotSupported
        #else
        return .deviceNotSupported
        #endif
    }

    /// 테스트 자리 — nil 이면 실제 기기를 본다. `.some(nil)` = UWB 를 쓸 수 있는 기기로, `.some(e)` = 못 쓰는 기기로 친다.
    static var uwbBlockOverride: SdkError?? = nil

    /// UWB 를 못 쓰는 기기에서 begin() 이 만드는 BLE provider(층 탐지 + 전파지도가 있으면 좌표). 테스트는 Mock 을 넣는다.
    static var bleProviderFactory: @MainActor () -> PositioningProvider = { BleFloorProvider.makeDefault() }

    /// 측위 시작 (provider 주입) — 앱이 provider 를 직접 들고 화면에 묶을 때(온보딩 앱) 또는 커스텀 provider.
    /// 구역 콜백·일시정지·onFloorDetected 는 어느 provider 든 같은 길(delegate)로 온다.
    ///
    /// ⚠️ **측위 엔진 라이선스는 여기서 SDK 가 넣는다.** 호스트 앱이 넣을 일이 아니다 —
    ///    고객은 OneS1ght 하나만 붙이고, 그 아래에서 어떤 엔진이 도는지도 그 엔진이
    ///    무슨 키를 요구하는지도 알 필요가 없다. 앱에 그 키를 심게 하는 순간 우리 제품이
    ///    아니라 남의 제품을 노출하는 것이 된다.
    ///    (v0.1.17 까지는 인자 없는 begin() 만 넣어 줘서, provider 를 직접 들고 있는 앱은
    ///     onError(1) 로 떨어졌다.)
    public func begin(provider: PositioningProvider) async throws {
        guard let coordinator else { throw SdkError.notInitialized }
        if !coordinator.isPrepared {
            try await coordinator.prepare()                         // 순단 회복
        } else {
            // prepare() 는 이미 끝났지만 콘솔 키 해석만 실패했을 수 있다(I1) — isPrepared 가
            // 멱등 가드라 prepare() 재호출로는 다시 못 붙는다. 여기서 따로 재시도한다.
            await coordinator.retryKeyResolutionIfNeeded()
        }
        #if os(iOS)
        // ⚠️ 라이선스는 키를 **다시 받은 뒤에** 넣는다. 예전엔 재시도보다 먼저 복사해, 초기화 때 /config 가
        //    실패했다면 재시도가 성공해도 빈 라이선스로 시작했다 — 세션은 「측위 중」, 엔진은 안 뜸(S2).
        //    그래도 비었으면 시작하지 않고 던진다: 키가 없을 때 floor()·setFloorMap() 과 같은 notInitialized 다.
        if #available(iOS 27.0, *), let hub = provider as? UwbPositioningProvider {
            guard let license = coordinator.positioningLicense, !license.isEmpty else {
                coordinator.reportKeyUnavailable(reason: "begin_no_license")
                throw SdkError.notInitialized
            }
            hub.license = license
        }
        #endif
        try await coordinator.start(provider: provider)
    }

    /// 측위 **일시정지** — 좌표 표시·수집·판정만 멈추고 엔진은 계속 돌린다.
    ///
    /// `end()` 와 다르다: end 는 엔진까지 꺼서 층·앵커를 잃고, 다시 `begin()` 하면 앵커를
    /// 처음부터 찾는다. 걷다가 잠깐 끄는 데에는 그게 과하다 — 이 호출은 층 추적을 그대로
    /// 둔 채 좌표만 버리므로 `resume()` 이 즉시 이어진다.
    ///
    /// 쌓인 좌표는 그대로 둔다(버퍼는 살아 있다) — 재개하면 같은 세션이 이어진다.
    /// 백그라운드에 다녀와도 일시정지는 유지된다 — 풀리는 것은 `resume()`·`end()`·`begin()` 뿐이다.
    public func pause() {
        coordinator?.activeProvider?.pause()
    }

    /// 일시정지 해제.
    public func resume() {
        coordinator?.activeProvider?.resume()
    }

    /// 일시정지 중인가.
    public var isPaused: Bool {
        coordinator?.activeProvider?.isPaused ?? false
    }

    /// 측위 종료 + 잔여 좌표 전송. 초기화·층 설정은 유지 → begin 재호출로 재개.
    public func end() async {
        await coordinator?.stop()
    }

    // MARK: - 내부

    /// ZoneEvent → 분리된 콜백. 통짜 enum 을 받던 종전 onZoneEvent 의 후신.
    func dispatch(_ event: ZoneEvent) {
        switch event {
        case .enter(let zone, _):          onZoneEnter?(zone)
        case .exit(let zone, _):           onZoneExit?(zone)
        case .dwell(let zone, let s, _):   onZoneDwell?(zone, s)
        }
    }

    private var coordinator: SessionCoordinator? { OneS1ght.coordinatorRef }
    private var builtInProvider: PositioningProvider?    // 내장 provider 재사용 (재시작 대비)
    /// UWB 를 못 쓰는 기기가 쓰는 BLE provider — 마찬가지로 한 번 만들어 재사용한다.
    private var bleProvider: PositioningProvider?

    /// 테스트 전용 — 재사용하는 provider 를 비운다(싱글턴이라 앞 테스트의 provider 가 남는다). Android `clearForTest()` 자리.
    func clearProvidersForTest() {
        builtInProvider = nil
        bleProvider = nil
    }

    /// 세션 싱글턴 — floorSession() 만 접근.
    static let shared = FloorSession()
    private init() {}
}
