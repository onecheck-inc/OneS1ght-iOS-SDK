//
//  MotionPoses.swift
//  시험용 폰 자세 → iOS `CMAttitude.rotationMatrix` 모양의 행렬.
//
//  · 자세는 세계(동 E, 북 N, 위 U) 좌표로 기기 축 X(오른쪽)·Y(폰 머리)·Z(화면 밖)를 적어 정한다.
//  · iOS M(기준 → 기기)의 j 번째 행 = 기기 축 j 를 기준 좌표(북, 서, 위)로 쓴 것 — `PdrMath` 머리 설명과 같은 규약.
//

import Foundation
@testable import OneS1ght

typealias ENU = (e: Double, n: Double, u: Double)

enum MotionPoses {

    /// 폰 자세의 기기 축(세계 ENU).
    /// - Parameters:
    ///   - headingDeg: 폰 머리(눕혔을 때) 또는 뒷면 카메라(세웠을 때)가 보는 쪽, 북 0° 시계 방향.
    ///   - pitchDeg: 화면 위로 눕힌 상태에서 폰 머리를 든 각. 90 = 세로로 세워 듦.
    ///   - upsideDown: 화면 축으로 180° 돌려(머리가 아래) 든다.
    static func axes(headingDeg h: Double, pitchDeg p: Double, upsideDown: Bool = false) -> (x: ENU, y: ENU, z: ENU) {
        let hr = h * .pi / 180
        let pr = p * .pi / 180
        let y0: ENU = (sin(hr), cos(hr), 0)
        let x0: ENU = (cos(hr), -sin(hr), 0)
        let up: ENU = (0, 0, 1)
        let y: ENU = (cos(pr) * y0.e + sin(pr) * up.e, cos(pr) * y0.n + sin(pr) * up.n, cos(pr) * y0.u + sin(pr) * up.u)
        let z: ENU = (-sin(pr) * y0.e + cos(pr) * up.e, -sin(pr) * y0.n + cos(pr) * up.n, -sin(pr) * y0.u + cos(pr) * up.u)
        if upsideDown {
            return ((-x0.e, -x0.n, -x0.u), (-y.e, -y.n, -y.u), z)
        }
        return (x0, y, z)
    }

    /// 기기 축(세계 ENU) → iOS M(m11 … m33). 기준 좌표 = (북, 서, 위) = (n, −e, u).
    static func iosMatrix(_ a: (x: ENU, y: ENU, z: ENU)) -> [Double] {
        func ref(_ v: ENU) -> [Double] { [v.n, -v.e, v.u] }
        return ref(a.x) + ref(a.y) + ref(a.z)
    }

    /// 자세 → Android 규약 R(Float 9칸) — iOS 행렬을 거쳐 `PdrMath` 로 바꾼다.
    static func androidR(headingDeg: Double, pitchDeg: Double, upsideDown: Bool = false) -> [Float] {
        PdrMath.androidRotationMatrix(referenceToDevice: iosMatrix(axes(headingDeg: headingDeg, pitchDeg: pitchDeg,
                                                                        upsideDown: upsideDown)))
    }

    /// 두 방향(°)의 차이, −180~180.
    static func angleDiff(_ a: Double, _ b: Double) -> Double { PdrMath.norm180(a - b) }
}
