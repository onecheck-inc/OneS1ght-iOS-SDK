//
//  BleFetchAndGateTests.swift
//  UWB 를 못 쓰는 폰의 BLE 측위 — 콘솔 두 응답 읽기, 초기화 때 등록 목록 받기, begin() 갈림길.
//  Android BleAnchorsFetchTest · RadioMapFetchTest · BleFloorGateTest 와 같은 것을 본다.
//

import XCTest
@testable import OneS1ght

@MainActor
final class BleFetchAndGateTests: XCTestCase {

    override func setUp() async throws {
        try await super.setUp()
        URLProtocol.registerClass(StubURLProtocol.self)
        StubURLProtocol.reset()
        FloorSession.uwbBlockOverride = nil
        await OneS1ght.reset()
    }

    override func tearDown() async throws {
        FloorSession.uwbBlockOverride = nil
        FloorSession.bleProviderFactory = { BleFloorProvider.makeDefault() }
        await OneS1ght.reset()
        FloorSession.shared.clearProvidersForTest()   // 다음 테스트가 자기 Spy 로 시작하게
        OneS1ght.identify(profileId: nil)
        URLProtocol.unregisterClass(StubURLProtocol.self)
        StubURLProtocol.reset()
        try await super.tearDown()
    }

    // MARK: - 응답 읽기

