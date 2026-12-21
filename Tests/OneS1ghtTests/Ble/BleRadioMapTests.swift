//
//  BleRadioMapTests.swift
//  서버가 준 전파지도 → 좌표 계산이 쓰는 모양. 값은 전부 지어낸 것이다([RadioMapFixture]).
//  Android `BleRadioMapTest.kt` 와 같다.
//

import XCTest
@testable import OneS1ght

final class BleRadioMapTests: XCTestCase {

    private func ready(_ res: ResRadioMap, anchors: [BleAnchor] = RadioMapFixture.anchors(),
                       file: StaticString = #filePath, line: UInt = #line) -> BleRadioMap? {
        switch BleRadioMap.from(res, anchors: anchors) {
        case .ready(let map):
            return map
        case .unusable(let reason):
            XCTFail("쓸 수 있는 지도여야 한다: \(reason)", file: file, line: line)
            return nil
        }
    }

    private func unusable(_ res: ResRadioMap, file: StaticString = #filePath, line: UInt = #line) -> String {
        switch BleRadioMap.from(res, anchors: RadioMapFixture.anchors()) {
        case .ready:
            XCTFail("못 쓰는 지도여야 한다", file: file, line: line)
            return ""
        case .unusable(let reason):
            return reason
        }
    }

    private func cell(_ c: RadioMapCell, scanCount: Int) -> RadioMapCell {
        RadioMapCell(gridNo: c.gridNo, gridX: c.gridX, gridY: c.gridY, x0: c.x0, x1: c.x1, y0: c.y0, y1: c.y1,
                     cx: c.cx, cy: c.cy, status: c.status, scanCount: scanCount)
    }

    private func device(_ d: RadioMapDevice, rssiMin: [Int?], rssiMax: [Int?]) -> RadioMapDevice {
        RadioMapDevice(anchorId: d.anchorId, mac: d.mac, gridNo: d.gridNo, round: d.round, rssi: d.rssi,
                       rssiMin: rssiMin, rssiMax: rssiMax, hitCount: d.hitCount)
    }

    func testBuildsCellsDevicesAndOffset() throws {
        let map = try XCTUnwrap(ready(RadioMapFixture.response()))

        XCTAssertEqual(RadioMapFixture.cols * RadioMapFixture.rows - 1, map.index.cellCount, "막힌 칸은 갈 수 있는 칸에서 빠진다")
        XCTAssertEqual([RadioMapFixture.blockedGridNo], map.index.blockedCells.map(\.gridNo))
        XCTAssertEqual(1.0, map.index.gridSizeM, accuracy: 1e-9)
        XCTAssertEqual(4, map.index.anchorCount)
        XCTAssertEqual(4, map.deviceCount)
        XCTAssertEqual(RadioMapFixture.offsetX, map.offsetX, accuracy: 1e-9)
        XCTAssertEqual(RadioMapFixture.offsetY, map.offsetY, accuracy: 1e-9)
        XCTAssertEqual(90.0, try XCTUnwrap(map.compassDeg), accuracy: 1e-9)

        let indexes = RadioMapFixture.devices.map { map.anchorIndex($0.id) }
        XCTAssertEqual(Set([0, 1, 2, 3]), Set(indexes), "등록 기기마다 계산 안의 번호가 하나씩 있다")
        XCTAssertEqual(-1, map.anchorIndex(999))
    }

    func testCompassValueMayBeMissing() {
        XCTAssertNil(ready(RadioMapFixture.response(compassDeg: nil))?.compassDeg)
    }

    func testFloorsThatCannotBeUsed_sayWhy() {
        XCTAssertEqual("no map", unusable(ResRadioMap(hasMap: false)))
        XCTAssertEqual("sparse map", unusable(RadioMapFixture.response(sparse: true)))
        XCTAssertEqual("grid size", unusable(RadioMapFixture.response(gridSizeM: nil)))
        XCTAssertEqual("grid size", unusable(RadioMapFixture.response(gridSizeM: 0.0)))
    }

    func testWalkableCellThatWasNotCollected_isNotSupportedYet() {
        let cells = RadioMapFixture.cells().map { $0.gridNo == 5 ? cell($0, scanCount: 0) : $0 }

        XCTAssertEqual("uncollected cells=1", unusable(RadioMapFixture.response(cells: cells)))
    }

    func testTooFewCells() {
        let cells = RadioMapFixture.cells().filter { $0.gridNo <= 9 }

        XCTAssertEqual("cells=9", unusable(RadioMapFixture.response(cells: cells)))
    }

    func testFewerThanThreeDevicesHeardAcrossTheFloor() {
        let two = RadioMapFixture.devices.prefix(2).map { RadioMapFixture.device($0) }

        XCTAssertTrue(unusable(RadioMapFixture.response(devices: two)).hasPrefix("devices=2"))
    }

    func testDeviceHeardInOnlyAFewCells_isLeftOutOfTheCalculation() throws {
        let few = RadioMapFixture.cells().filter { $0.gridNo <= 8 }
        let extra = RadioMapFixture.device(RadioMapFixture.Device(id: 15, mac: "02:00:00:00:00:A5", x: 4.0, y: 0.0), cells: few)
        let devices = RadioMapFixture.devices.map { RadioMapFixture.device($0) } + [extra]
        let anchors = RadioMapFixture.anchors() + [BleAnchor(id: 15, name: "Anchor 15", mac: "02:00:00:00:00:A5")]

        let map = try XCTUnwrap(ready(RadioMapFixture.response(devices: devices), anchors: anchors))

        XCTAssertEqual(4, map.deviceCount)
        XCTAssertEqual(-1, map.anchorIndex(15))
    }

