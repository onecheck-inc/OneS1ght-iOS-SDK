//
//  BleFloorProviderTests.swift
//  스캔 → 등록 기기 가림 → 층 고름 → `didDetectFloor` 까지, 그리고 전파지도가 있는 층에서는 `didUpdate` 까지
//  한 줄로 본다. Android `BleFloorProviderTest` 와 같은 경우를 같은 숫자로 본다(iOS 가 사양 — 두 플랫폼이 같게).
//  스캐너·움직임·서버는 가짜, 시계·되풀이는 손으로 돌린다. 값은 전부 지어낸 것이다.
//

import XCTest
@testable import OneS1ght

// MARK: - 가짜들

/// 손으로 돌리는 시계 + 되풀이. `advance(_:)` 가 그 사이 돌 차례가 된 일을 시각 순서대로 부른다.
@MainActor
final class ManualBleTicker: BleTicker {
    private final class Entry: BleTickHandle {
        let interval: Int64
        var due: Int64
        let action: @MainActor () -> Void
        var cancelled = false
        init(interval: Int64, due: Int64, action: @escaping @MainActor () -> Void) {
            self.interval = interval; self.due = due; self.action = action
        }
        func cancel() { cancelled = true }
    }

    private(set) var now: Int64 = 0
    private var entries: [Entry] = []

    func every(_ ms: Int64, _ action: @escaping @MainActor () -> Void) -> BleTickHandle {
        let e = Entry(interval: ms, due: now + ms, action: action)
        entries.append(e)
        return e
    }

    func advance(_ ms: Int64) {
        let target = now + ms
        while true {
            entries.removeAll { $0.cancelled }
            guard let next = entries.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) else { break }
            now = next.due
            next.due += next.interval
            next.action()
        }
        now = target
    }
}

@MainActor
final class FakeBleScanner: BleScanner {
    var result: BleScanStart = .ok
    private(set) var onAdvert: ((BleAdvert) -> Void)?
    private(set) var onFailed: ((BleScanFailure) -> Void)?
    private(set) var starts = 0
    private(set) var stops = 0
    let clock: () -> Int64

    init(clock: @escaping () -> Int64) { self.clock = clock }

    func start(onAdvert: @escaping (BleAdvert) -> Void, onFailed: @escaping (BleScanFailure) -> Void) -> BleScanStart {
        starts += 1
        if result == .ok {
            self.onAdvert = onAdvert
            self.onFailed = onFailed
        }
        return result
    }

    func stop() {
        stops += 1
        onAdvert = nil
        onFailed = nil
    }

    /// 주소로 들린 광고(Android 스캔과 같은 모양 — 맞추기 규칙은 두 플랫폼 공통).
    func hear(_ address: String, rssi: Int = -40) {
        onAdvert?(BleAdvert(address: address, name: nil, dataBlocks: [], rssi: rssi, atMs: clock()))
    }

    /// 이름으로만 들린 광고(iPhone 처럼 주소가 없다).
    func hear(name: String, rssi: Int = -40) {
        onAdvert?(BleAdvert(address: nil, name: name, dataBlocks: [], rssi: rssi, atMs: clock()))
    }

    func fail(_ failure: BleScanFailure) { onFailed?(failure) }
}

@MainActor
final class BleRecorder: PositioningProviderDelegate {
    var floors: [String?] = []
    var reports: [(SdkErrorCode, String)] = []
    var stops: [Bool] = []
    var fixes: [Coordinates] = []
    var fixFloors = Set<String>()
    var fixTimes = Set<Date>()

    func provider(_ p: PositioningProvider, didUpdate coordinates: Coordinates, floorId: String, at capturedAt: Date) {
        fixes.append(coordinates)
        fixFloors.insert(floorId)
        fixTimes.insert(capturedAt)
    }

    func provider(_ p: PositioningProvider, didDetectZone zoneId: String, status: ZoneEventStatus, floorId: String,
                  at occurredAt: Date) {}

    func provider(_ p: PositioningProvider, didDetectFloor floorId: String?) { floors.append(floorId) }

