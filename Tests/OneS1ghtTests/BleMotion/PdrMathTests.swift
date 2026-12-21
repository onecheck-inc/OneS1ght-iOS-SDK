//
//  PdrMathTests.swift
//  iOS 회전 행렬·가속도를 Android 규약으로 바꾸는 계산과, 눕혀 든 폰·세워 든 폰의 방향 계산.
//

import XCTest
@testable import OneS1ght

final class PdrMathTests: XCTestCase {

    // MARK: - 각도 정리

    func testNorm360AndNorm180_matchKotlinRemainderSemantics() {
        XCTAssertEqual(PdrMath.norm360(-30), 330)
        XCTAssertEqual(PdrMath.norm360(720), 0)
        XCTAssertEqual(PdrMath.norm360(359.5), 359.5)
        XCTAssertEqual(PdrMath.norm180(190), -170)
        XCTAssertEqual(PdrMath.norm180(180), 180)
        XCTAssertEqual(PdrMath.norm180(-180), 180)
        XCTAssertEqual(PdrMath.norm180(-190), 170)
    }

    func testDegreeConversion_usesJvmConstants() {
        XCTAssertEqual(PdrMath.toDegrees(.pi), 180.0)
        XCTAssertEqual(PdrMath.toRadians(180.0), .pi)
    }

    // MARK: - iOS → Android 회전 행렬

    /// 기기 축이 기준 축과 같은 자세(M = 단위 행렬): 기기 X = 북, Y = 서. 폰 머리는 서쪽 → 270°.
    func testIdentityAttitude_pointsTopWest() {
        let r = PdrMath.androidRotationMatrix(referenceToDevice: [1, 0, 0, 0, 1, 0, 0, 0, 1])
        XCTAssertEqual(r, [0, -1, 0,
                           1, 0, 0,
                           0, 0, 1])
        XCTAssertEqual(PdrMath.headingFromRotationMatrix(r), 270)
    }