    func testTwoCollectedAddressesForOneRegisteredDevice_keepsTheOneWithMoreRows() throws {
        let first = RadioMapFixture.devices[0]
        let few = RadioMapFixture.cells().filter { $0.gridNo <= 8 }
        let shadow = RadioMapFixture.device(
            RadioMapFixture.Device(id: first.id, mac: "02:00:00:00:00:B1", x: first.x, y: first.y), cells: few
        )
        let devices = [shadow] + RadioMapFixture.devices.map { RadioMapFixture.device($0) }

        let map = try XCTUnwrap(ready(RadioMapFixture.response(devices: devices)))

        XCTAssertEqual(4, map.index.anchorCount)
        XCTAssertEqual(first.mac, map.index.anchors[map.anchorIndex(first.id)].mac, "수집값이 많은 주소를 쓴다")
    }

    /// 최소·최대가 있으면 양끝 하나씩을 뺀 평균을, 없으면(nil) 대표값을 그대로 쓴다.
    func testMinAndMaxTrimTheValue_missingOnesLeaveItAsIs() throws {
        func valueOfFirstCell(_ change: (RadioMapDevice) -> RadioMapDevice) throws -> Float {
            let devices = RadioMapFixture.devices.map { RadioMapFixture.device($0) }
            let map = try XCTUnwrap(ready(RadioMapFixture.response(devices: [change(devices[0])] + devices.dropFirst())))
            let a = map.index.anchorCount
            let cell = map.index.cellIndexOfGridNo(1)
            return map.index.byRoundRaw[0][cell * a + map.anchorIndex(RadioMapFixture.devices[0].id)]
        }
        let plain = Float(RadioMapFixture.rssiAt(RadioMapFixture.devices[0], 0.5, 0.5))

        XCTAssertEqual(plain, try valueOfFirstCell { d in
            device(d, rssiMin: d.rssi.map { _ in nil }, rssiMax: d.rssi.map { _ in nil })
        }, accuracy: 1e-4)
        // 10번 들린 값에서 (대표값-8)과 (대표값+2)를 빼면 평균이 0.75 올라간다.
        let trimmed = try valueOfFirstCell { d in device(d, rssiMin: d.rssi.map { $0 - 8 }, rssiMax: d.rssi.map { $0 + 2 }) }
        XCTAssertEqual(plain + 0.75, trimmed, accuracy: 1e-4)
        XCTAssertNotEqual(plain, trimmed)
    }
}

// MARK: - 기기 자리 맞추기 후보 칸 (큰 지도에서 칸 수 제곱이 되지 않게)

final class RadioMapIndexAnchorFitTests: XCTestCase {

    /// 칸이 64 이하인 지도는 예전처럼 모든 칸을 자리로 본다 — 수집값이 없는 칸(NaN)도.
    func testSmallMap_looksAtEveryCell() {
        let n = RadioMapIndex.anchorFitCandidates
        var raw = [Float](repeating: -60, count: n * 2)
        raw[5 * 2 + 1] = .nan
        XCTAssertEqual(RadioMapIndex.anchorFitCandidateCells(raw, anchor: 1, anchorCount: 2, cellCount: n), Array(0..<n))
    }

    /// 더 큰 지도 — 그 기기가 센 칸 위 64개만, NaN 은 빼고 같은 세기면 칸 번호가 작은 것 먼저, 고른 뒤 칸 번호 순서로.
    func testBigMap_strongestSixtyFourHeardCells_inCellOrder() {
        let n = 100
        var raw = [Float](repeating: .nan, count: n * 2)
        for ci in 0..<n {
            raw[ci * 2] = -40                          // 다른 기기(0번) — 섞이지 않아야 한다
            raw[ci * 2 + 1] = -Float(ci % 50)          // 칸 k 와 k+50 이 같은 세기
        }
        raw[0 * 2 + 1] = .nan                          // 가장 센 자리의 한 칸은 수집값이 없다

        let got = RadioMapIndex.anchorFitCandidateCells(raw, anchor: 1, anchorCount: 2, cellCount: n)

        var want = [50, 32]                            // 0 dB 은 50번만 · 32 dB 은 둘 중 작은 번호(32)만 들어간다
        for k in 1...31 { want += [k, k + 50] }
        XCTAssertEqual(got, want.sorted())
        XCTAssertEqual(got.count, RadioMapIndex.anchorFitCandidates)
    }
}

extension RadioMapIndexAnchorFitTests {
    /// 표와 크기가 맞지 않는 값이 와도 앱을 멈추지 않는다 — 그 기기의 자리 맞추기만 건너뛴다.
    func testMismatchedSizes_returnNoCandidates_withoutCrashing() {
        let raw = [Float](repeating: -60, count: 10)
        XCTAssertEqual(RadioMapIndex.anchorFitCandidateCells(raw, anchor: 0, anchorCount: 1, cellCount: 200), [])
        XCTAssertEqual(RadioMapIndex.anchorFitCandidateCells(raw, anchor: 2, anchorCount: 2, cellCount: 5), [])
        XCTAssertEqual(RadioMapIndex.anchorFitCandidateCells(raw, anchor: 0, anchorCount: 0, cellCount: 5), [])
        XCTAssertEqual(RadioMapIndex.anchorFitCandidateCells(raw, anchor: 0, anchorCount: 1, cellCount: -1), [])
        XCTAssertEqual(RadioMapIndex.anchorFitCandidateCells(raw, anchor: 0, anchorCount: 2, cellCount: Int.max), [])
    }
}
