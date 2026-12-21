//
//  BleLiveReloadTests.swift
//  콘솔에서 BLE 등록 기기·전파지도를 바꾸면(`ble.changed`) 앱을 다시 켜지 않아도 반영된다 — 신호 읽기, 코디네이터가 목록을
//  다시 받아 BLE provider 에 잇는 길, 겹친 신호 접기, begin() 마다 새로 받기. Android `BleLiveReloadTest` 와 같은 것을 본다.
//  값은 전부 지어낸 것이다.
//

import XCTest
@testable import OneS1ght

// MARK: - 신호 읽기

final class BleChangedSignalTests: XCTestCase {

    func testBleChanged_isInternal_keepsTheSeq_andCarriesNoPublicChange() {
        let s = LiveSignal.parse(SseFrame(event: "ble.changed", data: #"{"seq":7,"tenant_id":7,"kind":"radio_map"}"#))
        XCTAssertEqual(s?.seq, 7)
        XCTAssertNil(s?.change, "고객사 onConfigChanged 로는 가지 않는다")
        XCTAssertEqual(s?.ble, BleChange(buildingId: nil, floorId: nil, kind: .radioMap))
    }

    func testBleChanged_withIds_keepsThemAsAHint() {
        let s = LiveSignal.parse(SseFrame(event: "ble.changed",
                                          data: #"{"seq":8,"building_id":"b-1","floor_id":"3","kind":"anchors"}"#))
        XCTAssertEqual(s?.ble, BleChange(buildingId: "b-1", floorId: "3", kind: .anchors))
    }

    func testBleChanged_missingOrUnknownKind_isAnchors() {
        XCTAssertEqual(LiveSignal.parse(SseFrame(event: "ble.changed", data: #"{"seq":9}"#))?.ble?.kind, .anchors)
        XCTAssertEqual(LiveSignal.parse(SseFrame(event: "ble.changed", data: #"{"seq":10,"kind":"something_new"}"#))?.ble?.kind,
                       .anchors)
    }

    func testOtherEvents_carryNoBleChange() {
        XCTAssertNil(LiveSignal.parse(SseFrame(event: "zones.changed", data: #"{"seq":1}"#))?.ble)
        XCTAssertNil(LiveSignal.parse(SseFrame(event: "hello", data: #"{"seq":1}"#))?.ble)
    }

    /// 일련번호는 BLE 신호도 센다 — 이어지면 재동기화가 없고, BLE 신호는 BLE 쪽으로만 간다.
    func testStream_routesBleChangedSeparately_andKeepsSeqTracking() {
        let stream = LiveConfigStream(baseURL: URL(string: "https://example.test/api/sdk/v1")!, apiKey: "ock_test", session: .shared)
        var changes: [ConfigChange] = []
        var bles: [BleChange] = []
        stream.onChange = { changes.append($0) }
        stream.onBleChange = { bles.append($0) }

        stream.acceptForTest(SseFrame(event: "hello", data: #"{"seq":10}"#))
        stream.acceptForTest(SseFrame(event: "ble.changed", data: #"{"seq":11,"kind":"anchors"}"#))
        stream.acceptForTest(SseFrame(event: "zones.changed", data: #"{"seq":12,"floor_id":"f"}"#))
        XCTAssertEqual(changes, [.zonesChanged(floorId: "f")])
        XCTAssertEqual(bles.count, 1)

        stream.acceptForTest(SseFrame(event: "ble.changed", data: #"{"seq":14,"kind":"radio_map"}"#))   // 13 을 놓쳤다
        XCTAssertEqual(changes.last, .resyncNeeded)
        XCTAssertEqual(bles.last?.kind, .radioMap)
    }
}

// MARK: - 코디네이터

@MainActor
final class BleLiveReloadTests: XCTestCase {

    /// 코디네이터가 부르는 reloadAnchors 를 적어 두는 provider.
    private final class SpyBleProvider: PositioningProvider, BleAnchorsReloadable {
        weak var delegate: PositioningProviderDelegate?
        var reloads: [BleRadioMapReload] = []
        func start() {}
        func stop() {}
        func reloadAnchors(radioMaps: BleRadioMapReload) { reloads.append(radioMaps) }
    }

    private final class PlainProvider: PositioningProvider {
        weak var delegate: PositioningProviderDelegate?
        func start() {}
        func stop() {}
    }

    nonisolated private static let oneFloor = #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A", "mac": "02:00:00:00:03:01" } ] } ] }"#
    nonisolated private static let twoFloors = #"{ "floors": [ { "building_id": "b-1", "floor_id": "3", "anchors": [ { "id": 1, "name": "A", "mac": "02:00:00:00:03:01" } ] }, { "building_id": "b-1", "floor_id": "4", "anchors": [ { "id": 3, "name": "C", "mac": "02:00:00:00:04:01" } ] } ] }"#

    /// 응답할 등록 목록 — 테스트가 콘솔 대신 바꾼다. (status, body)
    nonisolated(unsafe) private static var anchorsAnswer: (Int, String) = (200, oneFloor)
    /// 서면 다음 등록 목록 요청을 붙잡아 둔다(받는 중에 신호가 겹치게).
    nonisolated(unsafe) private static var hold: DispatchSemaphore?

    override func setUp() async throws {
        try await super.setUp()
        URLProtocol.registerClass(StubURLProtocol.self)
        StubURLProtocol.reset()
        Self.anchorsAnswer = (200, Self.oneFloor)
        Self.hold = nil
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/auth/verify") { return (200, Data(Fixture.verifyOK.utf8)) }
            if path.hasSuffix("/positioning/ble-anchors") {
                if let h = BleLiveReloadTests.hold { BleLiveReloadTests.hold = nil; h.wait() }
                return (BleLiveReloadTests.anchorsAnswer.0, Data(BleLiveReloadTests.anchorsAnswer.1.utf8))
            }
            // 실시간 연결은 거절한다 — 붙으면 그때마다 재동기화가 와 받는 횟수를 셀 수 없다(재동기화는 따로 본다).
            if path.hasSuffix("/stream") { return (503, Data("{}".utf8)) }
            return (200, Data("{}".utf8))
        }
    }

    override func tearDown() async throws {
        Self.hold?.signal()
        Self.hold = nil
        URLProtocol.unregisterClass(StubURLProtocol.self)
        StubURLProtocol.reset()
        try await super.tearDown()
    }

    private var anchorFetches: Int { Fixture.requests(endingWith: "/positioning/ble-anchors").count }

    private func started(_ provider: PositioningProvider, suite: String = #function) async throws -> SessionCoordinator {
        let c = Fixture.coordinator(suite: suite)
        try await c.prepare()
        c.identify(profileId: "pf_1")
        try await c.start(provider: provider)
        return c
    }

    // MARK: 진짜 BLE provider 로 끝까지

    func testBleChanged_refetchesTheList_andTheRunningProviderUsesIt_withoutRestartingTheScan() async throws {
        let ticker = ManualBleTicker()
        let scanner = FakeBleScanner(clock: { ticker.now })
        let recorder = BleRecorder()
        let c = Fixture.coordinator()
        try await c.prepare()
        c.identify(profileId: "pf_1")
        // 운영(makeDefault)과 같이 켤 때·다시 읽을 때마다 코디네이터가 받아 둔 목록을 읽는다.
        let p = BleFloorProvider(anchors: { [weak c] in c?.bleAnchorFloors ?? [] }, scanner: scanner, ticker: ticker,
                                 nowMs: { ticker.now })
        try await c.start(provider: p)
        XCTAssertTrue(p.isRunning)
        p.delegate = recorder   // 코디네이터 대신 층을 받아 적는다(층 콜백만 본다)
        for _ in 0..<2 { scanner.hear("02:00:00:00:03:01"); ticker.advance(500) }
        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertEqual(anchorFetches, 1, "초기화 때 한 번")

        Self.anchorsAnswer = (200, Self.twoFloors)
        c.handleBleChange(BleChange(buildingId: nil, floorId: nil, kind: .anchors))
        await waitUntil { !c.isReloadingBleAnchors && self.anchorFetches == 2 }

        XCTAssertEqual(c.bleAnchorFloors?.map(\.floorId), ["3", "4"])
        XCTAssertEqual(scanner.starts, 1, "스캔을 다시 걸지 않는다")
        for _ in 0..<10 { scanner.hear("02:00:00:00:04:01"); ticker.advance(500) }
        XCTAssertEqual(recorder.floors, ["3", "4"], "새로 등록한 층을 앱을 다시 켜지 않고 찾는다")
        c.teardown()
    }

    // MARK: 무엇을 넘기는가

    func testBleChanged_refetchesTheRadioMapsToo_whateverTheKind() async throws {
        let spy = SpyBleProvider()
        let c = try await started(spy)

        c.handleBleChange(BleChange(buildingId: nil, floorId: nil, kind: .anchors))
        await waitUntil { spy.reloads.count == 1 }
        c.handleBleChange(BleChange(buildingId: "b-1", floorId: "3", kind: .radioMap))
        await waitUntil { spy.reloads.count == 2 }

        XCTAssertEqual(spy.reloads, [.refetch, .refetch])
        XCTAssertEqual(anchorFetches, 3)
        c.teardown()
    }

    /// 재동기화(재연결·놓친 이벤트)도 목록을 다시 받는다. 전파지도는 잊기만 하고(도는 계산은 그대로), 고객사에게는 그대로 넘긴다.
    func testResync_refetchesTheList_andForgetsTheRadioMaps() async throws {
        let spy = SpyBleProvider()
        let c = try await started(spy)
        var forwarded: [ConfigChange] = []
        c.onConfigChange = { forwarded.append($0) }

        c.deliverConfigChange(.resyncNeeded)
        await waitUntil { spy.reloads.count == 1 }

        XCTAssertEqual(spy.reloads, [.forget])
        XCTAssertEqual(anchorFetches, 2)
        XCTAssertEqual(forwarded, [.resyncNeeded])
        c.teardown()
    }

    /// 받는 중에 신호가 또 오면 접어 두었다가 끝난 뒤 한 번만 더 받는다 — 동시에 둘을 받지 않는다.
    func testSignalsWhileFetching_coalesceIntoOneMoreFetch() async throws {
        let spy = SpyBleProvider()
        let c = try await started(spy)
        let hold = DispatchSemaphore(value: 0)
        Self.hold = hold

        c.deliverConfigChange(.resyncNeeded)
        await waitUntil { self.anchorFetches == 2 }          // 첫 요청이 서버에 닿아 붙잡혀 있다
        c.handleBleChange(BleChange(buildingId: nil, floorId: nil, kind: .anchors))
        c.handleBleChange(BleChange(buildingId: nil, floorId: nil, kind: .radioMap))
        c.deliverConfigChange(.resyncNeeded)
        await settle()
        XCTAssertEqual(anchorFetches, 2, "받는 중에는 또 받지 않는다")

        hold.signal()
        await waitUntil { !c.isReloadingBleAnchors && spy.reloads.count == 2 }
        await settle()

        XCTAssertEqual(anchorFetches, 3, "끝난 뒤 한 번만 더")
        XCTAssertEqual(spy.reloads, [.forget, .refetch], "겹친 것 중 ble.changed 가 있으면 전파지도까지 다시 받는다")
        c.teardown()
    }

    /// 못 받으면 받아 둔 목록 그대로다 — 그래도 provider 에는 알려 전파지도는 다시 받게 한다.
    func testFetchFailure_keepsTheOldList() async throws {
        let spy = SpyBleProvider()
        let c = try await started(spy)
        Self.anchorsAnswer = (500, "{}")

        c.handleBleChange(BleChange(buildingId: nil, floorId: nil, kind: .anchors))
        await waitUntil { spy.reloads.count == 1 }

        XCTAssertEqual(c.bleAnchorFloors?.map(\.floorId), ["3"])
        XCTAssertEqual(spy.reloads, [.refetch])
        c.teardown()
    }

    /// BLE provider 로 측위 중이 아니면 받지 않는다 — 다음 begin() 이 새로 받는다(UWB 폰·측위 안 하는 동안 서버를 두드리지 않는다).
    func testNotPositioningOverBle_doesNotFetch() async throws {
        let c = Fixture.coordinator()
        try await c.prepare()
        c.handleBleChange(BleChange(buildingId: nil, floorId: nil, kind: .anchors))
        c.deliverConfigChange(.resyncNeeded)
        await settle()
        XCTAssertEqual(anchorFetches, 1)

        let other = try await started(PlainProvider(), suite: "BleLiveReloadTests.plain")
        other.handleBleChange(BleChange(buildingId: nil, floorId: nil, kind: .anchors))
        other.deliverConfigChange(.resyncNeeded)
        await settle()
        XCTAssertEqual(anchorFetches, 2, "UWB 등 다른 provider 면 받지 않는다(초기화 두 번뿐)")
        c.teardown()
        other.teardown()
    }

    /// 측위를 끈 뒤 온 신호는 넘긴다.
    func testAfterStop_signalsAreIgnored() async throws {
        let spy = SpyBleProvider()
        let c = try await started(spy)
        await c.stop()

        c.handleBleChange(BleChange(buildingId: nil, floorId: nil, kind: .anchors))
        await settle()
        XCTAssertEqual(anchorFetches, 1)
        XCTAssertTrue(spy.reloads.isEmpty)
        c.teardown()
    }
}
