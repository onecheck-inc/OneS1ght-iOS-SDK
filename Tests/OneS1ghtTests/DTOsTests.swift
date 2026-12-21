//
//  DTOsTests.swift
//  사양서 §6의 JSON 예시가 DTO로 1:1 매핑되는지 검증 (CodingKeys 없이 snake_case 직결)
//

import XCTest
@testable import OneS1ght

final class DTOsTests: XCTestCase {

    // MARK: 응답 디코딩 — 사양서 예시 그대로

    func testDecodeResVerify() throws {
        let json = #"{ "valid": true, "tenant_code": "onecheck-internal", "positioning_enabled": true }"#
        let res = try JSONDecoder().decode(ResVerify.self, from: Data(json.utf8))
        XCTAssertTrue(res.valid)
        XCTAssertEqual(res.tenant_code, "onecheck-internal")
        XCTAssertTrue(res.positioning_enabled)
    }

    // 좌표 전송 간격(초) — 데모 키만 서버가 준다. 타입이 어긋나도 초기화는 막지 않는다.
    func testDecodeResVerify_uploadInterval() throws {
        let json = #"{ "valid": true, "positioning_enabled": true, "upload_interval_sec": 2 }"#
        let res = try JSONDecoder().decode(ResVerify.self, from: Data(json.utf8))
        XCTAssertEqual(res.upload_interval_sec, 2)

        let wrong = #"{ "valid": true, "positioning_enabled": true, "upload_interval_sec": "2" }"#
        let res2 = try JSONDecoder().decode(ResVerify.self, from: Data(wrong.utf8))
        XCTAssertNil(res2.upload_interval_sec)
        XCTAssertTrue(res2.valid)

        let none = try JSONDecoder().decode(ResVerify.self, from: Data(#"{ "valid": true, "positioning_enabled": true }"#.utf8))
        XCTAssertNil(none.upload_interval_sec)
    }

    func testDecodeResZoneEvent_withTriggers() throws {
        let json = #"""
        { "accepted": true, "event_id": "evt_a1b2c3",
          "triggers": [ { "trigger_id": "act_9f3", "type": "coupon",
                          "payload": { "title": "아메리카노 무료" } } ] }
        """#
        let res = try JSONDecoder().decode(ResZoneEvent.self, from: Data(json.utf8))
        XCTAssertEqual(res.triggers.first?.type, "coupon")
        XCTAssertEqual(res.triggers.first?.payload?["title"], "아메리카노 무료")
    }

    func testDecodeResPositionBulk() throws {
        let res = try JSONDecoder().decode(ResPositionBulk.self,
                                           from: Data(#"{ "accepted_count": 100 }"#.utf8))
        XCTAssertEqual(res.accepted_count, 100)
    }

    // MARK: 요청 인코딩 — snake_case 키·상태 원문 확인

    func testEncodeReqZoneEvent_producesSnakeCaseAndRawStatus() throws {
        let req = ReqZoneEvent(profile_id: "A", visitor_id: "v-20260718-001",
                               floor_id: "F", zone_id: "Z",
                               status: .dwell, occurred_at: "2026-07-18T08:00:00Z",
                               platform_name: "iOS")
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as! [String: Any]
        XCTAssertEqual(obj["status"] as? String, "DWELL")        // enum → 서버 표기
        XCTAssertEqual(obj["occurred_at"] as? String, "2026-07-18T08:00:00Z")
        XCTAssertEqual(obj["profile_id"] as? String, "A")           // snake_case 그대로
    }

    // 점마다 signal — 한 봉투에 신호가 섞여도 점마다 제 값(소문자 "uwb"·"ble")을 싣는다.
    func testEncodePositionPoints_carrySignalPerPoint() throws {
        let req = ReqPositionBulk(profile_id: "A", visitor_id: "v", platform_name: "iOS", points: [
            PositionPoint(floor_id: "F", coordinates: Coordinates(x: 1, y: 2, z: 0), captured_at: "t1", signal: .uwb),
            PositionPoint(floor_id: "F", coordinates: Coordinates(x: 3, y: 4, z: 0), captured_at: "t2", signal: .ble),
        ])
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as! [String: Any]
        XCTAssertNil(obj["signal"], "봉투가 아니라 점에 싣는다")
        let points = try XCTUnwrap(obj["points"] as? [[String: Any]])
        XCTAssertEqual(points.map { $0["signal"] as? String }, ["uwb", "ble"])
    }

    // (c) signal 이 없던 점(옛 SDK·저장해 둔 점)은 깨지지 않고 UWB 로 읽는다 — 서버와 같은 규칙.
    func testDecodePositionPoint_withoutSignal_isUwb() throws {
        let old = #"{ "floor_id": "F", "coordinates": { "x": 1, "y": 2, "z": 0 }, "captured_at": "t1" }"#
        XCTAssertEqual(try JSONDecoder().decode(PositionPoint.self, from: Data(old.utf8)).signal, .uwb)

        let ble = #"{ "floor_id": "F", "coordinates": { "x": 1, "y": 2, "z": 0 }, "captured_at": "t1", "signal": "ble" }"#
        XCTAssertEqual(try JSONDecoder().decode(PositionPoint.self, from: Data(ble.utf8)).signal, .ble)
    }

    func testEncodeReqVerify_omitsNilFields() throws {
        // nil 필드는 JSON 에서 빠져야 한다 (보낸 필드만 갱신 규칙). client 블록은 0.1.24 다음 판에서 없앴다.
        let req = ReqVerify(platform_name: "iOS", app_id: nil)
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as! [String: Any]
        XCTAssertEqual(obj.count, 1)                              // platform_name 하나만
        XCTAssertNil(obj["app_id"])
        XCTAssertNil(obj["client"])
    }
}
