//
//  CompassNorthSeed.swift
//  측위를 막 시작했을 때 나침반으로 도면 기준 방향을 한 번 맞춘다 — Android `CompassNorthSeed.kt` 그대로.
//
//  · 자이로 방향(게임 회전, 자력계 없음)은 기준 북이 임의라 도면과 얼마나 어긋났는지 모른다.
//    처음 3초 동안 자력계 기준 회전과 자이로 기준 회전의 차이(`frameYawDeg`)를 평균 내면,
//    도면 위쪽을 볼 때의 나침반 값(`compassOffsetDeg`, 스튜디오가 잰 값)으로 도면 기준 각을 바로 정할 수 있다.
//  · 빨리 도는 동안의 값은 버린다(자력계와 자이로의 시차가 커진다). 3초가 지나면 끝(`done`).
//  · 시각은 부르는 쪽이 준다(단조 시계 ms, `BleClock`). 한 스레드에서만 부른다.
//

import Foundation

final class CompassNorthSeed {

    /// 이 시간 동안만 모은다.
    static let refineWindowMs: Int64 = 3_000

    /// 이보다 빨리 돌면(°/s) 그 샘플은 버린다(첫 샘플은 받는다).
    static let maxTurnDps = 30.0

    /// 자이로 기준 북이 자력계 기준으로 몇 도인가(°, 시계 방향).
    ///
    /// 두 행렬 모두 Android 규약(기기 → 세계 ENU, 행 우선)이다. 행 0 = 동, 행 1 = 북을 기기 좌표로 쓴 것이라
    /// 자이로 북 축의 자력계 동·북 성분이 각각 `m01`·`m11` 이 된다.
    /// 그래서 자력계 방향 = 자이로 방향 + 이 값.
    static func frameYawDeg(rMag: [Float], rGame: [Float]) -> Double {
        var m01 = 0.0
        var m11 = 0.0
        for k in 0..<3 {
            m01 += Double(rMag[k] * rGame[3 + k])
            m11 += Double(rMag[3 + k] * rGame[3 + k])
        }
        return PdrMath.toDegrees(atan2(m01, m11))
    }

    /// 도면 위쪽을 볼 때의 나침반 값(°).
    let compassOffsetDeg: Double

    private var startMs: Int64 = -1
    private var sumSin = 0.0
    private var sumCos = 0.0
    private var accSum = 0.0
    private var accN = 0

    /// 받은 샘플 수.
    private(set) var samples = 0

    /// 모으기가 끝났는가(시간이 다 됐다).
    private(set) var done = false

    init(compassOffsetDeg: Double) {
        self.compassOffsetDeg = compassOffsetDeg
    }

    func start(nowMs: Int64) {
        startMs = nowMs
        sumSin = 0.0
        sumCos = 0.0
        accSum = 0.0
        accN = 0
        samples = 0
        done = false
    }

    /// 샘플 하나를 넣는다.
    /// - Returns: 지금까지의 평균으로 정한 도면 기준 각(°, −180~180). 이번 샘플을 안 받았으면 NaN.
    func onSample(nowMs: Int64, frameYawDeg: Double, accuracyDeg: Double, turnRateDps: Double) -> Double {
        if done || startMs < 0 || frameYawDeg.isNaN { return Double.nan }
        if samples > 0 && nowMs - startMs > Self.refineWindowMs {
            done = true
            return Double.nan
        }
        if samples > 0 && turnRateDps > Self.maxTurnDps { return Double.nan }
        let r = PdrMath.toRadians(frameYawDeg)
        sumSin += sin(r)
        sumCos += cos(r)
        samples += 1
        if !accuracyDeg.isNaN {
            accSum += accuracyDeg
            accN += 1
        }
        return PdrMath.norm180(PdrMath.toDegrees(atan2(sumSin, sumCos)) - compassOffsetDeg)
    }

    /// 모은 값이 흩어진 정도(°, 원형 표준편차). 샘플이 없으면 NaN.
    var spreadDeg: Double {
        if samples == 0 { return Double.nan }
        let resultant = min(max(hypot(sumSin, sumCos) / Double(samples), 1e-9), 1.0)
        return PdrMath.toDegrees((-2.0 * log(resultant)).squareRoot())
    }

    /// 나침반이 알려 준 정확도(°)의 평균. 모르면 NaN.
    var accuracyDeg: Double { accN == 0 ? Double.nan : accSum / Double(accN) }
}