    func provider(_ p: PositioningProvider, didReport code: SdkErrorCode, context: String) { reports.append((code, context)) }

    func provider(_ p: PositioningProvider, didStopUnexpectedly retryable: Bool, context: String) { stops.append(retryable) }
}

// MARK: - 층 판정

@MainActor
final class BleFloorProviderFloorTests: XCTestCase {

    private var ticker: ManualBleTicker!
    private var scanner: FakeBleScanner!
    private var recorder: BleRecorder!
    private var logs: [String] = []

    private let twoFloors = [
        BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [BleAnchor(id: 1, name: "A", mac: "02:00:00:00:03:01"),
                                                                 BleAnchor(id: 2, name: "B", mac: "02:00:00:00:03:02")]),
        BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [BleAnchor(id: 3, name: "C", mac: "02:00:00:00:04:01")]),
    ]

    override func setUp() async throws {
        ticker = ManualBleTicker()
        let t = ticker!
        scanner = FakeBleScanner(clock: { t.now })
        recorder = BleRecorder()
        logs = []
    }

    private func provider(_ anchors: [BleAnchorFloor]? = nil) -> BleFloorProvider {
        let list = anchors ?? twoFloors
        let t = ticker!
        let p = BleFloorProvider(anchors: { list }, scanner: scanner, ticker: t, nowMs: { t.now })
        p.delegate = recorder
        p.logSink = { [weak self] _, line in self?.logs.append(line) }
        return p
    }

    /// 0.5초씩 흘리며 그때마다 `address` 가 들리게 한다.
    private func hearFor(_ ms: Int64, _ address: String?, rssi: Int = -40) {
        var left = ms
        while left > 0 {
            if let address { scanner.hear(address, rssi: rssi) }
            ticker.advance(500)
            left -= 500
        }
    }

    func testReportsTheFloorWhoseDevicesAreHeard() {
        let p = provider()
        p.start()
        XCTAssertTrue(p.isRunning)
        XCTAssertEqual(scanner.starts, 1)

        hearFor(1_000, "02:00:00:00:03:01")

        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertEqual(p.detectedFloor?.floorId, "3")
        XCTAssertTrue(recorder.fixes.isEmpty, "전파지도를 받을 길이 없으면 층까지만 찾는다")
        XCTAssertTrue(recorder.reports.isEmpty)
        XCTAssertEqual(logs.count, 2, "시작 한 줄 + 층 한 줄")
    }

    func testUnregisteredDevicesNeverDecideAFloor_andE3007IsReportedOnce() {
        let p = provider()
        p.start()

        hearFor(19_500, "02:00:00:00:99:99")
        XCTAssertTrue(recorder.reports.isEmpty)
        hearFor(20_000, "02:00:00:00:99:99")

        XCTAssertTrue(recorder.floors.isEmpty)
        XCTAssertEqual(recorder.reports.map(\.0), [.floorNotDetected])
        XCTAssertTrue(recorder.reports[0].1.contains("heard=0"))
        XCTAssertTrue(p.isRunning, "못 찾아도 스캔은 이어 간다")
    }

    func testMovingToAnotherFloorReportsTheNewOne() {
        let p = provider()
        p.start()
        hearFor(1_000, "02:00:00:00:03:01")
        hearFor(5_000, "02:00:00:00:04:01")

        XCTAssertEqual(recorder.floors, ["3", "4"])
    }

    func testSilenceFor20sLosesTheFloor() {
        let p = provider()
        p.start()
        hearFor(1_000, "02:00:00:00:03:01")
        hearFor(21_000, nil)

        XCTAssertEqual(recorder.floors, ["3", nil])
        XCTAssertNil(p.detectedFloor)
    }

    func testStopReleasesTheScannerAndClearsTheFloor() {
        let p = provider()
        p.start()
        hearFor(1_000, "02:00:00:00:03:01")
        p.stop()

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(scanner.stops, 1)
        XCTAssertEqual(recorder.floors, ["3", nil])

        hearFor(3_000, "02:00:00:00:03:01")   // 멈춘 뒤에는 아무것도 올리지 않는다
        XCTAssertEqual(recorder.floors.count, 2)

        p.start()                              // 다시 켜면 처음부터 다시 찾는다
        hearFor(1_000, "02:00:00:00:04:01")
        XCTAssertEqual(recorder.floors, ["3", nil, "4"])
    }

    func testStartFailuresMapToExistingCodes_withoutRetry() {
        for (result, code) in [(BleScanStart.bluetoothOff, SdkErrorCode.bluetoothOff),
                               (.permissionDenied, .permissionDenied),
                               (.unsupported, .deviceNotSupported)] {
            recorder.reports.removeAll()
            recorder.stops.removeAll()
            scanner.result = result
            let p = provider()
            p.start()

            XCTAssertFalse(p.isRunning)
            XCTAssertEqual(recorder.reports.map(\.0), [code])
            XCTAssertEqual(recorder.stops, [false], "사람이 풀어야 하는 실패 — 다시 켜 보지 않는다")
        }
    }

    func testNoRegisteredDevices_stopsWithoutScanning() {
        let p = provider([BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: []),
                          BleAnchorFloor(buildingId: "", floorId: "4", anchors: [BleAnchor(id: 1, name: "A")])])
        p.start()

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(scanner.starts, 0)
        XCTAssertEqual(recorder.reports.map(\.0), [.floorNotDetected])
        XCTAssertEqual(recorder.stops, [false])
    }

    func testScanFailureWhileRunning_isReportedAsRetryable() {
        let p = provider()
        p.start()
        hearFor(1_000, "02:00:00:00:03:01")
        scanner.fail(.other(code: 2))

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(recorder.floors, ["3", nil])
        XCTAssertEqual(recorder.stops, [true])
    }

    /// iPhone 만의 경우 — 상태를 모른 채 시작했다가(첫 실행) 나중에 Bluetooth 꺼짐이 정해졌다. 처음 못 건 것과 같다.
    func testBluetoothTurnsOutOffAfterStart_isNotRetried() {
        let p = provider()
        p.start()
        scanner.fail(.stopped(.bluetoothOff))

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(recorder.reports.map(\.0), [.bluetoothOff])
        XCTAssertEqual(recorder.stops, [false])
    }

    func testUnknownSignalStrengthIsIgnored() {
        let p = provider()
        p.start()
        hearFor(3_000, "02:00:00:00:03:01", rssi: 127)

        XCTAssertTrue(recorder.floors.isEmpty)
    }

    /// iPhone 은 주소가 없다 — 광고 이름으로 맞춘다(띄어쓰기·대소문자 무시).
    func testNameOnlyAdvertsDecideTheFloor() {
        let p = provider([BleAnchorFloor(buildingId: "b-1", floorId: "14", anchors: [BleAnchor(id: 1, name: "AN500:03:64")])])
        p.start()
        for _ in 0..<2 {
            scanner.hear(name: "an500:03:64")
            ticker.advance(500)
        }
        XCTAssertEqual(recorder.floors, ["14"])
    }

    /// 마스터(2026-12-19) — 기기가 많은 층으로 쏠리지 않고 마스터가 센 층을 고른다.
    func testMasterDecidesTheFloorOverAFloorWithMoreDevices() {
        let mine = BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
            BleAnchor(id: 1, name: "M3", mac: "02:00:00:00:03:01", isMaster: true),
            BleAnchor(id: 2, name: "B", mac: "02:00:00:00:03:02")])
        let upstairs = BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: (0..<8).map { i in
            BleAnchor(id: Int64(10 + i), name: "U\(i)", mac: String(format: "02:00:00:00:04:%02X", i), isMaster: i == 0)
        })
        let p = provider([mine, upstairs])
        p.start()
        for _ in 0..<4 {
            scanner.hear("02:00:00:00:03:01", rssi: -62)
            scanner.hear("02:00:00:00:03:02", rssi: -62)
            for i in 0..<8 { scanner.hear(String(format: "02:00:00:00:04:%02X", i), rssi: -85) }
            ticker.advance(500)
        }
        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertTrue(logs.contains { $0.contains("(master)") })
    }
}
