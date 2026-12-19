//
//  SdkErrorCode.swift
//  로그 코드 — 앱 로그·콘솔 로그 분석기·트러블슈팅 문서가 같은 값을 가리키게 하는 표식.
//
//  · 사람이 읽는 문구는 언어·표현이 바뀌지만 코드는 안 바뀐다. 고객 문의가 들어왔을 때
//    "E2003" 하나로 원인을 특정할 수 있어야 한다.
//  · **서버로는 코드와 문맥만 보낸다.** 문구는 콘솔이 관리자 화면 언어로 렌더링한다 —
//    로그를 읽는 사람은 기기 사용자가 아니라 관리자라, 기기 언어를 따르면 일본 사용자의
//    에러가 일본어로 쌓여 한국인 관리자가 읽게 된다.
//  · 앞 한 자리 = 계열. 새 코드는 계열 안에서 뒤 번호만 늘린다 —
//    **한 번 쓴 번호는 재사용하지 않는다**(옛 로그의 의미가 바뀌면 안 된다).
//
//      1xxx  초기화·인증      앱 개발자 / 테넌트 관리자
//      2xxx  기기·권한        최종 사용자
//      3xxx  공간·설정        테넌트 관리자 (콘솔·공간 서비스)
//      4xxx  측위             테넌트 관리자 (현장 하드웨어)
//      5xxx  전송             앱 개발자 / 통합 관리자
//
//  ## 등급 기준 (0.1.19 재정의)
//
//  **글자(E/I)는 계열이고, 등급(level)은 알람 세기다. 둘은 별개 축이다.**
//  `SdkError` 로 던져지는 여섯(E1001·E1003·E1004·E2001·E2002·E3001)은 앱 입장에서 "호출이
//  진행되지 않았다"라 E 번호를 유지해야 한다 — 그렇다고 관리자에게 전부 ERROR 로
//  보일 이유는 없다.
//
//   · ERROR — 고장났거나 사람이 고쳐야 한다. 연동 실수·통신 실패·설정 누락으로 기능이 죽음.
//   · WARN  — 계속 동작하지만 알아야 한다. 일부 기능만 못 쓰거나, 확인이 필요한 상태.
//   · INFO  — 그냥 사실이다. 고칠 것이 없다.
//
//  ⚠️ **정상 상태를 ERROR 로 찍지 말 것.** 미지원 기기·꺼 둔 설정·구역 없는 층은 고장이
//     아니다. 정상 경로에서 매번 울리는 ERROR 는 그 코드의 의미를 잃게 만들고, 진짜
//     고장을 그 소음 속에 묻는다. 0.1.18 까지 실제로 그랬다.
//

import Foundation

/// 로그 레벨 — 서버가 ERROR·WARN·INFO·LOG 네 단계로 정규화한다.
public enum SdkLogLevel: String, Sendable {
    case error = "ERROR"
    case warn  = "WARN"
    case info  = "INFO"
}

/// SDK 가 남기는 에러의 식별 코드.
///
/// ⚠️ 코드는 늘어난다 — `switch` 에는 `@unknown default` 를 둘 것.
public enum SdkErrorCode: String, Sendable, CaseIterable {

    // MARK: 1xxx — 초기화·인증

    /// initialize 없이 다른 API 를 호출했다.
    case notInitialized      = "E1001"
    /// SDK 키가 무효하거나 폐기됐다 (401). 재시도해도 소용없다.
    /// 측위 엔진의 라이선스 오류(엔진 1·10)는 여기가 아니라 E1007 이다(2026-10-03~, 안드 감사 SP-B9).
    case invalidKey          = "E1002"
    /// 키는 유효하나 테넌트에서 측위가 꺼져 있다.
    case positioningDisabled = "E1003"
    /// identify(profileId:) 없이 측위를 시작하려 했다.
    case notIdentified       = "E1004"
    // E1005 · E1006 은 0.1.17 까지 쓰던 키 폴백 코드다. 앱이 키를 넘기는 경로 자체가
    // 사라져 더는 발생하지 않는다 — 과거 로그 해석을 위해 콘솔 코드집에는 남겨 둔다.
    /// 측위 키를 못 구했다 — 콘솔에 없거나 조회에 실패했다. buildings()/floors()/
    /// zones() 는 빈 배열로, floor()/locators()/setFloorMap() 은 notInitialized 로 떨어진다 —
    /// isInitialized 는 true 인 채로. 관리자가 콘솔 로그 분석기에서 반드시 봐야 하는 자리다.
    /// 측위 엔진이 그 키(라이선스)를 거부하거나 비어 있다고 할 때(엔진 오류 1·10)도 이 코드다 —
    /// 예전엔 E1002 라 멀쩡한 SDK 키를 의심하게 했다(2026-10-03, 안드 감사 SP-B9).
    case keyUnavailable      = "E1007"

