//
//  SessionCoordinatorTests.swift
//  라이프사이클 통합 — prepare(초기화)/start(가동) 분리 + Mock 프로바이더 + 스텁 서버
//

import XCTest
@testable import OneS1ght

@MainActor
final class SessionCoordinatorTests: XCTestCase {

    var provider: MockPositioningProvider!

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        provider = MockPositioningProvider()
    }

    private func makeCoordinator(flushThreshold: Int = 100) -> SessionCoordinator {
        Fixture.coordinator(flushThreshold: flushThreshold)
    }

    /// prepare + start 한 번에 (개별 단계는 아래 전용 테스트에서)
    private func makeStarted(flushThreshold: Int = 100) async throws -> SessionCoordinator {
        try await Fixture.started(provider, flushThreshold: flushThreshold)
    }

    /// 경로별 canned 응답 (기본 세트)
    private func routeDefaults(floorStatus: Int = 200) {
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/auth/verify") {
                return (200, Data(#"{ "valid": true, "tenant_code": "t", "positioning_enabled": true }"#.utf8))
            }
            if path.hasSuffix("/config") {
                return (200, Data("{}".utf8))
            }
            if path.hasSuffix("/positioning/buildings") {
                return (200, Data(#"""
                { "synced_at": "s", "buildings": [
                  { "building_id": "B1", "name": "금정역 skv1", "store_id": 3,
                    "floors": [ { "floor_id": "F", "name": "F" } ] } ] }
                """#.utf8))
            }
            if path.contains("/positioning/floors/") {
                if floorStatus == 404 { return (404, Data(#"{ "detail": "no zones" }"#.utf8)) }
                return (200, Data(#"""
                { "floor_id": "F", "building_id": null, "name": "F", "synced_at": "s",
                  "zones": [], "anchors": [] }
                """#.utf8))
            }
            if path.hasSuffix("/events/zone") {
                return (200, Data(#"""
                { "accepted": true, "event_id": "e1",
                  "triggers": [ { "trigger_id": "a1", "type": "coupon",
                                  "payload": { "title": "무료커피" } } ] }
                """#.utf8))
            }
            if path.hasSuffix("/positioning/logs") {
                return (200, Data(#"{ "accepted_count": 99 }"#.utf8))
            }
            return (500, Data())
        }
    }

    // prepare: verify 만. "세션 가능" 확정, 측위는 아직 안 돎.
    // 건물·층 조회는 prepare 의 책임이 아니다 — buildings()/loadFloor() 로 분리돼 있다.
    func testPrepare_verifiesKeyOnly() async throws {
        routeDefaults()
        let c = makeCoordinator()
        try await c.prepare()

        XCTAssertTrue(c.isPrepared)                              // 세션 가능
        XCTAssertFalse(provider.isRunning)                       // 측위는 아직
        // buildings 는 부르지 않는다 — /config 는 prepare() 가 키 해석을 위해 더한 호출(Task 5),
        // /positioning/ble-anchors 는 UWB 를 못 쓰는 폰이 층을 찾을 등록 BLE 기기 목록(2026-12-19, Android 와 같다)
        XCTAssertEqual(StubURLProtocol.requests.map(\.path),
                       ["/api/sdk/v1/auth/verify", "/api/sdk/v1/config", "/api/sdk/v1/positioning/ble-anchors"])
        // verify 는 키 검증만 — 클라이언트 정보를 싣지 않는다
        let body = try JSONSerialization.jsonObject(
            with: XCTUnwrap(StubURLProtocol.requests[0].body)) as? [String: Any]
        XCTAssertNil(body?["client"])
    }

    // start: provider 가동. consent 가 사라져 verify 재호출도 없어졌다.
    func testStart_afterPrepare_runsWithoutExtraVerify() async throws {
        routeDefaults()
        let c = try await makeStarted()

        XCTAssertTrue(provider.isRunning)
        XCTAssertTrue(c.visitorId.hasPrefix("v-"))
        // 층 미선택 상태 — SDK 가 임의로 건물·층을 고르지 않는다 (호스트가 loadFloor 를 부를 때까지)
        XCTAssertNil(provider.appliedBuildingId)
        XCTAssertNil(provider.appliedFloorId)
        // verify 는 prepare 의 1회뿐 — 동의 기록 목적의 재호출이 사라졌다
        let verifies = StubURLProtocol.requests.filter { $0.path.hasSuffix("/auth/verify") }
        XCTAssertEqual(verifies.count, 1)
        await c.stop()
    }

    // prepare 없이 start → notInitialized
    func testStart_withoutPrepare_throwsNotInitialized() async {
        routeDefaults()
        let c = makeCoordinator()
        do {
            try await c.start(provider: provider)
            XCTFail("notInitialized여야 함")
        } catch let e as SdkError {
            XCTAssertEqual(e, .notInitialized)
        } catch { XCTFail("SdkError여야 함") }
        XCTAssertFalse(provider.isRunning)
    }

    // 인증 게이팅 — identify 없이 start: 수집 미시작 (서버 요청도 안 나감)
    func testStart_withoutIdentify_doesNotStartCollection() async throws {
        routeDefaults()
        let c = makeCoordinator()
        try await c.prepare()
        let requestsAfterPrepare = StubURLProtocol.requests.count

        do {
            try await c.start(provider: provider)
            XCTFail("notIdentified여야 함")
        } catch let e as SdkError {
            XCTAssertEqual(e, .notIdentified)
        } catch { XCTFail("SdkError여야 함") }

        XCTAssertFalse(provider.isRunning)                        // 측위 미가동
        XCTAssertEqual(StubURLProtocol.requests.count, requestsAfterPrepare)  // 추가 요청 0
    }

    // positioning_enabled=false → prepare부터 실패 (세션 불가를 미리 앎)
    func testPrepare_positioningDisabled() async {
        StubURLProtocol.handler = { _ in
            (200, Data(#"{ "valid": true, "tenant_code": "t", "positioning_enabled": false }"#.utf8))
        }
        let c = makeCoordinator()
        do {
            try await c.prepare()
            XCTFail("positioningDisabled여야 함")
        } catch let e as SdkError {
            XCTAssertEqual(e, .positioningDisabled)
        } catch { XCTFail("SdkError여야 함") }
        XCTAssertFalse(c.isPrepared)
    }

    // positioning_enabled=false 라도 관련 키(Google Maps 등)는 받아 둬야 한다 — 그 키는
    // 측위와 무관하다. resolveKeysFromConsole() 을 positioningDisabled 가드보다 먼저 태우는
    // 순서가 지켜지는지 확인한다(I5, §3.2 "부분 실패해도 200").
    func testPrepare_positioningDisabled_stillResolvesConsoleKeys() async {
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/auth/verify") {
                return (200, Data(#"""
                { "valid": true, "tenant_code": "t", "positioning_enabled": false }
                """#.utf8))
            }
            if path.hasSuffix("/config") {
                return (200, Data(#"""
                { "google_map_key": "AIza_disabled", "geo_partner_key": "gpk_disabled" }
                """#.utf8))
            }
            return (200, Data("{}".utf8))
        }
        let c = makeCoordinator()
        do {
            try await c.prepare()
            XCTFail("positioningDisabled여야 함")
        } catch let e as SdkError {
            XCTAssertEqual(e, .positioningDisabled)
        } catch { XCTFail("SdkError여야 함") }

        XCTAssertEqual(c.googleMapKey, "AIza_disabled", "측위가 꺼져도 지도 키는 받아야 한다")
        XCTAssertEqual(c.spaceServiceKey, "gpk_disabled")
    }

    // 존 판정 → events/zone 전송 (바디 검증) → triggers 호스트 콜백
    func testZoneEvent_sendsAndDeliversTriggers() async throws {
        routeDefaults()
        let c = try await makeStarted()

        let got = expectation(description: "triggers")
        c.onTriggers = { zoneId, triggers in
            XCTAssertEqual(zoneId, "Z1")
            XCTAssertEqual(triggers.first?.payload?["title"], "무료커피")
            got.fulfill()
        }
        provider.simulateZone("Z1", status: .enter, floorId: "F")
        await fulfillment(of: [got], timeout: 2)

        let zoneReq = StubURLProtocol.requests.first { $0.path.hasSuffix("/events/zone") }
        let body = try JSONDecoder().decode(ReqZoneEvent.self, from: XCTUnwrap(zoneReq?.body))
        XCTAssertEqual(body.zone_id, "Z1")
        XCTAssertEqual(body.status, .enter)
        XCTAssertEqual(body.visitor_id, c.visitorId)
        await c.stop()
    }

    // 좌표: 층설정 lazy 로드 + 임계(2건) 도달 시 자동 벌크 전송 (봉투 검증)
    func testPositions_bufferAndAutoFlushAtThreshold() async throws {
        routeDefaults()
        let c = try await makeStarted(flushThreshold: 2)

        // capturedAt 을 1초 간격으로 — 기본 4Hz(=0.25초) 다운샘플을 둘 다 통과한다.
        // 같은 시각으로 몰아 넣으면 두 번째가 솎여 버퍼가 임계에 닿지 않는다.
        let t0 = Date()
        provider.simulatePosition(Coordinates(x: 1, y: 2, z: 0), floorId: "F", at: t0)
        provider.simulatePosition(Coordinates(x: 3, y: 4, z: 0), floorId: "F",
                                  at: t0.addingTimeInterval(1))

        await waitUntil { StubURLProtocol.requests.contains { $0.path.hasSuffix("/positioning/logs") } }

        let logReq = StubURLProtocol.requests.first { $0.path.hasSuffix("/positioning/logs") }
        let body = try JSONDecoder().decode(ReqPositionBulk.self, from: XCTUnwrap(logReq?.body))
        XCTAssertEqual(body.points.count, 2)
        XCTAssertEqual(body.points[0].coordinates, Coordinates(x: 1, y: 2, z: 0))
        XCTAssertEqual(body.visitor_id, c.visitorId)
        XCTAssertEqual(body.profile_id, "pf_8a3c")
        await c.stop()
    }

    // MARK: - 점마다 측위 신호(signal) — 콘솔과 맞춘 값 "uwb" | "ble" (2026-12-20)

    /// 보낸 /positioning/logs 첫 요청의 points[].signal 을 JSON 원문 그대로 읽는다(디코더의 기본값에 기대지 않게).
    private func sentSignals() throws -> [String?] {
        let logReq = StubURLProtocol.requests.first { $0.path.hasSuffix("/positioning/logs") }
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(logReq?.body)) as? [String: Any]
        let points = try XCTUnwrap(body?["points"] as? [[String: Any]])
        return points.map { $0["signal"] as? String }
    }

    // (a) UWB 쪽 provider(내장 UWB·앱이 넣은 provider — Mock 이 그 자리)가 낸 점 → "signal":"uwb" 를 늘 싣는다.
    func testPositions_fromUwbSideProvider_sendSignalUwb() async throws {
        routeDefaults()
        let c = try await makeStarted(flushThreshold: 100)
        let t0 = Date()
        provider.simulatePosition(Coordinates(x: 1, y: 2, z: 0), floorId: "F", at: t0)
        provider.simulatePosition(Coordinates(x: 3, y: 4, z: 0), floorId: "F", at: t0.addingTimeInterval(1))

        await c.stop()

        XCTAssertEqual(try sentSignals(), ["uwb", "uwb"])
    }

    // (b) BLE provider(BleFloorProvider)가 낸 점 → "signal":"ble".
    func testPositions_fromBleProvider_sendSignalBle() async throws {
        routeDefaults()
        let ticker = ManualBleTicker()
        let ble = BleFloorProvider(
            anchors: { [BleAnchorFloor(buildingId: "B1", floorId: "F",
                                       anchors: [BleAnchor(id: 1, name: "A", mac: "02:00:00:00:00:01")])] },
            scanner: FakeBleScanner(clock: { ticker.now }), matchByName: false, ticker: ticker, nowMs: { ticker.now })
        let c = try await Fixture.started(ble, flushThreshold: 100)
        XCTAssertTrue(ble.isRunning)
        let t0 = Date()
        // 전파지도 계산이 낸 것과 같은 길(delegate.didUpdate)로 좌표를 올린다.
        ble.delegate?.provider(ble, didUpdate: Coordinates(x: 5, y: 6, z: 0), floorId: "F", at: t0)
        ble.delegate?.provider(ble, didUpdate: Coordinates(x: 7, y: 8, z: 0), floorId: "F", at: t0.addingTimeInterval(1))

        await c.stop()

        XCTAssertEqual(try sentSignals(), ["ble", "ble"])
    }

    // S4 — 좌표마다 층 설정(/positioning/floors/{id})을 서버에 묻지 않는다. 예전엔 404 가 아닌 실패(5xx·401)를
    // 기억하지 않아 다음 좌표에서 또 물었고(기기마다 초당 몇 번), 받은 값은 아무도 안 읽었다.
    func testPositions_doNotFetchFloorConfig() async throws {
        routeDefaults(floorStatus: 500)
        let c = try await makeStarted(flushThreshold: 1)

        let t0 = Date()
        for i in 0..<5 {
            provider.simulatePosition(Coordinates(x: 1, y: 1, z: 0), floorId: "F",
                                      at: t0.addingTimeInterval(Double(i)))
        }
        await waitUntil { StubURLProtocol.requests.contains { $0.path.hasSuffix("/positioning/logs") } }
        XCTAssertFalse(StubURLProtocol.requests.contains { $0.path.contains("/positioning/floors/") })
        await c.stop()
    }

    // stop → 잔여 좌표 flush. 초기화 상태는 유지 (재시작 가능)
    func testIdentifyChange_dropsPreviousProfilePositions() async throws {
        routeDefaults()
        let c = try await makeStarted()
        provider.simulatePosition(Coordinates(x: 1, y: 2, z: 0), floorId: "F", at: Date())

        c.identify(profileId: "pf_next")
        await c.stop()

        XCTAssertFalse(StubURLProtocol.requests.contains { $0.path.hasSuffix("/positioning/logs") })
    }

    func testIdentifyNil_stopsRecordingPositions() async throws {
        routeDefaults()
        let c = try await makeStarted()
        c.identify(profileId: nil)
        provider.simulatePosition(Coordinates(x: 1, y: 2, z: 0), floorId: "F", at: Date())

        c.identify(profileId: "pf_next")
        await c.stop()

        XCTAssertFalse(StubURLProtocol.requests.contains { $0.path.hasSuffix("/positioning/logs") })
    }

    func testIdentifySameProfile_keepsPositions() async throws {
        routeDefaults()
        let c = try await makeStarted()
        provider.simulatePosition(Coordinates(x: 1, y: 2, z: 0), floorId: "F", at: Date())

        c.identify(profileId: "pf_8a3c")
        await c.stop()

        let logReq = StubURLProtocol.requests.first { $0.path.hasSuffix("/positioning/logs") }
        let body = try JSONDecoder().decode(ReqPositionBulk.self, from: XCTUnwrap(logReq?.body))
        XCTAssertEqual(body.points.count, 1)
        XCTAssertEqual(body.profile_id, "pf_8a3c")
    }

    func testStop_flushesRemainder_staysPrepared() async throws {
        routeDefaults()
        let c = try await makeStarted(flushThreshold: 100)
        provider.simulatePosition(Coordinates(x: 9, y: 9, z: 0), floorId: "F")

        await c.stop()

        XCTAssertTrue(StubURLProtocol.requests.contains { $0.path.hasSuffix("/positioning/logs") })
        XCTAssertEqual(c.buffer.count, 0)
        XCTAssertFalse(provider.isRunning)
        XCTAssertTrue(c.isPrepared)                              // 초기화는 살아있음 → start 재호출 가능
    }

    // MARK: - position_rate_hz 다운샘플

    // 기본 4Hz — 0.05초 간격으로 20개를 넣어도 서버로 가는 건 솎인 소수뿐.
    // 앱 콜백(onPosition)과 존 판정은 원속도를 유지하므로 여기서 검증하지 않는다.
    func testPositionRate_downsamplesServerUploadsOnly() async throws {
        routeDefaults()
        let c = try await makeStarted(flushThreshold: 1000)   // flush 안 나게 크게

        let t0 = Date()
        for i in 0..<20 {
            provider.simulatePosition(Coordinates(x: Double(i), y: 0, z: 0), floorId: "F",
                                      at: t0.addingTimeInterval(Double(i) * 0.05))
        }
        // 1초 구간에 4Hz → 최대 5개 안팎 (경계 여유 10% 포함)
        XCTAssertLessThanOrEqual(c.buffer.count, 6)
        XCTAssertGreaterThanOrEqual(c.buffer.count, 4)
        await c.stop()
    }

    // 서버가 내려준 rate 를 반영한다 — 20Hz 면 0.05초 간격이 전부 통과.
    func testPositionRate_serverValueApplied() async throws {
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/auth/verify") {
                return (200, Data(#"""
                { "valid": true, "tenant_code": "t", "positioning_enabled": true,
                  "position_rate_hz": 20 }
                """#.utf8))
            }
            if path.contains("/positioning/floors/") {
                return (200, Data(#"""
                { "floor_id": "F", "building_id": null, "name": "F", "synced_at": "s",
                  "zones": [], "anchors": [] }
                """#.utf8))
            }
            return (200, Data(#"{ "accepted_count": 0 }"#.utf8))
        }
        let c = try await makeStarted(flushThreshold: 1000)
        XCTAssertEqual(c.positionRateHz, 20)

        let t0 = Date()
        for i in 0..<10 {
            provider.simulatePosition(Coordinates(x: Double(i), y: 0, z: 0), floorId: "F",
                                      at: t0.addingTimeInterval(Double(i) * 0.05))
        }
        XCTAssertEqual(c.buffer.count, 10)                    // 전부 통과
        await c.stop()
    }

    // 범위 밖 값은 1~100 으로 접는다 (서버가 접어 보내지만 SDK 도 방어).
    func testPositionRate_outOfRangeClamped() async throws {
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/auth/verify") {
                return (200, Data(#"""
                { "valid": true, "tenant_code": "t", "positioning_enabled": true,
                  "position_rate_hz": 9999 }
                """#.utf8))
            }
            return (200, Data(#"{ "accepted_count": 0 }"#.utf8))
        }
        let c = makeCoordinator()
        try await c.prepare()
        XCTAssertEqual(c.positionRateHz, SdkDefaults.maxRateHz)
    }

    // MARK: 좌표 전송 간격 — verify 의 upload_interval_sec(데모 키 2초). 없으면 생성자 값(기본 60초) 그대로.

    private func stubVerify(_ extra: String) {
        StubURLProtocol.handler = { req in
            if (req.url?.path ?? "").hasSuffix("/auth/verify") {
                return (200, Data(("{ \"valid\": true, \"tenant_code\": \"t\", \"positioning_enabled\": true" + extra + " }").utf8))
            }
            return (200, Data(#"{ "accepted_count": 0 }"#.utf8))
        }
    }

    func testUploadInterval_serverValueApplied() async throws {
        stubVerify(#", "upload_interval_sec": 2"#)
        let c = Fixture.coordinator()
        try await c.prepare()
        XCTAssertEqual(c.uploadInterval, 2)
    }

    func testUploadInterval_missingKeepsDefault() async throws {
        stubVerify("")
        let c = Fixture.coordinator()
        try await c.prepare()
        XCTAssertEqual(c.uploadInterval, 60)
    }

    func testUploadInterval_outOfRangeClamped() async throws {
        stubVerify(#", "upload_interval_sec": 0"#)
        let low = Fixture.coordinator(suite: "uploadLow")
        try await low.prepare()
        XCTAssertEqual(low.uploadInterval, TimeInterval(SdkDefaults.minUploadIntervalSec))

        stubVerify(#", "upload_interval_sec": 999"#)
        let high = Fixture.coordinator(suite: "uploadHigh")
        try await high.prepare()
        XCTAssertEqual(high.uploadInterval, TimeInterval(SdkDefaults.maxUploadIntervalSec))
    }
}
