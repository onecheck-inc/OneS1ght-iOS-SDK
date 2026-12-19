//
//  StepDetectorTests.swift
//  걸음 판정의 작은 규칙들 — 정지·회전 각 쌓기·초기화·엔진과 같은 정지 시각.
//  (실제 걸음 수·시각은 `StepDetectorGoldenTests` 가 Kotlin 출력과 비트 단위로 본다.)
//

import XCTest
@testable import OneS1ght

final class StepDetectorTests: XCTestCase {

    func testWalkHold_isSharedEngineTiming() {
        XCTAssertEqual(StepDetector.walkHoldMs, MotionTiming.walkHoldMs)
        XCTAssertEqual(StepDetector.walkHoldMs, 1_900)
    }

    /// 가만히 든 폰(중력 + 작은 흔들림)은 걸음도 움직임도 없다.
    func testStationaryPhone_noStepsNotMoving() {
        let det = StepDetector()
        let r = MotionPoses.androidR(headingDeg: 40, pitchDeg: 30)
        var steps = 0
        for i in 0..<500 {
            let t = Int64(10_000 + i * 20)
            let jitter = Double(i % 7) * 0.004
            // 기기 좌표의 정지 가속도 = 위쪽 행 × g.
            let g = 9.80665 + jitter
            steps += det.onAccel(tMs: t, ax: Double(r[6]) * g, ay: Double(r[7]) * g, az: Double(r[8]) * g, r: r,
                                 mapHeadingDeg: 40, rawGyroDeg: 40).count
        }
        XCTAssertEqual(steps, 0)
        XCTAssertFalse(det.isMoving(nowMs: 20_000))
        XCTAssertEqual(det.lastVertical, 9.80665 + Double(499 % 7) * 0.004, accuracy: 1e-5)
    }

    /// 회전 행렬이 없으면 가속도 크기를 위아래 값으로 쓴다.
    func testNoRotation_usesMagnitude() {
        let det = StepDetector()
        _ = det.onAccel(tMs: 1, ax: 3, ay: 4, az: 12, r: nil, mapHeadingDeg: 0, rawGyroDeg: 0)
        XCTAssertEqual(det.lastMagnitude, 13)
        XCTAssertEqual(det.lastVertical, 13)
    }

    /// 방향 각으로 돈 양 — 0°/360° 를 넘어도 짧은 쪽으로 쌓고, 0.12초 넘게 모이면 각속도를 낸다.
    func testOnYaw_accumulatesShortestTurnAndRate() {
        let det = StepDetector()
        det.onYaw(tMs: 0, yawDeg: 350)
        det.onYaw(tMs: 100, yawDeg: 10)
        XCTAssertEqual(det.turnAngleTotalDeg, 20, accuracy: 1e-9)
        XCTAssertEqual(det.yawRateDps, 0, "0.1초는 너무 짧다")
        det.onYaw(tMs: 200, yawDeg: 30)
        XCTAssertEqual(det.turnAngleTotalDeg, 40, accuracy: 1e-9)
        XCTAssertEqual(det.yawRateDps, 200, accuracy: 1e-9)
        det.onYaw(tMs: 300, yawDeg: .nan)
        XCTAssertEqual(det.turnAngleTotalDeg, 40, accuracy: 1e-9)
    }

    /// 회전 행렬로 돈 양 — 시계 방향으로 90° 돌면 Android 와 같이 −90°(반시계 +)로 쌓인다.
    func testOnRotation_turnAngleFromMatrices() {
        let det = StepDetector()
        for (k, h) in stride(from: 0.0, through: 90.0, by: 10.0).enumerated() {
            det.onRotation(tMs: Int64(k * 20), r: MotionPoses.androidR(headingDeg: h, pitchDeg: 20))
        }
        XCTAssertEqual(det.turnAngleTotalDeg, -90, accuracy: 1e-3)
        XCTAssertEqual(det.yawRateDps, 500, accuracy: 0.1, "10°/20 ms")
        det.onRotation(tMs: 999, r: [1, 2, 3])
        XCTAssertEqual(det.turnAngleTotalDeg, -90, accuracy: 1e-3, "9칸이 아니면 무시")
    }

    func testReset_clearsCountersAndTurn() {
        let det = StepDetector()
        for s in WalkTrace.samples().prefix(700) {
            det.onRotation(tMs: s.tMs, r: s.r)
            _ = det.onAccel(tMs: s.tMs, ax: s.ax, ay: s.ay, az: s.az, r: s.r, mapHeadingDeg: 0, rawGyroDeg: 0)
        }
        XCTAssertGreaterThan(det.stepsAccepted, 0)
        det.reset()
        XCTAssertEqual(det.stepsAccepted, 0)
        XCTAssertEqual(det.lastAcceptedStepMs, 0)
        XCTAssertEqual(det.turnAngleTotalDeg, 0)
        XCTAssertEqual(det.accelStd, 0)
        XCTAssertFalse(det.isMoving(nowMs: WalkTrace.t0 + 700 * 20))
    }
}
