//
//  ConfigChange.swift
//  콘솔에서 바뀐 것 — 고객사에게 알리는 형태.
//
//  ⚠️ 이벤트는 얇다. "무엇이 바뀌었다"만 오고 값은 오지 않는다(rate_hz 처럼 작은 값은 예외).
//     무엇을 다시 받을지는 고객사가 정한다 — SDK 는 대신 정하지 않는다.
//

import Foundation

/// 콘솔 변경 알림 — `FloorSession.onConfigChanged` 로 전달된다.
///
/// ⚠️ 서버가 이벤트 종류를 늘리면 케이스가 는다 — `switch` 에는 `@unknown default` 를 둘 것.
public enum ConfigChange: Equatable {
    /// 구역이 생기거나 바뀌거나 사라졌다.
    case zonesChanged(floorId: String?)
    /// 층 도면이 바뀌었다.
    case planChanged(floorId: String?)
    /// 시책 상태가 바뀌었다(실행·활성화·연결·중지).
    case rulesChanged(zoneId: String?)
    /// 원격 설정이 바뀌었다. 값이 직접 실려 온다.
    case sdkConfigChanged(rateHz: Int?, logLevel: String?)
    /// 연결이 (재)수립됐거나 이벤트를 놓쳤다 — 그 사이에 무엇이든 바뀌었을 수 있다.
    /// 지금 쓰고 있는 것을 통째로 다시 받아야 한다.
    case resyncNeeded
}

/// BLE 등록 기기·전파지도가 콘솔에서 바뀌었다(`ble.changed`) — **SDK 안에서만 쓴다.**
///
/// 고객사는 BLE 를 모른다(UWB 를 못 쓰는 폰의 측위 재료일 뿐이다). 그래서 공개 `ConfigChange` 에 케이스를 늘리지 않는다 —
/// 늘리면 고객 앱의 빠짐없는 `switch` 가 깨진다. 코디네이터가 받아 등록 목록을 다시 받고 BLE provider 에 알린다.
/// Android `BleChange` 와 같다.
struct BleChange: Equatable {
    enum Kind: Equatable {
        /// 기기 추가·수정·삭제·마스터 변경. (어느 쪽이든 SDK 는 등록 목록과 전파지도를 모두 다시 받는다.)
        case anchors
        /// 전파지도를 다시 올렸거나 그 위치 보정(offset)을 바꿨다.
        case radioMap
    }
    /// 실려 오면 받아 두는 참고값일 뿐이다 — 콘솔은 테넌트 전체로 싣지 않고 보낸다(한 층만 구독한 앱도 다른 층 변경을 받아야
    /// 한다 — BLE 층 탐지는 모든 층을 쓴다). 층을 가려 반영하는 데 쓰지 않는다.
    let buildingId: String?
    /// `buildingId` 와 같다(참고값).
    let floorId: String?
    let kind: Kind
}

/// 프레임 1건의 해석 결과 — 일련번호와(있으면) 변경 내용.
struct LiveSignal {
    let seq: Int?
    let change: ConfigChange?
    /// SDK 안에서만 쓰는 BLE 변경(`ble.changed`). 고객사에게는 가지 않는다 — `change` 는 nil 이다.
    var ble: BleChange? = nil

    /**
     프레임을 신호로 바꾼다. JSON 이 깨졌으면 nil(그 한 건만 버린다).

     ⚠️ **모르는 `event` 타입도 nil 이 아니라 `change == nil` 로 돌려준다.** 서버가 새 타입을
     늘렸을 때 seq 추적이 끊기면 다음 이벤트에서 갭 오탐이 나 불필요한 재동기화가 돈다.
     */
    static func parse(_ frame: SseFrame) -> LiveSignal? {
        guard let raw = frame.data.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any]
        else { return nil }

        let seq = obj["seq"] as? Int
        let floorId = obj["floor_id"] as? String

        switch frame.event {
        case "zones.changed":
            return LiveSignal(seq: seq, change: .zonesChanged(floorId: floorId))
        case "plan.changed":
            return LiveSignal(seq: seq, change: .planChanged(floorId: floorId))
        case "rules.changed":
            let zoneId = obj["zone_id"].map { "\($0)" }
            return LiveSignal(seq: seq, change: .rulesChanged(zoneId: zoneId))
        case "sdk.config.changed":
            return LiveSignal(seq: seq, change: .sdkConfigChanged(rateHz: obj["rate_hz"] as? Int,
                                                                  logLevel: obj["log_level"] as? String))
        case "ble.changed":
            // kind 가 없거나 모르는 값이면 등록 목록으로 본다(SDK 가 하는 일은 어느 쪽이든 같다 — 참고용).
            let kind: BleChange.Kind = (obj["kind"] as? String) == "radio_map" ? .radioMap : .anchors
            return LiveSignal(seq: seq, change: nil,
                              ble: BleChange(buildingId: obj["building_id"] as? String, floorId: floorId, kind: kind))
        default:
            return LiveSignal(seq: seq, change: nil)     // hello 포함 — 기준선만 갱신
        }
    }
}