    /// 화면 위로 눕혀 폰 머리를 북쪽으로 → Android R = 단위 행렬(기기 축 = 동·북·위).
    func testFlatTopNorth_isAndroidIdentity() {
        let m: [Double] = [0, -1, 0,    // 기기 X = 동 = 기준 (북 0, 서 −1, 위 0)
                           1, 0, 0,     // 기기 Y = 북
                           0, 0, 1]     // 기기 Z = 위
        XCTAssertEqual(PdrMath.androidRotationMatrix(referenceToDevice: m), [1, 0, 0, 0, 1, 0, 0, 0, 1])
        XCTAssertEqual(MotionPoses.iosMatrix(MotionPoses.axes(headingDeg: 0, pitchDeg: 0)).map { $0 + 0.0 },
                       m, "시험 자세 만들기도 같은 규약")
        // M 을 거꾸로(전치, 기기 → 기준) 읽으면 북을 보는 폰이 남(180°)으로 나온다 — 규약을 지키는지 보는 시험.
        let transposed: [Double] = [m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]]
        XCTAssertEqual(PdrMath.headingFromRotationMatrix(PdrMath.androidRotationMatrix(referenceToDevice: transposed)), 180)
    }

    /// 화면 위로 눕혀 폰 머리를 동쪽으로: 기기 X = 남, Y = 동, Z = 위 → 90°.
    func testFlatTopEast_is90() {
        let m: [Double] = [-1, 0, 0,    // 기기 X = 남 = 기준 (북 −1, 서 0, 위 0)
                           0, -1, 0,    // 기기 Y = 동 = 기준 (북 0, 서 −1)
                           0, 0, 1]
        XCTAssertEqual(PdrMath.headingFromRotationMatrix(PdrMath.androidRotationMatrix(referenceToDevice: m)), 90)
    }

    /// 세로로 세워 들고 뒷면 카메라가 북쪽: 기기 X = 동, Y = 위, Z = 남 → 0°(세운 폰은 −Z 를 쓴다).
    func testUprightCameraNorth_is0() {
        let m: [Double] = [0, -1, 0,    // X = 동
                           0, 0, 1,     // Y = 위
                           -1, 0, 0]    // Z = 남
        let r = PdrMath.androidRotationMatrix(referenceToDevice: m)
        XCTAssertEqual(r[7], 1, "폰 머리가 위")
        XCTAssertEqual(PdrMath.headingFromRotationMatrix(r), 0)
    }

    /// 세로로 세워 들고 뒷면 카메라가 동쪽: X = 남, Y = 위, Z = 서 → 90°.
    func testUprightCameraEast_is90() {
        let m: [Double] = [-1, 0, 0,    // X = 남
                           0, 0, 1,     // Y = 위
                           0, 1, 0]     // Z = 서
        XCTAssertEqual(PdrMath.headingFromRotationMatrix(PdrMath.androidRotationMatrix(referenceToDevice: m)), 90)
    }

    /// 방향 × 기울기 전부: 눕혀 든 폰(머리 방향)·세워 든 폰(카메라 방향)·거꾸로 세운 폰 모두 같은 방향이 나온다.
    func testHeadingSweep_flatTiltedUprightUpsideDown() {
        for h in stride(from: 0.0, to: 360.0, by: 15.0) {
            for p in [0.0, 20.0, 40.0, 50.0, 70.0, 90.0] {
                let got = Double(PdrMath.headingFromRotationMatrix(MotionPoses.androidR(headingDeg: h, pitchDeg: p)))
                XCTAssertEqual(MotionPoses.angleDiff(got, h), 0, accuracy: 1e-3, "h=\(h) p=\(p)")
            }
            let upside = Double(PdrMath.headingFromRotationMatrix(MotionPoses.androidR(headingDeg: h, pitchDeg: 90,
                                                                                         upsideDown: true)))
            XCTAssertEqual(MotionPoses.angleDiff(upside, h), 0, accuracy: 1e-3, "거꾸로 h=\(h)")
        }
    }

    /// 머리를 45° 넘게 들면 세운 폰 계산(−Z)으로 바뀐다.
    func testTopUpBranchSwitchesAt45Degrees() {
        XCTAssertLessThan(MotionPoses.androidR(headingDeg: 0, pitchDeg: 44)[7], Float(0.7071))
        XCTAssertGreaterThan(MotionPoses.androidR(headingDeg: 0, pitchDeg: 46)[7], Float(0.7071))
    }

    /// 바꾼 R 은 회전 행렬이다(직교·행렬식 +1).
    func testConvertedMatrixIsProperRotation() {
        let r = MotionPoses.androidR(headingDeg: 33, pitchDeg: 61).map(Double.init)
        func row(_ i: Int) -> [Double] { Array(r[(i * 3)..<(i * 3 + 3)]) }
        func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map(*).reduce(0, +) }
        for i in 0..<3 {
            for j in 0..<3 { XCTAssertEqual(dot(row(i), row(j)), i == j ? 1 : 0, accuracy: 1e-6) }
        }
        let det = r[0] * (r[4] * r[8] - r[5] * r[7]) - r[1] * (r[3] * r[8] - r[5] * r[6]) + r[2] * (r[3] * r[7] - r[4] * r[6])
        XCTAssertEqual(det, 1, accuracy: 1e-6)
    }

    // MARK: - 가속도

    /// 화면 위로 눕힌 폰: iOS 중력 (0, 0, −1) g → Android (0, 0, +9.80665) m/s².
    func testAcceleration_flipsSignAndScales() {
        let a = PdrMath.androidAcceleration(gravity: (0, 0, -1), user: (0, 0, 0))
        XCTAssertEqual(a.x, 0)
        XCTAssertEqual(a.y, 0)
        XCTAssertEqual(a.z, Double(Float(9.80665)))
        let b = PdrMath.androidAcceleration(gravity: (0, -1, 0), user: (0, -0.5, 0))
        XCTAssertEqual(b.y, Double(Float(1.5 * 9.80665)))
    }

    /// 어떤 자세든 가만히 있으면 R 의 위쪽 행으로 투영한 가속도가 +g — `StepDetector` 의 중력 기준선과 맞는다.
    /// iOS 중력(기기 좌표) = −(m13, m23, m33) 관계를 그대로 쓴다.
    func testRestingPhone_verticalIsPlusG_inEveryPose() {
        for (h, p, flip) in [(0.0, 0.0, false), (120.0, 30.0, false), (250.0, 90.0, false), (75.0, 90.0, true), (10.0, 55.0, false)] {
            let m = MotionPoses.iosMatrix(MotionPoses.axes(headingDeg: h, pitchDeg: p, upsideDown: flip))
            let gravity = (x: -m[2], y: -m[5], z: -m[8])
            let a = PdrMath.androidAcceleration(gravity: gravity, user: (0, 0, 0))
            let r = PdrMath.androidRotationMatrix(referenceToDevice: m)
            let vertical = Double(r[6]) * a.x + Double(r[7]) * a.y + Double(r[8]) * a.z
            XCTAssertEqual(vertical, 9.80665, accuracy: 1e-4, "h=\(h) p=\(p)")
        }
    }
}
