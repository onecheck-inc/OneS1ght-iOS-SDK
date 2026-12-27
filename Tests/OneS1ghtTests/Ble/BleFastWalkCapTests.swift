//
//  BleFastWalkCapTests.swift
//  (iOS 만) 걷는 동안 점의 속도 한도 올리기 — `GridHmmSettings.fastWalkCap`.
//  지어낸 넓은 방(14 × 9 칸)에서 고른 자리를 멀리 옮겨 놓고, 점이 tick 마다 얼마나 가는지만 본다.
//  실제 장소의 정확도를 재는 테스트가 아니다.
//
//  · 켜면 걷는 동안 tick 마다 `PositionStabilizer.maxStepWalkFastM` 까지 간다.
//  · 걸음 없이 흔들릴 때 · 서 있을 때는 켜든 끄든 좌표가 같다.
//  · 끄면(기본) 예전 그대로다 — Android 와 같은 계산.
//

import XCTest
@testable import OneS1ght

final class BleFastWalkCapTests: XCTestCase {

    private static let cols = 14
    private static let rows = 9

    private static let devices = [
        RadioMapFixture.Device(id: 31, mac: "02:00:00:00:00:C1", x: 0.0, y: 0.0),
        RadioMapFixture.Device(id: 32, mac: "02:00:00:00:00:C2", x: Double(cols), y: 0.0),
        RadioMapFixture.Device(id: 33, mac: "02:00:00:00:00:C3", x: 0.0, y: Double(rows)),
        RadioMapFixture.Device(id: 34, mac: "02:00:00:00:00:C4", x: Double(cols), y: Double(rows)),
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

    private let index = BleFastWalkCapTests.wideMap().index

    /// 칸 (열, 행) 의 순번.
    private func cell(_ gx: Int, _ gy: Int) -> Int {
        index.cells.firstIndex { $0.gridX == gx && $0.gridY == gy }!
    }

    private var a: Int { cell(2, 2) }
    private var b: Int { cell(11, 6) }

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

    /// [a] 에 자리를 잡은 뒤 고른 칸이 멀리 [b] 로 바뀐다. 바뀐 뒤 tick 마다의 좌표를 돌려준다(맨 앞은 바뀌기 직전 좌표).
    private func moveAway(_ s: PositionStabilizer, ticks: Int, motion: MotionState) -> [Estimate] {
        var out: [Estimate] = []
        for _ in 0..<(GridHmmConstants.initSnapTicks + 2) {
            out = [s.apply(estimate(a), belief: belief(at: a), motion: .walking)]
        }
        for _ in 0..<ticks { out.append(s.apply(estimate(b), belief: belief(at: b), motion: motion)) }
        return out
    }

    /// tick 사이에 점이 간 거리.
    private func steps(_ out: [Estimate]) -> [Double] {
        zip(out, out.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
    }

    func testOff_walkingMovesAtMostTheUsualStep() {
        let moved = steps(moveAway(PositionStabilizer(index: index), ticks: 12, motion: .walking))
        XCTAssertEqual(PositionStabilizer.maxStepWalkM, moved.max()!, accuracy: 1e-9, "끄면 걷는 동안 한 tick 에 0.12 m 까지만 간다")
    }

    func testOn_walkingMovesUpToTheRaisedStep() {
        let moved = steps(moveAway(PositionStabilizer(index: index, fastWalkCap: true), ticks: 12, motion: .walking))
        XCTAssertEqual(PositionStabilizer.maxStepWalkFastM, moved.max()!, accuracy: 1e-9, "켜면 걷는 동안 한 tick 에 올린 한도까지 간다")
        XCTAssertTrue(PositionStabilizer.maxStepWalkFastM > PositionStabilizer.maxStepWalkM)
    }

    func testOn_isTheSameAsOffWhenMovingWithoutSteps() {
        let off = moveAway(PositionStabilizer(index: index), ticks: 12, motion: .moving)
        let on = moveAway(PositionStabilizer(index: index, fastWalkCap: true), ticks: 12, motion: .moving)
        XCTAssertEqual(off, on, "걸음 없이 흔들릴 때의 한도는 그대로다")
        XCTAssertEqual(PositionStabilizer.maxStepMoveM, steps(on).max()!, accuracy: 1e-9)
    }

    func testOn_isTheSameAsOffWhenStandingStill() {
        let off = moveAway(PositionStabilizer(index: index), ticks: 12, motion: .stationary)
        let on = moveAway(PositionStabilizer(index: index, fastWalkCap: true), ticks: 12, motion: .stationary)
        XCTAssertEqual(off, on, "서 있을 때의 한도는 그대로다")
    }

    func testSwitch_isOffByDefault() {
        let settings = GridHmmSettings()
        XCTAssertFalse(settings.fastWalkCap, "기본은 끈다")
    }
}