    // MARK: 2xxx — 기기·권한

    /// iOS 27 미만. OS 업데이트로 해결된다.
    case osVersionTooLow     = "E2001"
    /// UWB(DL-TDoA) 칩이 없다. iPhone 12 이상 필요.
    /// 엔진이 「Bluetooth 미지원 기기」(오류 3 + `unsupported on this device`)라고 할 때도 이 코드다 —
    /// 설정 안내로 풀리지 않아 권한 거부(E2003)와 가른다(2026-10-03, 안드 감사 SP-B9).
    case deviceNotSupported  = "E2002"
    /// 사용자가 측위 권한을 거부했다. 앱에서 재요청 불가 — 설정 앱으로 안내해야 한다.
    case permissionDenied    = "E2003"
    /// Bluetooth 가 **꺼져 있다**(권한은 허용). 제어 센터·설정에서 켜면 풀린다 — 권한 거부(E2003)와
    /// 할 일이 달라 코드를 나눴다. 엔진은 둘 다 오류 3 으로 주고 메시지(`powered off`)로만 가른다.
    case bluetoothOff        = "E2004"

    // MARK: 3xxx — 공간·설정

    /// 층 미지정 — 지금은 `setFloorMap(floor)` 를 건물 문맥 없이 불렀을 때(`SdkError.floorNotSet`)의 코드다
    /// (2026-10-03~, 안드로이드와 같다).
    ///
    /// ⚠️ 층 없이 측위를 **시작**하는 것으로는 내보내지 않는다(0.2.0~) — 정상 경로라 시작할 때마다 콘솔 로그를
    /// 덮었다. 그때는 화면 로그에만 INFO 문구로 남는다. 층을 끝내 못 찾으면 E3007.
    ///
    /// **WARN 이다(0.1.19~).** 예전에는 ERROR 였다 — 앱이 층을 고르던 시절에는 층 없이
    /// begin 하는 것이 곧 실수였기 때문이다. 지금은 엔진이 BLE 로 층을 스스로 찾으므로
    /// **층 없이 시작하는 것이 정상 경로**다(엔진은 begin 해야 돌고, 돌아야 층을 찾는다).
    /// 정상 경로에서 매번 울리는 ERROR 는 그 코드의 의미를 잃게 만든다.
    case floorNotSet         = "E3001"
    /// 층에 로케이터가 등록되어 있지 않다.
    case locatorsMissing     = "E3002"
    /// 층에 UWB 세션(networkIdentifier)이 없다. 측위 시작 불가.
    case sessionIdMissing    = "E3003"
    /// 층에 존이 하나도 없다 — 좌표는 쌓이지만 진출입 이벤트가 나오지 않는다. (WARN)
    case zonesEmpty          = "E3004"
    /// 로케이터 **조회 자체가 실패**했다(통신·서버·404). 층에 로케이터가 없는 것(E3002)과 다르다 —
    /// 그쪽은 "안 깔았다", 이쪽은 "못 받았다" 라서 확인할 곳이 현장이 아니라 연동·네트워크다.
    /// ⚠️ 도면·존 표시는 막지 않는다. 지도는 그대로 뜨고 측위만 못 한다.
    case locatorsFetchFailed = "E3006"
    /// 측위를 켰는데 **층을 찾지 못했다**. 엔진은 BLE 광고로 층을 고르므로, 이 코드는
    /// "앵커가 BLE 를 안 뿌리거나 · 펌웨어가 낮거나 · 그 층에 있지 않다"를 가리킨다.
    /// E3001(층 미지정)과 다르다 — 그쪽은 앱이 안 고른 것이고, 이쪽은 골라줄 층을 못 찾은 것이다. (WARN)
    case floorNotDetected    = "E3007"
    /// 엔진이 잡은 층과 콘솔에서 지정한 층이 **다르다**. 서버로 가는 floor_id 가 엔진 값이라,
    /// 어긋난 채로 두면 좌표·존 이벤트가 콘솔이 모르는 층에 쌓인다.
    case floorIdMismatch     = "E3008"
    /// 엔진이 준 영역 이름에 대응하는 콘솔 존이 없다 — 그 영역의 진출입이 서버로 가지 않는다.
    /// 이름이 유일한 연결고리라(엔진 이벤트에 존 ID 가 없다) 여기가 끊기면 시책이 안 돈다. (WARN)
    case zoneMappingFailed   = "E3009"
    /// 층은 BLE 로 잡았는데 **그 층의 BLE 전파지도가 없거나 쓸 수 없다** — 좌표는 나오지 않고 층만 알린다(UWB 를 못 쓰는 폰).
    /// 고장이 아니다(아직 전파지도를 만들지 않은 층일 수 있다). 사유는 문맥의 `reason` 에 실린다. Android E3010 과 같다. (WARN)
    case radioMapUnavailable = "E3010"
    /// 등록 BLE 기기를 **믿을 수 없다** — 흉내 또는 MAC 변경 의심. 그 기기는 맞추지 않거나(세션 동안) 계산에서 뺀다.
    /// 두 플랫폼이 다 낸다. 사유는 문맥에 실린다:
    /// · iOS `name=<디바이스 이름> ids=<n>` — 같은 디바이스 이름을 폰이 본 서로 다른 기기 둘 이상이 함께 광고했다(흉내 의심).
    /// · iOS `name=<디바이스 이름> reason=outlier` — 그 기기 세기가 전파지도와 계속 크게 어긋난다(옮겨졌거나 흉내).
    /// · Android `name=<디바이스 이름> reason=mac_mismatch heard=<MAC>` — 디바이스 이름은 같은데 등록 MAC 과 다른 주소로
    ///   들린다(재부팅 등으로 MAC 이 바뀌었거나 흉내).
    /// Android E3011 과 같다. (WARN)
    case bleDeviceUnverified = "E3011"

