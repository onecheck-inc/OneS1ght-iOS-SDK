//
//  BleFloorProviderReloadTests.swift
//  콘솔에서 BLE 등록 기기·마스터·전파지도를 바꾸면 앱을 다시 켜지 않아도 반영된다 — reloadAnchors(radioMaps:).
//  스캔은 끊지 않고(스캐너 시작 횟수 그대로), 층 판정은 이어 가며, 좌표 계산은 필요할 때만 다시 차린다.
//  Android `BleFloorProviderReloadTest` 와 같은 경우를 같은 숫자로 본다(Android 와 같은 규칙 — matchByName: false).
//  값은 전부 지어낸 것이다.
//

import XCTest
@testable import OneS1ght

// MARK: - 층 판정

@MainActor
final class BleFloorProviderReloadTests: XCTestCase {

    private var ticker: ManualBleTicker!
    private var scanner: FakeBleScanner!
    private var recorder: BleRecorder!
    private var logs: [String] = []
    /// provider 가 anchors() 로 읽는 목록 — 테스트가 콘솔 대신 바꾼다.
    private var list: [BleAnchorFloor] = []

    private let floor3 = BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
        BleAnchor(id: 1, name: "A", mac: "02:00:00:00:03:01"),
        BleAnchor(id: 2, name: "B", mac: "02:00:00:00:03:02")])
    private let floor4 = BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [
        BleAnchor(id: 3, name: "C", mac: "02:00:00:00:04:01")])

    override func setUp() async throws {
        ticker = ManualBleTicker()
        let t = ticker!
        scanner = FakeBleScanner(clock: { t.now })
        recorder = BleRecorder()
        logs = []
        list = [floor3, floor4]
    }

    private func provider() -> BleFloorProvider {
        let t = ticker!
        let p = BleFloorProvider(anchors: { [unowned self] in self.list }, scanner: scanner, matchByName: false, ticker: t,
                                 nowMs: { t.now })
        p.delegate = recorder
        p.logSink = { [weak self] _, line in self?.logs.append(line) }
        return p
    }

    private func hearFor(_ ms: Int64, _ addresses: [String], rssi: Int = -40) {
        var left = ms
        while left > 0 {
            for a in addresses { scanner.hear(a, rssi: rssi) }
            ticker.advance(500)
            left -= 500
        }
    }

    private var reloadLogs: Int { logs.filter { $0.contains("ble.anchorsReloaded") || $0.contains("변경 반영") || $0.contains("updated") || $0.contains("変更を反映") }.count }

    func testReload_keepsTheScanRunning_andHearsANewDevice() {
        let p = provider()
        p.start()
        hearFor(1_000, ["02:00:00:00:03:01"])
        XCTAssertEqual(recorder.floors, ["3"])

        list = [floor3, BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: floor4.anchors + [
            BleAnchor(id: 4, name: "D", mac: "02:00:00:00:04:02")])]
        p.reloadAnchors()

        XCTAssertEqual(scanner.starts, 1, "스캔을 다시 걸지 않는다")
        XCTAssertEqual(scanner.stops, 0)
        XCTAssertTrue(p.isRunning)
        XCTAssertEqual(reloadLogs, 1)
        hearFor(5_000, ["02:00:00:00:04:02"])   // 새로 등록한 기기만 들린다
        XCTAssertEqual(recorder.floors, ["3", "4"])
        XCTAssertTrue(recorder.reports.isEmpty)
    }

    func testReload_withTheSameList_doesNothing() {
        let p = provider()
        p.start()
        hearFor(1_000, ["02:00:00:00:03:01"])
        p.reloadAnchors()
        hearFor(3_000, ["02:00:00:00:03:01"])

        XCTAssertEqual(reloadLogs, 0)
        XCTAssertEqual(recorder.floors, ["3"])
    }

    /// 다른 층이 생기거나(번호가 밀려도) 다른 층의 기기가 바뀌면 잡은 층은 그대로다 — 잃었다 다시 잡는 일이 없다.
    func testReload_otherFloorsChanged_keepsTheDetectedFloorWithoutABlip() {
        let p = provider()
        p.start()
        hearFor(1_000, ["02:00:00:00:03:01"])

        list = [BleAnchorFloor(buildingId: "b-1", floorId: "2", anchors: [BleAnchor(id: 9, name: "Z", mac: "02:00:00:00:02:01")]),
                floor3, BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [])]
        p.reloadAnchors()
        XCTAssertEqual(p.detectedFloor?.floorId, "3")
        hearFor(3_000, ["02:00:00:00:03:01"])

        XCTAssertEqual(recorder.floors, ["3"], "층 알림이 다시 나가지 않는다")
        XCTAssertEqual(scanner.starts, 1)
    }

    /// 잡은 층이 목록에서 지워지면 곧바로 층을 잃었다고 알리고, 다른 층을 다시 찾는다.
    func testReload_detectedFloorRemoved_reportsTheFloorLost() {
        let p = provider()
        p.start()
        hearFor(1_000, ["02:00:00:00:03:01"])

        list = [floor4]
        p.reloadAnchors()

        XCTAssertEqual(recorder.floors, ["3", nil])
        XCTAssertNil(p.detectedFloor)
        XCTAssertTrue(p.isRunning)
        hearFor(3_000, ["02:00:00:00:03:01"])          // 지운 층의 기기는 더 맞추지 않는다
        XCTAssertEqual(recorder.floors, ["3", nil])
        hearFor(1_000, ["02:00:00:00:04:01"])
        XCTAssertEqual(recorder.floors, ["3", nil, "4"])
        XCTAssertEqual(scanner.starts, 1)
    }

    /// 잡은 층의 기기가 바뀌었어도 층은 남아 있으면 잃었다고 알리지 않는다.
    func testReload_devicesOfTheDetectedFloorChanged_doesNotReportTheFloorLost() {
        let p = provider()
        p.start()
        hearFor(1_000, ["02:00:00:00:03:01"])

        list = [BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
            BleAnchor(id: 1, name: "A", mac: "02:00:00:00:03:01"),
            BleAnchor(id: 5, name: "E", mac: "02:00:00:00:03:05")]), floor4]
        p.reloadAnchors()
        hearFor(3_000, ["02:00:00:00:03:05"])          // 새 기기로도 그 층이다

        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertEqual(p.detectedFloor?.anchors.count, 2)
        XCTAssertEqual(p.detectedFloor?.anchors.last?.id, 5)
    }

    /// 마스터를 바꾸면 다음 판정부터 새 마스터로 고른다 — 기기가 많은 층(4)으로 쏠려 있던 판정이 마스터가 센 층(3)으로
    /// 옮겨 간다. 그 사이 층을 잃은 것으로 보이지 않는다.
    func testReload_masterChanged_detectionUsesTheNewMaster() {
        let mine = BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
            BleAnchor(id: 1, name: "M3", mac: "02:00:00:00:03:01"),
            BleAnchor(id: 2, name: "B", mac: "02:00:00:00:03:02")])
        let upstairs = BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: (0..<8).map { i in
            BleAnchor(id: Int64(10 + i), name: "U\(i)", mac: String(format: "02:00:00:00:04:%02X", i))
        })
        list = [mine, upstairs]
        let p = provider()
        p.start()
        let heardEverywhere = ["02:00:00:00:03:01", "02:00:00:00:03:02"]
        let upstairsMacs = (0..<8).map { String(format: "02:00:00:00:04:%02X", $0) }
        func listen(_ ms: Int64) {
            var left = ms
            while left > 0 {
                for a in heardEverywhere { scanner.hear(a, rssi: -62) }
                for a in upstairsMacs { scanner.hear(a, rssi: -85) }
                ticker.advance(500)
                left -= 500
            }
        }
        listen(2_000)
        XCTAssertEqual(recorder.floors, ["4"], "마스터가 없으면 기기 합 — 기기가 많은 층으로 쏠린다")

        list = [BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
                    BleAnchor(id: 1, name: "M3", mac: "02:00:00:00:03:01", isMaster: true), mine.anchors[1]]),
                BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: upstairs.anchors.enumerated().map { i, a in
                    BleAnchor(id: a.id, name: a.name, mac: a.mac, isMaster: i == 0) })]
        p.reloadAnchors()
        listen(2_000)

        XCTAssertEqual(recorder.floors, ["4", "3"], "잃었다(nil) 다시 잡지 않고 바로 옮겨 간다")
        XCTAssertTrue(logs.contains { $0.contains("(master)") })
        XCTAssertEqual(scanner.starts, 1)
    }

    /// 등록 기기가 다 지워졌다 — 처음 켤 때 기기가 없는 것과 같이 멈춘다.
    func testReload_emptyList_stopsLikeAStartWithoutDevices() {
        let p = provider()
        p.start()
        hearFor(1_000, ["02:00:00:00:03:01"])

        list = []
        p.reloadAnchors()

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(scanner.stops, 1)
        XCTAssertEqual(recorder.floors, ["3", nil])
        XCTAssertEqual(recorder.reports.map(\.0), [.floorNotDetected])
        XCTAssertEqual(recorder.reports.first?.1, "ble anchors=0")
        XCTAssertEqual(recorder.stops, [false])
    }

    func testReload_whileStopped_doesNothing() {
        let p = provider()
        list = []
        p.reloadAnchors()
        XCTAssertTrue(recorder.reports.isEmpty)
        XCTAssertEqual(scanner.starts, 0)
    }

    /// MAC 을 읽을 수 없는 등록 기기는 맞추지 않고, 그 수를 한 번 남긴다. MAC 있는 기기가 없는 층은 고르지 않는다.
    func testAnchorsWithoutMac_areIgnored_andCountedOnce() {
        list = [BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
                    BleAnchor(id: 1, name: "A", mac: "02:00:00:00:03:01"),
                    BleAnchor(id: 2, name: "B", mac: nil)]),
                BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [BleAnchor(id: 3, name: "C", mac: "bad")])]
        let p = provider()
        p.start()
        p.reloadAnchors()                            // 같은 목록 — 또 남기지 않는다
        for _ in 0..<6 { scanner.hear(name: "C"); scanner.hear(name: "B"); ticker.advance(500) }

        XCTAssertTrue(p.isRunning)
        XCTAssertTrue(recorder.floors.isEmpty, "MAC 없는 기기는 이름이 맞아도 층을 정하지 않는다")
        XCTAssertEqual(logs.filter { $0.contains("2") && $0.contains("MAC") }.count, 1)
        hearFor(1_000, ["02:00:00:00:03:01"])
        XCTAssertEqual(recorder.floors, ["3"])
    }

    func testAllAnchorsWithoutMac_stopsLikeAStartWithoutDevices() {
        list = [BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [BleAnchor(id: 1, name: "A", mac: nil)])]
        let p = provider()
        p.start()

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(scanner.starts, 0)
        XCTAssertEqual(recorder.reports.map(\.1), ["ble anchors=0"])
    }
}

