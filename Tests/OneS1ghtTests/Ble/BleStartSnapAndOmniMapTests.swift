//
//  BleStartSnapAndOmniMapTests.swift
//  (iOS 만) 켠 직후 바로 붙이기 — `GridHmmSettings.snapAfterStart`, 네 방향 평균 지도만 쓰기 — `GridHmmSettings.omniMapOnly`.
//  지어낸 넓은 방(14 × 9 칸)에서 칸별 확률을 직접 만들어 넣고, 점이 어떻게 움직이는지만 본다.
//  실제 장소의 정확도를 재는 테스트가 아니다.
//
//  · 켜면 첫 자리를 잡은 뒤 `GridHmmConstants.startSnapTicks` tick 동안은 느린 이동 · 멈춤 고정 없이 바로 붙인다.
//  · 그 시간이 지나면 켜든 끄든 좌표가 같다.
//  · 끄면(기본) 예전 그대로다 — Android 와 같은 계산.
//

import XCTest
@testable import OneS1ght

final class BleStartSnapAndOmniMapTests: XCTestCase {

    private static let cols = 14
    private static let rows = 9

    private static let devices = [
        RadioMapFixture.Device(id: 21, mac: "02:00:00:00:00:B1", x: 0.0, y: 0.0),
        RadioMapFixture.Device(id: 22, mac: "02:00:00:00:00:B2", x: Double(cols), y: 0.0),
        RadioMapFixture.Device(id: 23, mac: "02:00:00:00:00:B3", x: 0.0, y: Double(rows)),
        RadioMapFixture.Device(id: 24, mac: "02:00:00:00:00:B4", x: Double(cols), y: Double(rows)),
    ]

    private static func wideMap() -> BleRadioMap {
        let cells: [RadioMapCell] = (0..<rows).flatMap { gy in
            (0..<cols).map { gx in
                RadioMapCell(
                    gridNo: gy * cols + gx + 1, gridX: gx, gridY: gy,
                    x0: Double(gx), x1: Double(gx) + 1.0, y0: Double(gy), y1: Double(gy) + 1.0,
                    cx: Double(gx) + 0.5, cy: Double(gy) + 0.5,
                    status: "DONE", scanCount: 4
                )
            }
        }
        let anchors = devices.map { BleAnchor(id: $0.id, name: "Anchor \($0.id)", mac: $0.mac) }
        let response = RadioMapFixture.response(cells: cells, devices: devices.map { RadioMapFixture.device($0, cells: cells) })
        guard case .ready(let map) = BleRadioMap.from(response, anchors: anchors) else {
            fatalError("fixture map must be usable")
        }
        return map
    }

    private let index = BleStartSnapAndOmniMapTests.wideMap().index

    /// 칸 (열, 행) 의 순번.
    private func cell(_ gx: Int, _ gy: Int) -> Int {
        index.cells.firstIndex { $0.gridX == gx && $0.gridY == gy }!
    }

    private var a: Int { cell(2, 2) }
    private var b: Int { cell(11, 6) }

    private func distance(_ x: Double, _ y: Double, to c: Int) -> Double {
        hypot(x - index.cells[c].cx, y - index.cells[c].cy)
    }

    /// 한 칸에 확률이 몰려 있고 나머지는 방 전체에 고르게 깔린 확률(합 1).
    private func belief(at c: Int) -> [Double] {
        let n = index.cellCount
        var p = [Double](repeating: 0.03 / Double(n), count: n)
        p[c] += 0.97
        return p
    }

    /// 엔진이 [peak] 칸을 골랐다고 넘겨주는 좌표.
    private func estimate(_ peak: Int) -> Estimate {
        let c = index.cells[peak]
        return Estimate(
            x: c.cx, y: c.cy, rawX: c.cx, rawY: c.cy,
            peakIndex: peak, gridNo: c.gridNo, gridX: c.gridX, gridY: c.gridY,
            confidence: 0.9, bleUsed: 4, initialized: true
        )
    }

    // MARK: - 점 다듬기 (PositionStabilizer)

    /// [a] 에서 [ticksAtA] tick 서 있다가 고른 칸이 [b] 로 바뀐다. 바뀐 뒤 tick 마다의 좌표를 돌려준다.
    private func switchPlace(_ s: PositionStabilizer, ticksAtA: Int, ticksAtB: Int, then motion: MotionState) -> [Estimate] {
        for _ in 0..<ticksAtA { _ = s.apply(estimate(a), belief: belief(at: a), motion: .stationary) }
        return (0..<ticksAtB).map { _ in s.apply(estimate(b), belief: belief(at: b), motion: motion) }
    }

    func testStabilizer_off_crawlsTowardTheNewPlace() {
        let s = PositionStabilizer(index: index)
        let out = switchPlace(s, ticksAtA: GridHmmConstants.initSnapTicks + 2, ticksAtB: 5, then: .stationary)
        XCTAssertTrue(distance(out.last!.x, out.last!.y, to: a) < 1.0, "끄면 서 있을 때 한 tick 에 조금씩만 옮긴다")
    }

