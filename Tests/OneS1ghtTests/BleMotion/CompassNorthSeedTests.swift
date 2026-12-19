//
//  CompassNorthSeedTests.swift
//  나침반으로 도면 기준 각을 맞추는 계산 — Kotlin 출력과 비교 + 두 좌표계 차이(frameYaw) 검산.
//

import XCTest
@testable import OneS1ght

final class CompassNorthSeedTests: XCTestCase {

    /// Kotlin `CompassNorthSeed(25.0)` 에 같은 샘플을 넣은 출력(SEED 줄) 그대로.
    /// 빨리 도는 샘플(40°/s)은 버리고, 3초가 지나면 끝난다. 0°/360° 를 넘나드는 값도 원형 평균으로 묶는다.
    func testSampleSequence_matchesKotlin() {
        let seed = CompassNorthSeed(compassOffsetDeg: 25.0)
        seed.start(nowMs: 1_000)
        // (시각, frameYaw, 정확도, 회전 속도) → (기대 off, samples, done, spread, acc)
        let rows: [(Int64, Double, Double, Double, Double, Int, Bool, Double, Double)] = [
            (1_000, 10.0, .nan, 0.0, -15.0, 1, false, 8.537736462515939E-7, .nan),
            (1_066, 14.0, 12.0, 5.0, -13.0, 2, false, 2.00020313397363, 12.0),
            (1_133, 8.0, .nan, 40.0, .nan, 2, false, 2.00020313397363, 12.0),
            (1_200, 359.0, .nan, 3.0, -17.326801063424796, 3, false, 6.346963851951426, 12.0),
            (1_266, 12.0, .nan, 1.0, -16.240500591967987, 4, false, 5.806114761393263, 12.0),
            (4_001, 11.0, .nan, 0.0, .nan, 4, true, 5.806114761393263, 12.0),
            (4_100, 11.0, .nan, 0.0, .nan, 4, true, 5.806114761393263, 12.0),
        ]
        for (t, yaw, acc, rate, off, n, done, spread, accAvg) in rows {
            let got = seed.onSample(nowMs: t, frameYawDeg: yaw, accuracyDeg: acc, turnRateDps: rate)
            if off.isNaN { XCTAssertTrue(got.isNaN, "t=\(t)") } else { XCTAssertEqual(got, off, accuracy: 1e-9, "t=\(t)") }
            XCTAssertEqual(seed.samples, n, "t=\(t)")
            XCTAssertEqual(seed.done, done, "t=\(t)")
            XCTAssertEqual(seed.spreadDeg, spread, accuracy: 1e-6, "t=\(t)")
            if accAvg.isNaN { XCTAssertTrue(seed.accuracyDeg.isNaN) } else { XCTAssertEqual(seed.accuracyDeg, accAvg) }
        }
    }

    func testNotStarted_orNaNYaw_returnsNaN() {
        let seed = CompassNorthSeed(compassOffsetDeg: 0)
        XCTAssertTrue(seed.onSample(nowMs: 0, frameYawDeg: 10, accuracyDeg: .nan, turnRateDps: 0).isNaN)
        seed.start(nowMs: 0)
        XCTAssertTrue(seed.onSample(nowMs: 0, frameYawDeg: .nan, accuracyDeg: .nan, turnRateDps: 0).isNaN)
        XCTAssertTrue(seed.spreadDeg.isNaN)
        XCTAssertEqual(seed.onSample(nowMs: 10, frameYawDeg: 350, accuracyDeg: .nan, turnRateDps: 0), -10, accuracy: 1e-9)
        XCTAssertEqual(seed.onSample(nowMs: 20, frameYawDeg: 10, accuracyDeg: .nan, turnRateDps: 0), 0, accuracy: 1e-9,
                       "350° 와 10° 의 평균은 0°(180° 아님)")
    }

    /// 자이로 좌표계의 북이 자북 기준 δ 에 있을 때 frameYawDeg = δ, 그리고 자북 방향 = 자이로 방향 + δ.
    /// 두 행렬 모두 iOS 행렬에서 `PdrMath` 로 바꾼 것 — 실기기 경로와 같다.
    func testFrameYaw_isMagneticAzimuthOfGameNorth() {
        for delta in [-150.0, -37.0, 0.0, 12.5, 90.0, 171.0] {
            for (magHeading, pitch, flip) in [(0.0, 0.0, false), (64.0, 25.0, false), (200.0, 90.0, false), (311.0, 80.0, true)] {
                let rMag = MotionPoses.androidR(headingDeg: magHeading, pitchDeg: pitch, upsideDown: flip)
                // 자이로 좌표계에서 본 같은 자세: 방향만 δ 만큼 작다.
                let rGame = MotionPoses.androidR(headingDeg: magHeading - delta, pitchDeg: pitch, upsideDown: flip)
                let yaw = CompassNorthSeed.frameYawDeg(rMag: rMag, rGame: rGame)
                XCTAssertEqual(MotionPoses.angleDiff(yaw, delta), 0, accuracy: 1e-3, "δ=\(delta) h=\(magHeading) p=\(pitch)")
                let hMag = Double(PdrMath.headingFromRotationMatrix(rMag))
                let hGame = Double(PdrMath.headingFromRotationMatrix(rGame))
                XCTAssertEqual(MotionPoses.angleDiff(hMag, hGame + yaw), 0, accuracy: 1e-3)
            }
        }
    }
}
