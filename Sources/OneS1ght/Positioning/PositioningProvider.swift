//
//  PositioningProvider.swift
//  측위 엔진 주입 계약 — 코어(SessionCoordinator)는 UWB 를 모른다 (결정사항 2)
//
//  내장 구현은 UwbPositioningProvider(외부 측위 엔진 어댑터)다. 커스텀 provider 는 delegate·start()·
//  stop() 만 채우면 되고, 나머지는 전부 기본 구현이 있다(선택 채택).
//  provider 는 delegate 로 좌표·존 판정·층·고장을 올리고, 코어가 서버 계약에 맞춰 전송한다.
//
//  ⚠️ iOS의 UWB(Nearby Interaction)는 포그라운드 전용 — 백그라운드 전환 시
//     SessionCoordinator가 stop+flush, 복귀 시 start 한다 (결정사항 6). 일시정지는 그 사이 유지된다.
//

import Foundation

/// 측위 설정 — 측위 엔진에 주입하는 "콘센트".
///
/// 코어가 setFloorMap 으로 받은 층(로케이터·세션·존)을 여기 담아 apply(config:) 로 꽂는다.
/// 앱이 직접 만들어 넣을 수도 있다(온보딩 앱이 미리보기 층을 그렇게 한다).
public struct PositioningConfig {
    /// 앵커: 짧은주소(UWB MAC 뒤 2바이트, 예: 0xABCD) → 도면 로컬 미터 좌표
    public let anchors: [Int: SIMD3<Double>]
    /// UWB 세션(= networkIdentifier). 층마다 다름
    public let sessionId: Int?
    /// 이 층의 존 — 온디바이스 판정 대상 (비면 판정이 돌지 않는다)
    public let zones: [Zone]
    public init(anchors: [Int: SIMD3<Double>] = [:], sessionId: Int? = nil, zones: [Zone] = []) {
        self.anchors = anchors
        self.sessionId = sessionId
        self.zones = zones
    }
}

/// 측위 통신 진단 — "등록한 로케이터 중 실제로 몇 대의 신호가 잡히고 있나".
///
/// 플랫폼 중립 형태로 둔 이유는 SessionCoordinator 가 iOS 가드 없이 읽어야 하기 때문이다.
/// UWB 어댑터가 들고 있는 값을 이 모양으로 넘겨준다.
///
/// ⚠️ **이 값만으로 고장을 단정하지 않는다.** 앵커 세트는 마스터 1대와 서브 여러 대로 이루어지고,
/// 마스터가 살아 있는 한 서브가 빠져도 측위는 계속된다 — 감도가 떨어질 뿐이다.
/// 그래서 미수신은 에러가 아니라 **유지보수 신호(WARN)** 로 다룬다.
public struct PositioningDiagnostic: Equatable {
    /// 등록된 로케이터 수
    public let registeredCount: Int
    /// 실제로 신호가 잡힌 수
    public let receivedCount: Int
    /// 등록 ∩ 수신 — 좌표를 아는 유효 로케이터
    public let matchedCount: Int
    /// 등록됐는데 신호가 없는 주소
    public let missingAddresses: [Int]
    /// 측위 엔진이 좌표를 실제로 내고 있는가
    public let hasFix: Bool

    /// **앵커 하나하나를 구분해서 답할 수 있는가.**
    ///
    /// ⚠️ 이 값이 없으면 진단이 조용히 죽는다. 앵커별 상태를 못 주는 엔진은
    /// `missingAddresses` 를 항상 비우고 `matchedCount` 를 0 으로 둘 수밖에 없는데,
    /// 그러면 "미수신이 있으면 알린다"·"신호는 잡히는데 좌표가 없으면 알린다" 두 조건이
    /// **구조적으로 성립 불가**가 되어 좌표가 안 나와도 아무 로그가 안 남는다.
    /// 그래서 "모른다"를 0 으로 위장하지 않고 이 플래그로 드러낸다 —
    /// 읽는 쪽(SessionCoordinator)이 질문 자체를 바꿔 물어야 한다.
    public let canAttributePerAnchor: Bool

    public init(registeredCount: Int, receivedCount: Int, matchedCount: Int,
                missingAddresses: [Int], hasFix: Bool,
                canAttributePerAnchor: Bool = true) {
        self.registeredCount = registeredCount
        self.receivedCount = receivedCount
        self.matchedCount = matchedCount
        self.missingAddresses = missingAddresses
        self.hasFix = hasFix
        self.canAttributePerAnchor = canAttributePerAnchor
    }

    /// 로그에 실을 한 줄. 주소는 등록된 표기(0xABCD)를 그대로 쓴다 —
    /// 현장에서 기기 라벨과 대조해야 하는 값이라 형식을 바꾸면 못 찾는다.
    public var missingLabel: String {
        missingAddresses.map { String(format: "0x%04X", $0) }.joined(separator: ",")
    }
}