// MARK: - 좌표 (전파지도가 있는 층)

@MainActor
final class BleFloorProviderReloadPositionTests: XCTestCase {

    private var ticker: ManualBleTicker!
    private var scanner: FakeBleScanner!
    private var recorder: BleRecorder!
    private var fetches: [String] = []
    private var motions: [FakeMotion] = []
    private var mapAnswer: () throws -> ResRadioMap? = { RadioMapFixture.response() }
    private var list: [BleAnchorFloor] = []

    private let floor4 = BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [BleAnchor(id: 3, name: "C", mac: "02:00:00:00:04:01")])

    override func setUp() async throws {
        ticker = ManualBleTicker()
        let t = ticker!
        scanner = FakeBleScanner(clock: { t.now })
        recorder = BleRecorder()
        fetches = []; motions = []
        mapAnswer = { RadioMapFixture.response() }
        list = [RadioMapFixture.floor(), floor4]
    }

    /// 3층에는 전파지도가 있고(RadioMapFixture) 4층에는 기기만 있다.
    private func provider() -> BleFloorProvider {
        let t = ticker!
        let p = BleFloorProvider(
            anchors: { [unowned self] in self.list },
            scanner: scanner, matchByName: false, ticker: t, nowMs: { t.now },
            radioMap: { [weak self] b, f in
                self?.fetches.append("\(b)/\(f)")
                return try self?.mapAnswer()
            },
            motion: { [weak self] in let m = FakeMotion(); self?.motions.append(m); return m },
            compute: { work in work() },
            sleep: { ms in await t.sleep(ms) })
        p.delegate = recorder
        return p
    }

    private func settle() async { for _ in 0..<8 { await Task.yield() } }

    private func standAt(_ x: Double, _ y: Double, _ ms: Int64) async {
        var left = ms, n = 0
        while left > 0 {
            if n % 2 == 0 {
                for d in RadioMapFixture.devices { scanner.hear(d.mac, rssi: RadioMapFixture.rssiAt(d, x, y)) }
            }
            ticker.advance(100)
            await settle()
            left -= 100; n += 1
        }
    }

    private func silence(_ ms: Int64) async {
        var left = ms
        while left > 0 { ticker.advance(500); await settle(); left -= 500 }
    }

    private func distanceOfLastFix(from x: Double, _ y: Double) -> Double {
        guard let last = recorder.fixes.last else { return .infinity }
        return hypot(last.x - (x + RadioMapFixture.offsetX), last.y - (y + RadioMapFixture.offsetY))
    }

    /// `ble.changed` — 잡은 층의 전파지도를 다시 받아 좌표 계산을 새로 시작한다. 층 알림은 다시 나가지 않는다.
    func testRefetch_fetchesTheTrackedFloorAgain_andRestartsPositioning() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        XCTAssertEqual(fetches, ["b-1/3"])
        let before = recorder.fixes.count

        p.reloadAnchors(radioMaps: .refetch)
        await standAt(6.5, 1.5, 10_000)

        XCTAssertEqual(fetches, ["b-1/3", "b-1/3"])
        XCTAssertEqual(motions.count, 2, "계산을 새로 차렸다")
        XCTAssertEqual(motions.first?.stops, 1, "앞 계산의 움직임 입력은 껐다")
        XCTAssertTrue(p.isPositioning)
        XCTAssertGreaterThan(recorder.fixes.count, before)
        XCTAssertLessThan(distanceOfLastFix(from: 6.5, 1.5), 1.0)
        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertEqual(scanner.starts, 1)
    }

    /// 전파지도가 없던 층에 새로 올렸다 — 쓸 수 없다고 적어 둔 것도 버리고 다시 받아 좌표를 내기 시작한다.
    func testRefetch_aFloorThatHadNoMap_startsPositioningOnceAMapIsUploaded() async {
        mapAnswer = { ResRadioMap(buildingId: "b-1", floorId: "3", hasMap: false) }
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 5_000)
        XCTAssertFalse(p.isPositioning)

        mapAnswer = { RadioMapFixture.response() }
        p.reloadAnchors(radioMaps: .refetch)
        await standAt(6.5, 1.5, 10_000)

        XCTAssertEqual(fetches.count, 2)
        XCTAssertTrue(p.isPositioning)
        XCTAssertFalse(recorder.fixes.isEmpty)
    }

    /// 재동기화 — 받아 둔 지도는 잊지만 도는 계산은 그대로다. 그 층을 다시 잡을 때 새로 받는다.
    func testForget_keepsTheRunningCalculation_andFetchesAgainNextTime() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        let before = recorder.fixes.count

        p.reloadAnchors(radioMaps: .forget)
        await standAt(6.5, 1.5, 3_000)
        XCTAssertEqual(fetches.count, 1)
        XCTAssertEqual(motions.count, 1, "계산을 다시 차리지 않는다")
        XCTAssertGreaterThan(recorder.fixes.count, before)

        await silence(21_000)
        await standAt(6.5, 1.5, 10_000)
        XCTAssertEqual(recorder.floors, ["3", nil, "3"])
        XCTAssertEqual(fetches.count, 2, "잊은 지도는 다시 받는다")
    }

    /// 등록 목록만 바뀌어도(재동기화) 잡은 층의 기기가 바뀌었으면 그 층의 계산을 새로 차린다(옛 기기로 만든 지도라서).
    func testKeep_devicesOfTheTrackedFloorChanged_restartsPositioningWithoutAFloorEvent() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)

        var anchors = RadioMapFixture.anchors()
        anchors[0] = BleAnchor(id: anchors[0].id, name: anchors[0].name, mac: anchors[0].mac, isMaster: true)
        list = [BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: anchors), floor4]
        p.reloadAnchors()
        await standAt(6.5, 1.5, 10_000)

        XCTAssertEqual(fetches.count, 2)
        XCTAssertEqual(motions.count, 2)
        XCTAssertTrue(p.isPositioning)
        XCTAssertEqual(recorder.floors, ["3"])
    }

    /// 앞에 층이 끼어 번호가 밀려도 도는 계산은 그대로 이어 간다(들린 신호가 계산으로 계속 간다 — 끊기면 스캔을 다시 건다).
    func testKeep_floorNumbersShift_positioningKeepsReceivingPackets() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        let before = recorder.fixes.count

        list = [BleAnchorFloor(buildingId: "b-1", floorId: "2", anchors: [BleAnchor(id: 9, name: "Z", mac: "02:00:00:00:02:01")]),
                RadioMapFixture.floor(), floor4]
        p.reloadAnchors()
        await standAt(6.5, 1.5, 15_000)

        XCTAssertEqual(scanner.starts, 1, "계산이 신호를 계속 받는다(못 받으면 5초 뒤 스캔을 다시 건다)")
        XCTAssertEqual(fetches.count, 1)
        XCTAssertEqual(motions.count, 1)
        XCTAssertGreaterThan(recorder.fixes.count, before)
        XCTAssertLessThan(distanceOfLastFix(from: 6.5, 1.5), 1.0)
        XCTAssertEqual(recorder.floors, ["3"])
    }
}
