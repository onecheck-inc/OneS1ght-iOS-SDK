//
//  BleCrashSafetyTests.swift
//  SDK 는 남의 앱 안에서 돈다 — 서버·스캔·센서가 이상한 값을 줘도 BLE 측위는 멈출 수 있지만 앱은 죽지 않는다(2026-12-21 사용자).
//  지어낸 이상값(칸 0개 · 기기 0대 · 아주 큰 칸 번호 · 세기 극단값 · 배열 길이 불일치 · 나침반 NaN · 터무니없는 칸 좌표 ·
//  숫자가 아닌 센서 시각)을 넣어 끝까지 도는지 본다. 값은 전부 지어낸 것이다.
//

import XCTest
@testable import OneS1ght

final class BleCrashSafetyTests: XCTestCase {

    private func outcome(_ res: ResRadioMap) -> BleRadioMap.Outcome {
        BleRadioMap.from(res, anchors: RadioMapFixture.anchors())
    }

    private func reason(_ res: ResRadioMap) -> String? {
        if case .unusable(let reason) = outcome(res) { return reason }
        return nil
    }

    /// 지도를 만들고 그 지도로 계산을 20초 돌려 본다 — 좌표가 나오든 안 나오든 끝까지 돌면 된다.
    private func runTracker(_ map: BleRadioMap) {
        let motion = FakeMotion()
        let tracker = BlePositionTracker(map: map, motion: motion)
        tracker.start()
        var now: Int64 = 10_000
        for n in 0..<200 {
            if n % 2 == 0 {
                for d in RadioMapFixture.devices {
                    tracker.onPacket(anchorIndex: map.anchorIndex(d.id), atMs: now, rssi: RadioMapFixture.rssiAt(d, 3.5, 2.5), nowMs: now)
                }
            }
            now += BlePositionTracker.tickMs
            _ = tracker.tick(nowMs: now)
        }
        tracker.stop()
    }

    private func cell(_ c: RadioMapCell, gridNo: Int? = nil, x1: Double? = nil, cx: Double? = nil) -> RadioMapCell {
        RadioMapCell(gridNo: gridNo ?? c.gridNo, gridX: c.gridX, gridY: c.gridY, x0: c.x0, x1: x1 ?? c.x1, y0: c.y0, y1: c.y1,
                     cx: cx ?? c.cx, cy: c.cy, status: c.status, scanCount: c.scanCount)
    }

    // MARK: - 개수가 0

    func testNoCells_isUnusable() {
        XCTAssertEqual(reason(RadioMapFixture.response(cells: [], devices: [])), "cells=0")
    }

    func testNoDevices_isUnusable() {
        let r = reason(RadioMapFixture.response(devices: []))
        XCTAssertNotNil(r)
        XCTAssertTrue(r?.hasPrefix("devices=0") ?? false, r ?? "")
    }

    // MARK: - 칸 번호

    /// 칸 번호가 정수 끝에 붙어 있어도 — 예전엔 칸 번호 × 10 이 넘쳐 앱이 멈췄다.
    func testHugeAndNegativeGridNumbers_buildAMap() throws {
        for base in [Int.max - 100, Int.min + 1] {
            let cells = RadioMapFixture.cells().map { cell($0, gridNo: base + $0.gridNo) }
            let res = RadioMapFixture.response(cells: cells)
            guard case .ready(let map) = outcome(res) else { return XCTFail("칸 번호만 바꾼 지도는 쓸 수 있어야 한다") }
            XCTAssertEqual(map.index.cellCount, RadioMapFixture.cells().count - 1)
            runTracker(map)
        }
    }