@MainActor
public protocol PositioningProvider: AnyObject {
    var delegate: PositioningProviderDelegate? { get set }
    func start()
    func stop()

    /// 측위 통신 진단 (선택 채택 — 기본 nil).
    /// 진단을 낼 수 없는 provider(Mock 등)는 구현하지 않으면 된다.
    var positioningDiagnostic: PositioningDiagnostic? { get }

    /// 콘솔 건물·층 ID 반영 (선택 채택 — 기본 no-op). 코어가 setFloorMap 으로 정한 층을 넣는다.
    func apply(buildingId: String, floorId: String)

    /// 측위 설정(앵커·세션·존) 주입 (선택 채택 — 기본 no-op). 가동 중에 불러도 된다(층 전환·구역 갱신).
    func apply(config: PositioningConfig)

    /// **판정 영역이 바뀌었다 — 엔진이 지오펜스를 다시 읽게 하라** (선택 채택 — 기본 no-op).
    ///
    /// `apply(config:)` 로는 안 되기 때문에 따로 있다. 측위 엔진은 지오펜스를 **자기 서버에서**
    /// 받고, 그것을 `start()` 때 **한 번만** 읽는다. 그래서 콘솔에서 구역을 새로 그려도 엔진은
    /// 끝까지 모른다 — 지도에는 보이는데 진입·이탈 판정만 안 나오는, 눈으로는 설명이 안 되는
    /// 상태가 된다(2026-09-10 실기기 확인).
    ///
    /// ⚠️ 엔진에는 영역만 갱신하는 API 가 없다(공개 API 는 start·stop·setListener·버전 뿐).
    ///    그래서 구현은 **엔진을 껐다 켜는 것**이 된다. 부르는 쪽은 이게 공짜가 아님을 알아야
    ///    한다 — 다시 뜨는 동안(실측 1.5초 남짓) 좌표가 끊긴다. 영역이 **실제로 바뀌었을 때만**
    ///    부를 것.
    func reloadGeofences()

    /// 좌표 **소비**만 멈춘다 — 엔진은 계속 돈다(선택 채택 — 기본 no-op).
    ///
    /// `FloorSession.pause()` 가 이걸 부른다. 예전엔 FloorSession 이 내장 provider 로 형변환해서만
    /// 불러, 다른 provider 로 시작한 세션에서는 pause 가 조용히 무시됐다(2026-10-02 감사 K14).
    /// 생명주기 정지·재시작(백그라운드)은 일시정지 상태를 **유지**해야 한다 — 풀리면 앱은 「일시정지」
    /// 인데 좌표·존 이벤트가 다시 나간다(S20).
    func pause()
    /// 일시정지 해제 (선택 채택 — 기본 no-op).
    func resume()
    /// 일시정지 중인가 (선택 채택 — 기본 false).
    var isPaused: Bool { get }
}

public extension PositioningProvider {
    func apply(buildingId: String, floorId: String) {}   // 기본: 무시 (Mock 등)
    func apply(config: PositioningConfig) {}              // 기본: 무시
    var positioningDiagnostic: PositioningDiagnostic? { nil }   // 기본: 진단 없음
    func reloadGeofences() {}                             // 기본: 무시 (엔진이 없는 구현)
    func pause() {}                                       // 기본: 일시정지 없음
    func resume() {}
    var isPaused: Bool { false }
}

/// 배경 전환 직전에 「안에 있던 구역에서 나갔다」(EXIT)를 낼 수 있는 provider — **SDK 내부 전용**.
///
/// 배경에서는 UWB 가 멈춰 엔진이 OUT 을 주지 않는다. 그대로 멈추면 서버에는 ENTER 만 남고, 복귀 후 판정기가
/// 처음부터 시작해 같은 구역의 ENTER 가 EXIT 없이 한 번 더 간다(쿠폰 중복 여지 — 2026-10-03 안드 감사 SP-B15).
/// 코어가 배경 정지 **직전에** 부른다(end() 에서는 부르지 않는다 — 세션이 끝나면 방문도 끝난다).
///
/// ⚠️ 공개 프로토콜(PositioningProvider)에 넣지 않는다 — 고객 provider 의 구현 의무가 늘어난다. 내장 provider 만 채택한다.
/// ⚠️ 일시정지 중이면 아무것도 내지 않는다(안드로이드와 같다) — 일시정지는 구역 이벤트를 막겠다는 약속이다.
@MainActor
protocol ExitsZoneBeforeBackground: AnyObject {
    func exitActiveZoneBeforeBackground()
}