    func testBleAnchors_pathHeaderAndDecode() async throws {
        StubURLProtocol.handler = { _ in
            (200, Data(#"""
            { "floors": [
                { "building_id": "b-1", "floor_id": "3", "something_new": 1,
                  "anchors": [
                    { "id": 11, "name": "Anchor A", "mac": "02:00:00:00:00:A1", "x": 0.5, "y": 0.4, "z": 2.4, "is_master": true },
                    { "id": 12, "name": "Display One", "mac": null, "x": null, "y": null, "z": null }
                  ] },
                { "building_id": "b-1", "floor_id": 4, "anchors": [] }
            ] }
            """#.utf8))
        }
        let res = try await Fixture.api().bleAnchors()

        let req = try XCTUnwrap(StubURLProtocol.lastRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.path, "/api/sdk/v1/positioning/ble-anchors")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-SDK-Key"), "test-key")
        XCTAssertEqual(res.floors.map(\.floorId), ["3", "4"], "층 ID 는 숫자로 와도 문자열로 읽는다")
        let a = res.floors[0].anchors[0], b = res.floors[0].anchors[1]
        XCTAssertEqual(a.id, 11)
        XCTAssertEqual(a.mac, "02:00:00:00:00:A1")
        XCTAssertEqual(a.z, 2.4)
        XCTAssertTrue(a.isMaster, "마스터 표시")
        XCTAssertFalse(b.isMaster, "is_master 가 없으면(옛 서버) 마스터 아님")
        XCTAssertNil(b.mac, "MAC 없이 등록된 기기도 받는다")
        XCTAssertTrue(res.floors[1].anchors.isEmpty)
    }

    func testBleAnchors_emptyBodyMeansNoDevices() async throws {
        StubURLProtocol.handler = { _ in (200, Data("{}".utf8)) }
        let res = try await Fixture.api().bleAnchors()
        XCTAssertTrue(res.floors.isEmpty)
    }

    func testRadioMap_pathAndDecode() async throws {
        StubURLProtocol.handler = { _ in
            (200, Data(#"""
            { "building_id": "b-1", "floor_id": "3", "has_map": true, "version": 2, "sparse": false,
              "grid_size_m": 0.91, "map_north_compass_deg": 215.0, "offset_x": 0.5, "offset_y": 0.4,
              "cells": [ { "grid_no": 1, "grid_x": 0, "grid_y": 0, "x0": 0, "x1": 0.755, "y0": 0, "y1": 0.765,
                           "cx": 0.3775, "cy": 0.3825, "status": "DONE", "scan_count": 4 } ],
              "devices": [ { "anchor_id": 11, "mac": "02:00:00:00:00:A1", "grid_no": [1, 1], "round": [1, 2],
                             "rssi": [-61, -70], "rssi_min": [-64, null], "rssi_max": [-58, null], "hit_count": [12, 9] } ] }
            """#.utf8))
        }
        let res = try await Fixture.api().radioMap(buildingId: "b-1", floorId: "3")

        XCTAssertEqual(StubURLProtocol.lastRequest?.url?.path, "/api/sdk/v1/positioning/buildings/b-1/floor/3/radio-map")
        XCTAssertTrue(res.hasMap)
        XCTAssertEqual(res.version, 2)
        XCTAssertEqual(res.mapNorthCompassDeg, 215)
        XCTAssertEqual(res.offsetX, 0.5)
        XCTAssertEqual(res.cells.first?.status, "DONE")
        XCTAssertEqual(res.devices.first?.anchorId, 11)
        XCTAssertEqual(res.devices.first?.rssiMin, [-64, nil], "최소·최대는 없는 줄이 있다")
    }

    /// 전파지도가 없는 층 — 200 에 값들이 비어(null) 온다. 깨지지 않고 hasMap=false 로 읽혀야 한다.
    func testRadioMap_floorWithoutMapDecodesWithDefaults() async throws {
        StubURLProtocol.handler = { _ in
            (200, Data(#"""
            { "building_id": "b-1", "floor_id": "4", "has_map": false, "version": null, "sparse": null,
              "grid_size_m": null, "map_north_compass_deg": null, "offset_x": null, "offset_y": null,
              "cells": [], "devices": [] }
            """#.utf8))
        }
        let res = try await Fixture.api().radioMap(buildingId: "b-1", floorId: "4")
        XCTAssertFalse(res.hasMap)
        XCTAssertEqual(res.version, 0)
        XCTAssertNil(res.gridSizeM)
        XCTAssertEqual(res.offsetX, 0)
    }

    func testRadioMap_pathSegmentsAreEncoded() async throws {
        StubURLProtocol.handler = { _ in (200, Data("{}".utf8)) }
        _ = try await Fixture.api().radioMap(buildingId: "b/1", floorId: "3?x")
        let url = try XCTUnwrap(StubURLProtocol.lastRequest?.url?.absoluteString)
        XCTAssertTrue(url.hasSuffix("/positioning/buildings/b%2F1/floor/3%3Fx/radio-map"), url)
    }

    // MARK: - 초기화 때 받기

    func testPrepare_loadsRegisteredDevices() async throws {
        Fixture.route(["/positioning/ble-anchors": (200, #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A" } ] } ] }"#)])
        let c = Fixture.coordinator()
        try await c.prepare()
        XCTAssertEqual(c.bleAnchorFloors?.first?.floorId, "3")
    }

    /// 이 경로가 없는 옛 서버(404) — 「등록 기기 없음」(빈 목록)으로 접는다. 초기화는 통과한다.
    func testPrepare_oldServer404MeansNoDevices() async throws {
        Fixture.route(["/positioning/ble-anchors": (404, #"{ "detail": "Not Found" }"#)])
        let c = Fixture.coordinator()
        try await c.prepare()
        XCTAssertEqual(c.bleAnchorFloors, [])
    }

    /// 잠깐의 서버 문제 — 초기화는 통과하고 nil 로 남겨 다음 begin 이 다시 받는다.
    func testPrepare_serverErrorLeavesItForTheNextBegin() async throws {
        Fixture.route(["/positioning/ble-anchors": (500, "{}")])
        let c = Fixture.coordinator()
        try await c.prepare()
        XCTAssertNil(c.bleAnchorFloors)

        Fixture.route(["/positioning/ble-anchors": (200, #"{ "floors": [] }"#)])
        await c.loadBleAnchorsIfNeeded()
        XCTAssertEqual(c.bleAnchorFloors, [])
    }

    // MARK: - begin() 갈림길

    private final class SpyProvider: PositioningProvider {
        weak var delegate: PositioningProviderDelegate?
        var starts = 0
        func start() { starts += 1 }
        func stop() {}
    }

    private func initialized(anchors: String) async throws -> FloorSession {
        Fixture.route(["/positioning/ble-anchors": (200, anchors), "/config": (200, #"{ "geo_sdk_key": "k" }"#)])
        try await OneS1ght.initialize(sdkKey: "ock_sdk_test", baseURL: Fixture.baseURL)
        OneS1ght.identify(profileId: "pf_1")
        return try OneS1ght.floorSession()
    }

    /// UWB 를 못 쓰는 폰 + 등록 기기 있음 → BLE provider 로 시작한다.
    func testNoUwb_withRegisteredDevices_beginsOverBle() async throws {
        let spy = SpyProvider()
        FloorSession.bleProviderFactory = { spy }
        FloorSession.uwbBlockOverride = .some(.deviceNotSupported)
        let session = try await initialized(anchors: #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A", "mac": "02:00:00:00:03:01" } ] } ] }"#)

        try await session.begin()

        XCTAssertEqual(spy.starts, 1)
        XCTAssertTrue(session.isRunning)
    }

    /// UWB 를 못 쓰고 등록 기기도 없으면 전과 같은 오류다.
    func testNoUwb_withoutRegisteredDevices_throwsAsBefore() async throws {
        let spy = SpyProvider()
        FloorSession.bleProviderFactory = { spy }
        FloorSession.uwbBlockOverride = .some(.osVersionTooLow)
        let session = try await initialized(anchors: #"{ "floors": [] }"#)

        do {
            try await session.begin()
            XCTFail("등록 기기가 없는데 시작됨")
        } catch let e as SdkError {
            XCTAssertEqual(e, .osVersionTooLow)
        }
        XCTAssertEqual(spy.starts, 0)
    }

    /// begin() 마다 목록을 새로 받는다 — 앱을 켜 둔 채(측위는 안 하는 동안) 콘솔에서 바꾼 것도 반영한다.
    func testNoUwb_beginRefetchesTheListEveryTime() async throws {
        let spy = SpyProvider()
        FloorSession.bleProviderFactory = { spy }
        FloorSession.uwbBlockOverride = .some(.deviceNotSupported)
        let session = try await initialized(anchors: #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A", "mac": "02:00:00:00:03:01" } ] } ] }"#)
        XCTAssertEqual(Fixture.requests(endingWith: "/positioning/ble-anchors").count, 1)

        try await session.begin()
        XCTAssertEqual(Fixture.requests(endingWith: "/positioning/ble-anchors").count, 2)
        await session.end()

        Fixture.route(["/positioning/ble-anchors": (200, #"{ "floors": [ { "building_id": "b-1", "floor_id": "5", "anchors": [ { "id": 9, "name": "Z", "mac": "02:00:00:00:05:01" } ] } ] }"#),
                       "/config": (200, #"{ "geo_sdk_key": "k" }"#)])
        try await session.begin()
        XCTAssertEqual(Fixture.requests(endingWith: "/positioning/ble-anchors").count, 3)
        XCTAssertEqual(OneS1ght.coordinatorRef?.bleAnchorFloors?.map(\.floorId), ["5"])
        XCTAssertEqual(spy.starts, 2)
    }

    /// begin() 때 못 받으면 받아 둔 목록으로 시작한다.
    func testNoUwb_beginFetchFailure_usesTheCachedList() async throws {
        let spy = SpyProvider()
        FloorSession.bleProviderFactory = { spy }
        FloorSession.uwbBlockOverride = .some(.deviceNotSupported)
        let session = try await initialized(anchors: #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A", "mac": "02:00:00:00:03:01" } ] } ] }"#)

        Fixture.route(["/positioning/ble-anchors": (500, "{}"), "/config": (200, #"{ "geo_sdk_key": "k" }"#)])
        try await session.begin()

        XCTAssertEqual(spy.starts, 1)
        XCTAssertEqual(OneS1ght.coordinatorRef?.bleAnchorFloors?.map(\.floorId), ["3"])
    }

    /// 이 경로가 없는 옛 서버(404) — 등록 기기 없음과 같다. 콘솔 변경(`ble.changed`·재동기화) 때는 다시 묻지 않지만
    /// begin() 때는 늘 다시 묻는다(리뷰 ⑧) — 그새 서버가 올라오면 BLE 로 간다.
    func testNoUwb_oldServer404_isAskedAgainOnEveryBegin_butNotOnConsoleChanges() async throws {
        let spy = SpyProvider()
        FloorSession.bleProviderFactory = { spy }
        FloorSession.uwbBlockOverride = .some(.osVersionTooLow)
        Fixture.route(["/positioning/ble-anchors": (404, #"{ "detail": "Not Found" }"#), "/config": (200, #"{ "geo_sdk_key": "k" }"#)])
        try await OneS1ght.initialize(sdkKey: "ock_sdk_test", baseURL: Fixture.baseURL)
        OneS1ght.identify(profileId: "pf_1")
        let session = try OneS1ght.floorSession()
        let coordinator = try XCTUnwrap(OneS1ght.coordinatorRef)

        await coordinator.refreshBleAnchors()          // 콘솔 변경 때의 새로 받기 — 404 를 적어 둔 동안 묻지 않는다
        XCTAssertEqual(Fixture.requests(endingWith: "/positioning/ble-anchors").count, 1)

        for _ in 0..<2 {
            do { try await session.begin(); XCTFail("등록 기기가 없는데 시작됨") } catch let e as SdkError { XCTAssertEqual(e, .osVersionTooLow) }
        }
        XCTAssertEqual(Fixture.requests(endingWith: "/positioning/ble-anchors").count, 3, "begin 마다 다시 묻는다")
        await coordinator.refreshBleAnchors()          // 또 404 였다 — 다시 적어 두어 콘솔 변경 때는 묻지 않는다
        XCTAssertEqual(Fixture.requests(endingWith: "/positioning/ble-anchors").count, 3)
        XCTAssertEqual(spy.starts, 0)

        Fixture.route(["/positioning/ble-anchors": (200, #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A", "mac": "02:00:00:00:03:01" } ] } ] }"#),
                       "/config": (200, #"{ "geo_sdk_key": "k" }"#)])
        try await session.begin()
        XCTAssertEqual(spy.starts, 1, "서버가 올라오면 BLE 로 간다")
    }

    /// 등록 기기가 있어도 쓸 수 있는 기기(MAC 이 있는 기기)가 없으면 전과 같은 오류다 — provider 와 같은 거르기(리뷰 ⑦).
    /// 예전엔 begin() 이 BLE 로 간 뒤 provider 가 켜자마자 닫았다.
    func testNoUwb_onlyDevicesWithoutMac_throwsAsBefore() async throws {
        let spy = SpyProvider()
        FloorSession.bleProviderFactory = { spy }
        FloorSession.uwbBlockOverride = .some(.deviceNotSupported)
        let session = try await initialized(anchors: #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A" }, { "id": 2, "name": "B", "mac": "not-a-mac" } ] }, { "building_id": "", "floor_id": "4", "anchors": [ { "id": 3, "name": "C", "mac": "02:00:00:00:04:01" } ] } ] }"#)

        do {
            try await session.begin()
            XCTFail("쓸 수 있는 기기가 없는데 시작됨")
        } catch let e as SdkError {
            XCTAssertEqual(e, .deviceNotSupported)
        }
        XCTAssertEqual(spy.starts, 0)
        XCTAssertFalse(session.isRunning)
    }

    /// 초기화가 덜 끝났어도(initialize 때 서버가 잠깐 안 됐다) begin() 이 UWB 갈래처럼 준비부터 하고 BLE 로 간다(리뷰 ①).
    func testNoUwb_notPreparedYet_preparesThenBeginsOverBle() async throws {
        let spy = SpyProvider()
        FloorSession.bleProviderFactory = { spy }
        FloorSession.uwbBlockOverride = .some(.deviceNotSupported)
        Fixture.route(["/auth/verify": (500, "{}")])
        do { try await OneS1ght.initialize(sdkKey: "ock_sdk_test", baseURL: Fixture.baseURL); XCTFail("초기화가 통과함") } catch {}
        OneS1ght.identify(profileId: "pf_1")
        let session = try OneS1ght.floorSession()
        XCTAssertFalse(OneS1ght.isInitialized)

        Fixture.route(["/positioning/ble-anchors": (200, #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A", "mac": "02:00:00:00:03:01" } ] } ] }"#),
                       "/config": (200, #"{ "geo_sdk_key": "k" }"#)])
        try await session.begin()

        XCTAssertTrue(OneS1ght.isInitialized)
        XCTAssertEqual(spy.starts, 1)
        XCTAssertTrue(session.isRunning)
    }

    /// 준비가 또 실패하면 UWB 갈래와 같이 그 오류를 던진다 — 기기 오류로 바꾸지 않는다.
    func testNoUwb_prepareFailsAgain_throwsThePrepareError() async throws {
        let spy = SpyProvider()
        FloorSession.bleProviderFactory = { spy }
        FloorSession.uwbBlockOverride = .some(.deviceNotSupported)
        Fixture.route(["/auth/verify": (500, "{}")])
        do { try await OneS1ght.initialize(sdkKey: "ock_sdk_test", baseURL: Fixture.baseURL); XCTFail("초기화가 통과함") } catch {}
        OneS1ght.identify(profileId: "pf_1")
        let session = try OneS1ght.floorSession()

        do {
            try await session.begin()
            XCTFail("준비가 안 됐는데 시작됨")
        } catch {
            XCTAssertTrue(error is ApiError, "준비 오류 그대로: \(error)")
        }
        XCTAssertEqual(spy.starts, 0)
    }

    /// UWB 를 쓸 수 있는 폰이면 등록 BLE 기기가 있어도 **BLE 는 보지 않는다**(2026-12-19 사용자).
    func testUwbCapable_ignoresBleEvenWithRegisteredDevices() async throws {
        let spy = SpyProvider()
        FloorSession.bleProviderFactory = { spy }
        FloorSession.uwbBlockOverride = .some(nil)
        let session = try await initialized(anchors: #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A" } ] } ] }"#)

        do { try await session.begin() } catch { /* 맥·시뮬레이터에는 UWB 엔진이 없다 — 막히는 것은 상관없다 */ }

        XCTAssertEqual(spy.starts, 0, "UWB 를 쓸 수 있는 폰에서 BLE provider 가 켜졌다")
    }
}