    /// 기기 수집값이 없는 칸 번호·이상한 회차를 가리켜도 그 줄만 버린다.
    func testDeviceRowsPointingAtUnknownCellsOrRounds_areDropped() throws {
        let devices = RadioMapFixture.devices.map { d -> RadioMapDevice in
            let base = RadioMapFixture.device(d)
            return RadioMapDevice(anchorId: base.anchorId, mac: base.mac,
                                  gridNo: base.gridNo + [Int.max, Int.min, -1, 0],
                                  round: base.round + [1, 9, Int.min, Int.max],
                                  rssi: base.rssi + [-60, -60, -60, -60],
                                  rssiMin: base.rssiMin + [nil, nil, nil, nil], rssiMax: base.rssiMax + [nil, nil, nil, nil],
                                  hitCount: base.hitCount + [10, 10, 10, 10])
        }
        guard case .ready(let map) = outcome(RadioMapFixture.response(devices: devices)) else { return XCTFail("쓸 수 있어야 한다") }
        runTracker(map)
    }

    // MARK: - 세기 극단값

    func testExtremeSignalValues_doNotCrash() {
        let devices = RadioMapFixture.devices.map { d -> RadioMapDevice in
            let base = RadioMapFixture.device(d)
            let n = base.rssi.count
            return RadioMapDevice(anchorId: base.anchorId, mac: base.mac, gridNo: base.gridNo, round: base.round,
                                  rssi: (0..<n).map { i in [Int.min, Int.max, -120, -1, 0, base.rssi[i]][i % 6] },
                                  rssiMin: (0..<n).map { i in i % 3 == 0 ? Int.min : (i % 3 == 1 ? Int.max : nil) },
                                  rssiMax: (0..<n).map { i in i % 3 == 0 ? Int.max : (i % 3 == 1 ? Int.min : nil) },
                                  hitCount: (0..<n).map { i in [Int.max, Int.min, 0, 4, 10][i % 5] })
        }
        if case .ready(let map) = outcome(RadioMapFixture.response(devices: devices)) { runTracker(map) }
    }

    /// 스캔이 극단 세기를 줘도 계산기는 그 광고를 버린다.
    func testExtremeScanSignalValues_areIgnoredByTheTracker() {
        let map = RadioMapFixture.map()
        let tracker = BlePositionTracker(map: map, motion: FakeMotion())
        tracker.start()
        for rssi in [Int.min, Int.max, 0, 127, -121] {
            tracker.onPacket(anchorIndex: 0, atMs: 10_000, rssi: rssi, nowMs: 10_000)
            tracker.onPacket(anchorIndex: Int.max, atMs: 10_000, rssi: -60, nowMs: 10_000)
            tracker.onPacket(anchorIndex: Int.min, atMs: 10_000, rssi: -60, nowMs: 10_000)
        }
        XCTAssertNil(tracker.tick(nowMs: 10_100))
        XCTAssertEqual(tracker.lastPacketMs, 0, "범위 밖 세기·번호는 받지 않는다")
    }

    // MARK: - 배열 길이 불일치

    func testDeviceArraysOfDifferentLengths_useTheShortest() {
        let devices = RadioMapFixture.devices.map { d -> RadioMapDevice in
            let base = RadioMapFixture.device(d)
            return RadioMapDevice(anchorId: base.anchorId, mac: base.mac,
                                  gridNo: base.gridNo + [1, 2, 3], round: Array(base.round.dropLast(5)), rssi: base.rssi,
                                  rssiMin: Array(base.rssiMin.prefix(3)), rssiMax: [], hitCount: base.hitCount + [10])
        }
        if case .ready(let map) = outcome(RadioMapFixture.response(devices: devices)) { runTracker(map) }
    }

    // MARK: - 나침반 · 칸 크기 · 칸 좌표

    /// 나침반 값이 숫자가 아니어도 지도는 쓰고, 계산기는 나침반 없이 돈다.
    func testCompassNaN_mapIsUsable_andTrackingRuns() throws {
        let res = RadioMapFixture.response(compassDeg: .nan)
        guard case .ready(let map) = outcome(res) else { return XCTFail("쓸 수 있어야 한다") }
        XCTAssertTrue(map.compassDeg?.isNaN ?? false)
        runTracker(map)
    }

