//
//  HeadingAligner.swift
//  걸음 방향을 조금씩 바로잡는다 — Android `HeadingAligner.kt` 와 같다.
//
//  곧게 몇 m 걸은 구간에서, 걸음으로 계산한 진행 방향과 좌표가 실제로 움직인 방향을 비교해
//  차이의 일부만큼 보정값을 돌려준다. 방향을 아직 확정하지 못했을 때는 더 짧은 구간 · 더 큰 비율로
//  보정하고, 차이가 작게 나온 횟수(confirmHits)를 센다.
//

import Foundation

final class HeadingAligner {
    static let minPathM = 4.0
    static let minStraightness = 0.85
    static let minEstimateMoveM = 2.0
    static let maxDiffDeg = 75.0
    static let gain = 0.2

    static let bootMinPathM = 3.0
    static let bootGain = 0.5

    static let confirmDiffDeg = 30.0

    private var active = false
    private var startPdrX = 0.0
    private var startPdrY = 0.0
    private var startEstX = 0.0
    private var startEstY = 0.0
    private var pathLen = 0.0

    private(set) var corrections = 0
    private(set) var lastDiffDeg = 0.0

    private(set) var confirmHits = 0

    func reset() {
        active = false
        pathLen = 0.0
        corrections = 0
        lastDiffDeg = 0.0
        confirmHits = 0
    }

    func update(
        pdrX: Double,
        pdrY: Double,
        stepLengthThisTick: Double,
        estX: Double,
        estY: Double,
        isStationary: Bool,
        headingConfirmed: Bool = true
    ) -> Double {
        if isStationary || estX.isNaN || estY.isNaN {
            active = false
            return 0.0
        }
        if !active {
            active = true
            startPdrX = pdrX
            startPdrY = pdrY
            startEstX = estX
            startEstY = estY
            pathLen = 0.0
            return 0.0
        }
        pathLen += stepLengthThisTick
        let minPath = headingConfirmed ? HeadingAligner.minPathM : HeadingAligner.bootMinPathM
        if pathLen < minPath { return 0.0 }

        let px = pdrX - startPdrX
        let py = pdrY - startPdrY
        let ex = estX - startEstX
        let ey = estY - startEstY
        let pNet = hypot(px, py)
        let eNet = hypot(ex, ey)
        var correction = 0.0
        if pNet / pathLen >= HeadingAligner.minStraightness && eNet >= HeadingAligner.minEstimateMoveM {
            let diff = RadioMapIndex.norm180(
                KMath.toDegrees(atan2(ex, ey)) - KMath.toDegrees(atan2(px, py))
            )
            if !headingConfirmed {
                correction = HeadingAligner.bootGain * diff
                corrections += 1
                lastDiffDeg = diff

                if abs(diff) <= HeadingAligner.confirmDiffDeg {
                    confirmHits += 1
                } else {
                    confirmHits = Swift.max(0, confirmHits - 1)
                }
            } else if abs(diff) <= HeadingAligner.maxDiffDeg {
                correction = HeadingAligner.gain * diff
                corrections += 1
                lastDiffDeg = diff
            }
        }
        startPdrX = pdrX
        startPdrY = pdrY
        startEstX = estX
        startEstY = estY
        pathLen = 0.0
        return correction
    }
}