    // E3005 는 쓰지 않는다. v0.1.14 에서 "층에 도면 없음"에 잠깐 붙였다가 v0.1.15 에서
    // 거뒀다 — 도면이 없는 층은 **정상 구성**이라(산업 현장은 올릴 도면이 아예 없다)
    // 오류 계열에 있을 값이 아니었다. 지금은 정보 코드 I3002 다(아래 SdkInfoCode).
    // 번호는 재사용하지 않는다 — 옛 로그의 뜻이 바뀌면 안 된다.

    // MARK: 4xxx — 측위

    /// NISession 이 무효화됐다 (권한 외 사유).
    case uwbSessionFailed    = "E4001"
    /// 로케이터 신호는 잡히는데 좌표가 산출되지 않는다 — 등록 좌표와 실제 배치 불일치 의심.
    case noPositionFix       = "E4002"
    /// 등록된 로케이터 중 일부가 수신되지 않는다 — 전원·배치 확인 필요. (WARN)
    case locatorNotReceived  = "E4003"
    /// 측위 엔진의 영역 판정이 실패했다. 좌표는 계속 나오고 그 회차 판정만 버려진다. (WARN)
    case areaJudgeFailed     = "E4004"

    // MARK: 5xxx — 전송

    /// 네트워크 실패 (오프라인·타임아웃).
    case network             = "E5001"
    /// 서버 5xx.
    case server              = "E5002"
    /// 페이로드가 서버 계약과 맞지 않는다 (422). 대개 SDK·서버 버전 불일치.
    case unprocessable       = "E5003"
    /// 다른 테넌트의 자원에 접근했다 (403).
    case forbidden           = "E5004"
    /// 응답 JSON 이 예상 형태와 다르다.
    case decoding            = "E5005"
    /// 미전송 좌표가 버려졌다 (인메모리 버퍼 — 앱 종료·복구 불가 실패).
    case pendingDropped      = "E5006"