    func testGridSizeThatIsNotANumberOrAbsurd_isUnusable() {
        for size in [Double.nan, .infinity, -1, 0, 1_000] {
            XCTAssertEqual(reason(RadioMapFixture.response(gridSizeM: size)), "grid size", "\(size)")
        }
    }

    /// 칸 좌표가 숫자가 아니거나 터무니없으면 그 층은 층만 알린다 — 벽 판정이 칸 넓이만큼 메모리를 쓰다 앱이 죽지 않게.
    func testAbsurdCellGeometry_isUnusable() throws {
        let base = RadioMapFixture.cells()
        let blockedIndex = try XCTUnwrap(base.firstIndex { $0.status == "BLOCKED" })
        let cases: [(Int, Double?, Double?)] = [
            (blockedIndex, 1e9, nil),         // 막힌 칸 한 변이 1,000,000 km
            (0, .infinity, nil),
            (0, nil, .nan),
            (0, nil, 50_000),                 // 중심이 50 km 밖
        ]
        // 수집값은 멀쩡한 칸으로 만든다(테스트 도구의 세기 계산은 NaN 을 못 다룬다) — 칸 좌표만 망가뜨린다.
        let devices = RadioMapFixture.devices.map { RadioMapFixture.device($0, cells: base) }
        for (i, x1, cx) in cases {
            var cells = base
            cells[i] = cell(cells[i], x1: x1, cx: cx)
            XCTAssertEqual(reason(RadioMapFixture.response(cells: cells, devices: devices)), "cell bounds",
                           "\(i) \(String(describing: x1)) \(String(describing: cx))")
        }
    }

    // MARK: - 센서 시각

    func testSensorTimeThatIsNotANumber_doesNotCrash() {
        XCTAssertEqual(BleClock.ms(fromUptime: .nan), 0)
        XCTAssertEqual(BleClock.ms(fromUptime: .infinity), 0)
        XCTAssertEqual(BleClock.ms(fromUptime: -.infinity), 0)
        XCTAssertEqual(BleClock.ms(fromUptime: 1e300), Int64.max)
        XCTAssertEqual(BleClock.ms(fromUptime: -1e300), Int64.min)
        XCTAssertEqual(BleClock.ms(fromUptime: 12.3456), 12_346)
    }
}

// MARK: - provider (스캔이 준 이상값)

@MainActor
final class BleProviderCrashSafetyTests: XCTestCase {

    /// 스캔 세기 극단값 · 빈 이름 · 이상한 광고 데이터가 와도 층 판정은 그대로 돈다.
    func testExtremeAdverts_doNotCrashTheProvider() {
        let ticker = ManualBleTicker()
        let scanner = FakeBleScanner(clock: { ticker.now })
        let floors = [BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
            BleAnchor(id: 1, name: "A", mac: "02:00:00:00:03:01"), BleAnchor(id: 2, name: "", mac: "02:00:00:00:03:02")])]
        let p = BleFloorProvider(anchors: { floors }, scanner: scanner, ticker: ticker, nowMs: { ticker.now })
        let recorder = BleRecorder()
        p.delegate = recorder
        p.start()
        for _ in 0..<10 {
            for rssi in [Int.min, Int.max, 0, -127] { scanner.hear("02:00:00:00:03:01", rssi: rssi) }
            scanner.hear(name: "", rssi: -50, peripheral: UUID())
            scanner.hear(name: "A", rssi: Int.min, peripheral: UUID())
            scanner.hearAdvert(BleAdvert(address: "zz", name: nil, dataBlocks: [Data(), Data([0x01]), Data(repeating: 0xFF, count: 64)],
                                         rssi: -50, atMs: ticker.now))
            ticker.advance(500)
        }
        XCTAssertTrue(p.isRunning)
    }
}
