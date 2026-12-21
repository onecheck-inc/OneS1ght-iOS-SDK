//
//  PdrMath.swift
//  걸음 추적(PDR)이 쓰는 각도·좌표계 계산 — 센서를 모르는 순수 함수라 맥 테스트로 그대로 돈다.
//
//  · Android `GyroPdrTracker` 의 계산(`headingFromRotationMatrix`)을 숫자까지 그대로 옮겼다.
//  · iOS CoreMotion 값을 Android 센서 값과 **같은 모양**으로 바꾸는 곳도 여기다. 그래야 `StepDetector`·
//    `CompassNorthSeed` 가 Android 와 같은 입력을 받아 같은 답을 낸다.
//
//  ── 회전 행렬 규약(가장 헷갈리는 곳) ──────────────────────────────────────────
//  · Android `SensorManager.getRotationMatrixFromVector` 의 R(행 우선 9칸)은 **기기 → 세계**다:
//      세계 = R · 기기,  세계 축 = (동 E, 북 N, 위 U).
//    그래서 R 의 i 번째 행 = 세계 축 i 를 기기 좌표로 쓴 것, j 번째 열 = 기기 축 j 를 세계 좌표로 쓴 것.
//  · iOS `CMAttitude.rotationMatrix`(M)는 **기준 좌표계 → 기기**다:
//      기기 = M · 기준.
//    그래서 M 의 j 번째 행 = 기기 축 j 를 기준 좌표로 쓴 것. (같은 뜻: 기기 좌표의 중력 = −(m13, m23, m33).)
//    헤더에는 방향이 안 적혀 있다 — Apple 예제 pARk 가 M 을 「기준 → 카메라」 변환으로 그대로 쓰는 것과
//    `gravity == −(m13, m23, m33)` 관계가 근거다.
//  · iOS 기준 좌표계는 `.xMagneticNorthZVertical`·`.xArbitraryZVertical` 모두 X = 북(또는 임의의 수평 방향),
//    Z = 위, 오른손 좌표계라 Y = Z × X = 서쪽이다. 즉 기준 좌표 (x, y, z) = (북, 서, 위).
//  · 둘을 이으면 R = P · Mᵀ (P: (북, 서, 위) → (동, 북, 위), 동 = −서):
//      R 행 E = (−m12, −m22, −m32)
//      R 행 N = ( m11,  m21,  m31)
//      R 행 U = ( m13,  m23,  m33)
//    `.xArbitraryZVertical` 은 X 가 임의의 수평 방향이다 — Android 게임 회전 벡터의 「임의의 북(Y)」과 같은 역할이고,
//    그 어긋남은 도면 기준 각(`offsetDeg`)·나침반 맞춤(`CompassNorthSeed.frameYawDeg`)이 흡수한다.
//  · 기기 축은 두 OS 가 같다: X = 오른쪽, Y = 화면 위쪽(폰 머리), Z = 화면 밖.
//

import Foundation

enum PdrMath {

    /// 표준 중력(m/s²). iOS 가속도(g 단위)를 Android 단위(m/s²)로 바꿀 때 곱한다.
    static let standardGravity = 9.80665

    /// JVM(Java 9+) `Math.toDegrees` 와 같은 상수 곱 — Kotlin 과 같은 비트를 낸다.
    static func toDegrees(_ rad: Double) -> Double { rad * 57.29577951308232 }

    /// JVM(Java 9+) `Math.toRadians` 와 같은 상수 곱.
    static func toRadians(_ deg: Double) -> Double { deg * 0.017453292519943295 }

    /// 0 ≤ 값 < 360 — Android `RadioMapIndex.norm360`(Kotlin `%` = 나머지 부호가 피제수를 따름).
    static func norm360(_ deg: Double) -> Double {
        (deg.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    /// −180 < 값 ≤ 180 — Android `RadioMapIndex.norm180`.
    static func norm180(_ deg: Double) -> Double {
        var d = norm360(deg)
        if d > 180.0 { d -= 360.0 }
        return d
    }

    /// 폰이 가리키는 방향(°, 0 = 기준 북, 시계 방향) — Android `GyroPdrTracker.headingFromRotationMatrix` 그대로.
    ///
    /// · 폰 머리가 45° 넘게 서 있으면(세워 든 폰) 뒷면 카메라가 보는 쪽(−Z)을 쓴다.
    /// · 그보다 눕혀 들면 폰 머리 쪽(+Y)을 쓴다.
    /// - Parameter r: Android 규약 회전 행렬(기기 → 세계 ENU, 행 우선 9칸).
    static func headingFromRotationMatrix(_ r: [Float]) -> Float {
        let topUp = r[7]
        let east: Float
        let north: Float
        if abs(topUp) > Float(0.7071) {
            east = -r[2]
            north = -r[5]
        } else {
            east = r[1]
            north = r[4]
        }
        let deg = toDegrees(atan2(Double(east), Double(north)))
        return Float(((deg.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0))
    }

    /// iOS `CMAttitude.rotationMatrix`(기준 → 기기) 를 Android 규약 R(기기 → 세계 ENU, 행 우선 Float 9칸)로 바꾼다.
    ///
    /// Android 센서가 Float 를 주므로 같은 정밀도(Float)로 낸다. 규약 설명은 파일 머리 참고.
    /// - Parameter m: m11, m12, m13, m21, m22, m23, m31, m32, m33 순서의 9칸.
    static func androidRotationMatrix(referenceToDevice m: [Double]) -> [Float] {
        [
            Float(-m[1]), Float(-m[4]), Float(-m[7]),   // 행 E: 각 기기 축의 동쪽 성분(= −서쪽 성분)
            Float(m[0]), Float(m[3]), Float(m[6]),      // 행 N: 각 기기 축의 북쪽 성분
            Float(m[2]), Float(m[5]), Float(m[8]),      // 행 U: 각 기기 축의 위쪽 성분
        ]
    }

    /// iOS 가속도(g, `gravity + userAcceleration`) 를 Android `TYPE_ACCELEROMETER` 값(m/s², 중력 포함)으로 바꾼다.
    ///
    /// · 부호가 반대다: 화면을 위로 눕혀 두면 Android 는 z = +9.8, iOS 는 z = −1 g 를 낸다.
    ///   (같은 가속도계를 Android 는 「중력을 버티는 힘」, iOS 는 「중력 방향」으로 보고한다.) 그래서 −1 을 곱한다.
    /// · Android 센서 값은 Float 라 같은 정밀도로 자른다.
    static func androidAcceleration(
        gravity g: (x: Double, y: Double, z: Double),
        user u: (x: Double, y: Double, z: Double)
    ) -> (x: Double, y: Double, z: Double) {
        (Double(Float(-(g.x + u.x) * standardGravity)),
         Double(Float(-(g.y + u.y) * standardGravity)),
         Double(Float(-(g.z + u.z) * standardGravity)))
    }
}