    /// 기본 레벨 — 위 "등급 기준" 참고. 번호가 아니라 **알람 세기**를 정하는 자리다.
    public var level: SdkLogLevel {
        switch self {
        // 계속 동작하지만 알아야 하는 것.
        //
        // ⚠️ 기기 미지원(E2001·E2002)을 INFO 까지 내리지 말 것. 관리자에게는 고칠 것이
        //    없어 보이지만 **앱 개발자에게는 할 일이 있다**(안내 화면을 띄우는 것). 콘솔
        //    코드집이 "INFO 는 조치를 갖지 않는다"를 불변식으로 두고 있어, INFO 로 내리면
        //    그 조치 문구를 함께 버려야 한다. ERROR 만 벗기면 목적은 이미 달성된다.
        case .osVersionTooLow,      // 기기가 못 하는 것이지 고장이 아니다
             .deviceNotSupported,   // 위와 같다
             .zonesEmpty,           // 구역이 없는 층 — 지도는 그대로 뜬다
             .locatorNotReceived,   // 일부 미수신 — 좌표는 나온다
             .pendingDropped,       // 미전송 좌표 유실
             .floorNotDetected,     // BLE 로 층을 아직 못 찾음
             .zoneMappingFailed,    // 이름이 안 맞아 이벤트 한 건이 버려짐
             .radioMapUnavailable,  // 전파지도 없는 층 — 층은 알린다
             .bleDeviceUnverified,  // 그 기기만 버린다 — 측위는 이어 간다
             .areaJudgeFailed,      // 그 회차 판정만 버려짐
             .floorNotSet,          // 층 없이 시작 — BLE 흐름에서는 정상 경로
             .positioningDisabled,  // 테넌트가 **일부러** 꺼 둔 설정
             .permissionDenied,     // 사용자가 거부 — 설정에서 풀 수 있다
             .bluetoothOff,         // 꺼 둔 것 — 켜면 풀린다
             .locatorsMissing,      // 아직 설치 전인 층일 수 있다. 지도는 정상
             .sessionIdMissing:     // 위와 같은 계열
            return .warn

        // 나머지는 진짜 실패다 — 연동 실수(E1001·E1004), 무효 키(E1002),
        //
        // ⚠️ E4002 noPositionFix 는 완화 대상이 아니다. "구역 밖이면 정상 아니냐" 로
        //    내리려다 기존 테스트에 걸렸는데, 그 판단이 틀렸다 — 이 코드는 **신호가
        //    3대 이상 잡히는데도** 좌표가 안 나올 때만 발화한다(matched >= 3). 3대
        //    미만은 일부러 제외돼 있다. 즉 "들리는데 못 푼다" = 등록 좌표와 실제 배치가
        //    어긋난 진짜 고장이다.
        // 설정 누락으로 측위 전체가 죽음(E1007), 조회·세션 실패(E3006·E4001),
        // 엉뚱한 층에 데이터가 쌓임(E3008), 통신·서버(E5001~E5005).
        default:
            return .error
        }
    }