    func testStabilizer_on_snapsToTheNewPlaceRightAfterStart() {
        let s = PositionStabilizer(index: index, snapAfterStart: true)
        let out = switchPlace(s, ticksAtA: GridHmmConstants.initSnapTicks + 2, ticksAtB: 1, then: .stationary)
        XCTAssertTrue(distance(out[0].x, out[0].y, to: b) < 0.5, "켠 직후에는 고른 자리에 바로 붙는다")
        XCTAssertEqual(1.0, s.lastAlpha, accuracy: 1e-12)
    }

    func testStabilizer_on_doesNotFreezeRightAfterStart() {
        let ticks = PositionStabilizer.zuptWarmupObsUpdates + 5
        XCTAssertTrue(ticks <= GridHmmConstants.startSnapTicks, "아래는 바로 붙이는 시간 안에서 본다")
        let off = PositionStabilizer(index: index)
        let on = PositionStabilizer(index: index, snapAfterStart: true)
        for _ in 0..<ticks {
            _ = off.apply(estimate(a), belief: belief(at: a), motion: .stationary)
            _ = on.apply(estimate(a), belief: belief(at: a), motion: .stationary)
        }
        XCTAssertTrue(off.lastZuptFrozen, "끄면 서 있을 때 점을 고정한다")
        XCTAssertFalse(on.lastZuptFrozen, "켠 직후에는 고정하지 않는다")
    }

    func testStabilizer_on_isTheSameAsOffOnceTheStartTimeIsOver() {
        let after = GridHmmConstants.startSnapTicks + 3
        let off = switchPlace(PositionStabilizer(index: index), ticksAtA: after, ticksAtB: 10, then: .walking)
        let on = switchPlace(PositionStabilizer(index: index, snapAfterStart: true), ticksAtA: after, ticksAtB: 10, then: .walking)
        XCTAssertEqual(off, on, "바로 붙이는 시간이 지나면 켜든 끄든 같다")
        XCTAssertTrue(distance(on[0].x, on[0].y, to: a) < 1.0, "그 뒤로는 다시 조금씩만 옮긴다")
    }

    // MARK: - 칸 고르기 (PositionPicker)

    /// [a] 에서 [ticksAtA] 번 고른 뒤 확률이 [b] 로 옮겨 간다. 옮겨 간 뒤 tick 마다의 좌표를 돌려준다.
    private func pickerSwitch(snapAfterStart: Bool, ticksAtA: Int, ticksAtB: Int) -> [Estimate] {
        let settings = GridHmmSettings()
        settings.snapAfterStart = snapAfterStart
        let picker = PositionPicker(index: index, graph: CellGraph(index), settings: settings, tuning: GridHmmTuning())
        for i in 0..<ticksAtA { _ = picker.pick(belief(at: a), bleUsed: 4, motion: .stationary, obsUpdates: 1 + i) }
        return (0..<ticksAtB).map { i in
            picker.pick(belief(at: b), bleUsed: 4, motion: .stationary, obsUpdates: 1 + ticksAtA + i)
        }
    }

    func testPicker_off_movesThePointSlowly() {
        let out = pickerSwitch(snapAfterStart: false, ticksAtA: GridHmmConstants.initSnapTicks + 2, ticksAtB: 1)
        XCTAssertTrue(distance(out[0].x, out[0].y, to: a) < 1.0, "끄면 점이 조금씩만 다가간다")
    }

    func testPicker_on_putsThePointOnThePickedPlaceRightAfterStart() {
        let out = pickerSwitch(snapAfterStart: true, ticksAtA: GridHmmConstants.initSnapTicks + 2, ticksAtB: 1)
        XCTAssertEqual(out[0].rawX, out[0].x, accuracy: 1e-12)
        XCTAssertEqual(out[0].rawY, out[0].y, accuracy: 1e-12)
        XCTAssertTrue(distance(out[0].x, out[0].y, to: b) < 0.5, "켠 직후에는 고른 자리에 바로 둔다")
    }

    func testPicker_on_isTheSameAsOffOnceTheStartTimeIsOver() {
        let after = GridHmmConstants.startSnapTicks + 3
        XCTAssertEqual(
            pickerSwitch(snapAfterStart: false, ticksAtA: after, ticksAtB: 10),
            pickerSwitch(snapAfterStart: true, ticksAtA: after, ticksAtB: 10),
            "바로 붙이는 시간이 지나면 켜든 끄든 같다"
        )
    }

    // MARK: - 네 방향 평균 지도만 쓰기

    func testOmniMapOnly_turnsTheDirectionalShareToZero() {
        let settings = GridHmmSettings()
        XCTAssertEqual(GridHmmConstants.robustDirectionalBlend, settings.robustDirectionalBlend, accuracy: 1e-12, "기본은 예전 비중 그대로")
        settings.omniMapOnly = true
        XCTAssertEqual(0.0, settings.robustDirectionalBlend, accuracy: 1e-12, "켜면 방향별 지도를 섞지 않는다")
    }
}