/// 낸 좌표가 어느 신호로 잡은 것인지 밝히는 provider — **SDK 내부 전용**. 코어가 /positioning/logs 점마다 `signal` 로 싣는다.
///
/// 따르지 않는 provider(내장 UWB·앱이 넣은 provider)의 좌표는 UWB 로 본다. BleFloorProvider 만 따른다(.ble).
/// ⚠️ 공개 프로토콜에 넣지 않는다 — 고객 provider 의 구현 의무가 늘어난다(ExitsZoneBeforeBackground 와 같은 이유).
@MainActor
protocol PositioningSignalSource: AnyObject {
    var positioningSignal: PositioningSignal { get }
}

@MainActor
public protocol PositioningProviderDelegate: AnyObject {
    /// 좌표 갱신(측위 fix) — SDK가 다운샘플·버퍼링 → positioning/logs
    func provider(_ p: PositioningProvider, didUpdate coordinates: Coordinates,
                  floorId: String, at capturedAt: Date)
    /// 존 진입/이탈 판정 — SDK가 events/zone 전송 (체류는 기기 안에서만 쓰므로 보내지 않는다)
    func provider(_ p: PositioningProvider, didDetectZone zoneId: String,
                  status: ZoneEventStatus, floorId: String, at occurredAt: Date)
    /// 입장 트리거(빌딩 진입 감지) — 통지만. SDK 는 이걸로 아무것도 하지 않는다(건물·층 조회는 앱의 몫).
    /// 선택 채택 — 기본 no-op.
    func provider(_ p: PositioningProvider, didEnter buildingId: String)

    /// 엔진이 층을 잡았다(층 ID) / 잃었다(nil) — SDK 가 `FloorSession.onFloorDetected` 로 넘긴다.
    /// 선택 채택 — 기본 no-op.
    func provider(_ p: PositioningProvider, didDetectFloor floorId: String?)

    /// 앱에 보일 구역 이벤트(진입·이탈·체류) — SDK 가 `FloorSession.onZoneEnter/Exit/Dwell` 로 넘긴다.
    ///
    /// 서버 전송(`didDetectZone`)과 따로 있는 이유: 앱 콜백에는 존 ID 가 아니라 `Zone` 이 실려야 한다.
    /// 예전엔 FloorSession 이 내장 provider 의 클로저에만 물려 있어, `begin(provider:)` 로 시작하면
    /// 존 콜백이 하나도 안 왔다(K14). 선택 채택 — 기본 no-op.
    func provider(_ p: PositioningProvider, didEmit event: ZoneEvent)

    /// 엔진이 진단 코드를 올린다 — SDK 가 onDebugLog + 서버 로그(E-코드)로 옮긴다.
    ///
    /// 어댑터가 직접 코드를 매길 수 있어야 하는 이유: 엔진 고유의 실패(라이선스 거부·
    /// BLE 꺼짐·층 미탐지)는 코어가 밖에서 볼 방법이 없다. 화면 로그로만 남기면
    /// 콘솔 로그 분석기에 한 줄도 안 올라가 "현장에서 안 됐다"는 말만 남는다.
    /// 선택 채택 — 기본 no-op 이라 Mock 은 구현하지 않아도 된다.
    func provider(_ p: PositioningProvider, didReport code: SdkErrorCode, context: String)

    /// **켜 달라고 했는데 엔진이 스스로 꺼졌다** — 시작이 접혔거나(권한·라이선스·Bluetooth),
    /// 돌다가 엔진 오류로 멈췄다. 부르는 쪽(SDK 코어)이 `stop()` 한 경우에는 오지 않는다.
    ///
    /// 이게 없던 동안 코어는 세션을 "측위 중" 으로 둔 채 몰랐다. 백그라운드 복귀 때 코어가 다시 켠
    /// 엔진이 접히면 앱의 `begin()` 은 "이미 측위 중" 으로 삼켜지고, 앱을 껐다 켜기 전엔 측위가
    /// 돌아오지 않았다(2026-10-02 온보딩 앱 피드백).
    /// - Parameter retryable: 다시 켜 볼 만한가. 권한 거부·Bluetooth 꺼짐·라이선스 거부처럼
    ///   사람이 풀어야 하는 것은 false.
    /// 선택 채택 — 기본 no-op.
    func provider(_ p: PositioningProvider, didStopUnexpectedly retryable: Bool, context: String)
}

public extension PositioningProviderDelegate {
    func provider(_ p: PositioningProvider, didEnter buildingId: String) {}
    func provider(_ p: PositioningProvider, didDetectFloor floorId: String?) {}
    func provider(_ p: PositioningProvider, didEmit event: ZoneEvent) {}
    func provider(_ p: PositioningProvider, didReport code: SdkErrorCode, context: String) {}
    func provider(_ p: PositioningProvider, didStopUnexpectedly retryable: Bool, context: String) {}
}