    /// 사람이 읽는 한 줄 설명 — `onDebugLog` 에만 쓴다(서버로는 코드만 간다).
    public var summary: String {
        switch self {
        case .notInitialized:      return "SDK 가 초기화되지 않음"
        case .invalidKey:          return "SDK 키 무효 또는 폐기"
        case .positioningDisabled: return "테넌트에서 측위 비활성"
        case .notIdentified:       return "프로필 미연결"
        case .keyUnavailable:      return "측위 키를 못 구함 또는 엔진이 거부"
        case .osVersionTooLow:     return "iOS 버전 미달"
        case .deviceNotSupported:  return "측위 미지원 기기 (UWB·Bluetooth)"
        case .permissionDenied:    return "측위 권한 거부"
        case .bluetoothOff:        return "Bluetooth 꺼짐"
        case .floorNotSet:         return "층 미지정"
        case .locatorsMissing:     return "층에 로케이터 없음"
        case .sessionIdMissing:    return "층에 UWB 세션 없음"
        case .zonesEmpty:          return "층에 존 없음"
        case .locatorsFetchFailed: return "로케이터 조회 실패 (지도는 정상)"
        case .floorNotDetected:    return "층 미탐지 (BLE 로 층을 못 찾음)"
        case .floorIdMismatch:     return "엔진 층과 콘솔 층 불일치"
        case .zoneMappingFailed:   return "영역 이름에 맞는 콘솔 존 없음"
        case .radioMapUnavailable: return "층에 BLE 전파지도 없음"
        case .bleDeviceUnverified: return "BLE 기기 확인 실패 — 흉내 또는 MAC 변경 의심"
        case .uwbSessionFailed:    return "UWB 세션 실패"
        case .noPositionFix:       return "좌표 미산출"
        case .locatorNotReceived:  return "로케이터 일부 미수신"
        case .areaJudgeFailed:     return "영역 판정 실패"
        case .network:             return "네트워크 실패"
        case .server:              return "서버 오류"
        case .unprocessable:       return "요청 형식 불일치"
        case .forbidden:           return "권한 없는 자원 접근"
        case .decoding:            return "응답 해석 실패"
        case .pendingDropped:      return "미전송 좌표 유실"
        }
    }
}

/// 세션 추적용 정보 코드 — 에러가 아니다.
/// 이게 있어야 "언제 어느 층에서 세션을 열었는데 좌표가 안 나왔다"를 코드 없이 추적할 수 있다.
public enum SdkInfoCode: String, Sendable, CaseIterable {
    case initialized   = "I1001"   // 초기화 완료
    case identified    = "I1002"   // 프로필 연결
    case floorSet      = "I3001"   // 층 지정
    case planMissing   = "I3002"   // 층에 도면 없음 — 지도만 배경 없이 그린다(측위는 정상)
    case positioningOn = "I4001"   // 측위 시작
    case positioningOff = "I4002"  // 측위 종료
    case rateApplied   = "I5001"   // 전송 주기 적용 (기본값과 다를 때만)

    public var summary: String {
        switch self {
        case .initialized:    return "초기화 완료"
        case .identified:     return "프로필 연결"
        case .floorSet:       return "층 지정"
        case .planMissing:    return "층에 도면 없음 (측위는 정상)"
        case .positioningOn:  return "측위 시작"
        case .positioningOff: return "측위 종료"
        case .rateApplied:    return "전송 주기 적용"
        }
    }
}

// MARK: - 로그 코드 공통 (SDK 내부)

/// 오류 코드·정보 코드를 한 report() 로 남기기 위한 공통 모양(감사 K9).
protocol LogCode {
    var rawValue: String { get }
    /// 서버(콘솔 로그 분석기)에 실을 등급
    var serverLevel: SdkLogLevel { get }
    var summary: String { get }
}

extension SdkErrorCode: LogCode {
    var serverLevel: SdkLogLevel { level }
}

extension SdkInfoCode: LogCode {
    var serverLevel: SdkLogLevel { .info }
}

extension SdkLogLevel {
    /// 화면 로그(onDebugLog) 등급 — 서버 등급과 같은 세기로 맞춘다.
    var logLevel: LogLevel {
        switch self {
        case .error: return .error
        case .warn:  return .warn
        case .info:  return .info
        }
    }
}

// MARK: - 기존 에러 타입 → 코드

public extension SdkError {
    var code: SdkErrorCode {
        switch self {
        case .notInitialized:      return .notInitialized
        case .notIdentified:       return .notIdentified
        case .positioningDisabled: return .positioningDisabled
        case .deviceNotSupported:  return .deviceNotSupported
        case .osVersionTooLow:     return .osVersionTooLow
        case .floorNotSet:         return .floorNotSet
        }
    }
}

public extension ApiError {
    var code: SdkErrorCode {
        switch self {
        case .invalidKey:    return .invalidKey
        case .forbidden:     return .forbidden
        case .notFound:      return .unprocessable   // 404 는 대개 계약 불일치
        case .unprocessable: return .unprocessable
        case .server:        return .server
        case .network:       return .network
        case .decoding:      return .decoding
        }
    }
}
