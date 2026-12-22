//
//  PositionPicker.swift
//  좌표 계산 3단계: 칸별 확률에서 위치 하나를 고르고, 점이 튀지 않게 다듬는다 — Android `PositionPicker.kt` 와 같다.
//
//  - 칸마다 둘레(estimateRadiusM) 확률을 더해 가장 큰 덩어리를 고른다.
//  - 지금 자리에서 멀리 떨어진 덩어리가 이기면 바로 옮기지 않는다. 몇 배 더 강한 상태가 몇 tick
//    이어져야 옮긴다(아주 멀면 더 까다롭게). 지금 자리가 약하면 바로 옮긴다.
//  - 고른 칸 둘레 상위 몇 칸의 가중 평균이 다듬기 전 좌표다. 점은 그쪽으로 한 tick 에 정해진 만큼만
//    다가간다. 서 있을 때는 아주 작은 차이는 무시하고, 멀고 약한 쪽은 헛것으로 보고 안 따라간다.
//  - (iOS 만) `GridHmmSettings.snapAfterStart` 를 켜면, 첫 자리를 잡은 뒤 약 3초 동안은 점을 다듬지 않고
//    고른 자리에 바로 붙인다. 끄면(기본) Android 와 같다.
//

import Foundation

final class PositionPicker {
    private let index: RadioMapIndex
    private let graph: CellGraph
    private let settings: GridHmmSettings
    private let tuning: GridHmmTuning
    private let n: Int
    private let cx: [Double]
    private let cy: [Double]
    private let within: [[Int]]
    private let estimateRadiusM: Double

    private var clusterMass: [Double]
    private var clusterScore: [Double]
    private var topScratch: [Int]

    private var hasSmooth = false
    private var smoothX = 0.0
    private var smoothY = 0.0
    private var lastPeak = -1
    private var challengerPeak = -1
    private var challengerStreak = 0

    init(index: RadioMapIndex, graph: CellGraph, settings: GridHmmSettings, tuning: GridHmmTuning) {
        self.index = index
        self.graph = graph
        self.settings = settings
        self.tuning = tuning
        n = graph.n
        cx = graph.cx
        cy = graph.cy
        within = graph.withinEstimateRadius
        estimateRadiusM = graph.estimateRadiusM
        clusterMass = [Double](repeating: 0, count: graph.n)
        clusterScore = [Double](repeating: 0, count: graph.n)
        topScratch = [Int](repeating: 0, count: GridHmmConstants.estimateTopK)
    }

    /// 첫 자리를 잡은 뒤 지난 tick 수.
    private var ticksSinceFirstFix = 0

    func reset() {
        hasSmooth = false
        ticksSinceFirstFix = 0
        forgetPeak()
    }

    /// 고른 칸만 잊는다. 점 위치는 그대로 둔다.
    func forgetPeak() {
        lastPeak = -1
        challengerPeak = -1
        challengerStreak = 0
    }

    /// [obsUpdates] 는 신호를 반영한 횟수 — 0 이면 아직 위치를 모른다.
    func pick(_ belief: [Double], bleUsed: Int, motion: MotionState, obsUpdates: Int) -> Estimate {
        let isStationary = motion == .stationary

        var candPeak = 0
        var bestScore = -1.0
        for i in 0..<n {
            var m = 0.0
            for j in within[i] { m += belief[j] }
            clusterMass[i] = m
            clusterScore[i] = m
            if m > bestScore + 1e-12 || (abs(m - bestScore) <= 1e-12 && belief[i] > belief[candPeak]) {
                bestScore = m
                candPeak = i
            }
        }
        // (iOS 만) 첫 자리를 잡은 뒤 얼마 동안은 아래에서 점을 바로 붙인다 — GridHmmSettings.snapAfterStart.
        if obsUpdates > 0 { ticksSinceFirstFix += 1 }
        let justStarted = settings.snapAfterStart && ticksSinceFirstFix <= GridHmmConstants.startSnapTicks
        if !settings.tech6AntiJump { return pickRawPeak(belief, bleUsed: bleUsed, obsUpdates: obsUpdates) }

        let peak: Int
        if lastPeak < 0 {
            peak = candPeak
            challengerPeak = -1
            challengerStreak = 0
        } else {
            let dPeak = hypot(cx[candPeak] - cx[lastPeak], cy[candPeak] - cy[lastPeak])
            if dPeak <= estimateRadiusM {
                peak = candPeak
                challengerPeak = -1
                challengerStreak = 0
            } else {
                let curMass = clusterMass[lastPeak]
                let curScore = clusterScore[lastPeak]
                let newScore = clusterScore[candPeak]

                let lowConf = curMass < GridHmmConstants.lowConfThreshold
                let longJump = dPeak > tuning.farJumpLongDistM
                let reqRatio: Double
                if lowConf {
                    reqRatio = 1.15
                } else if longJump {
                    reqRatio = isStationary ? tuning.farJumpLongRatioStill : tuning.farJumpLongRatioMoving
                } else if isStationary {
                    reqRatio = GridHmmConstants.farJumpRatioStill
                } else {
                    reqRatio = GridHmmConstants.farJumpRatioMoving
                }
                let reqStreak: Int
                if lowConf {
                    reqStreak = 1
                } else if longJump {
                    reqStreak = isStationary ? tuning.farJumpLongStreakStill : tuning.farJumpLongStreakMoving
                } else if isStationary {
                    reqStreak = tuning.farJumpStreakStill
                } else {
                    reqStreak = tuning.farJumpStreakMoving
                }
                if newScore >= curScore * reqRatio {
                    if challengerPeak >= 0 &&
                        hypot(cx[candPeak] - cx[challengerPeak], cy[candPeak] - cy[challengerPeak]) <= estimateRadiusM {
                        challengerStreak += 1
                    } else {
                        challengerPeak = candPeak
                        challengerStreak = 1
                    }
                    if challengerStreak >= reqStreak {
                        peak = candPeak
                        challengerPeak = -1
                        challengerStreak = 0
                    } else {
                        peak = lastPeak
                    }
                } else {
                    challengerPeak = -1
                    challengerStreak = 0
                    peak = lastPeak
                }
            }
        }
        lastPeak = peak

        let px = cx[peak]
        let py = cy[peak]
        let conf = clusterMass[peak]

        // 고른 칸 둘레에서 확률 상위 estimateTopK 칸.
        let topK = GridHmmConstants.estimateTopK
        var topN = 0
        for i in within[peak] {
            let p = belief[i]
            if topN < topK {
                topScratch[topN] = i
                topN += 1
            } else if p > belief[topScratch[topN - 1]] {
                topScratch[topN - 1] = i
            } else {
                continue
            }
            var k = topN - 1
            while k > 0 && belief[topScratch[k]] > belief[topScratch[k - 1]] {
                let t = topScratch[k]
                topScratch[k] = topScratch[k - 1]
                topScratch[k - 1] = t
                k -= 1
            }
        }
        var w = 0.0
        var sx = 0.0
        var sy = 0.0
        for k in 0..<topN {
            let i = topScratch[k]
            w += belief[i]
            sx += belief[i] * cx[i]
            sy += belief[i] * cy[i]
        }
        let rawX = w > 0 ? sx / w : px
        let rawY = w > 0 ? sy / w : py
        let initialized = obsUpdates > 0
        if !initialized {
            smoothX = rawX
            smoothY = rawY
            lastPeak = -1
        } else if !hasSmooth || obsUpdates <= tuning.initSnapTicks || justStarted {
            smoothX = rawX
            smoothY = rawY
            hasSmooth = true
        } else if isStationary && settings.tech2MotionState {
            let gap = hypot(rawX - smoothX, rawY - smoothY)
            let ghost = gap > tuning.stillGhostGapM && conf < tuning.stillGhostMaxConf
            if gap >= GridHmmConstants.stillDeadbandM && !ghost {
                var dx = (1.0 - tuning.dotSmoothingStill) * (rawX - smoothX)
                var dy = (1.0 - tuning.dotSmoothingStill) * (rawY - smoothY)
                let step = hypot(dx, dy)
                if step > tuning.maxStepStillM {
                    let s = tuning.maxStepStillM / step
                    dx *= s
                    dy *= s
                }
                smoothX += dx
                smoothY += dy
            }
        } else {
            var dx = (1.0 - tuning.dotSmoothing) * (rawX - smoothX)
            var dy = (1.0 - tuning.dotSmoothing) * (rawY - smoothY)
            let step = hypot(dx, dy)
            let maxStep = motion == .walking ? tuning.maxStepMoveM : tuning.maxStepNoStepM
            if step > maxStep {
                let s = maxStep / step
                dx *= s
                dy *= s
            }
            smoothX += dx
            smoothY += dy
        }
        let cell = index.cells[peak]
        return Estimate(
            x: smoothX,
            y: smoothY,
            rawX: rawX,
            rawY: rawY,
            peakIndex: peak,
            gridNo: cell.gridNo,
            gridX: cell.gridX,
            gridY: cell.gridY,
            confidence: conf,
            bleUsed: bleUsed,
            initialized: initialized
        )
    }

    /// 멀리 튀기 막기를 끈 때: 확률이 가장 큰 칸을 그대로 쓴다.
    private func pickRawPeak(_ belief: [Double], bleUsed: Int, obsUpdates: Int) -> Estimate {
        var rawPeak = 0
        for i in 1..<Swift.max(n, 1) where belief[i] > belief[rawPeak] { rawPeak = i }
        let px = cx[rawPeak]
        let py = cy[rawPeak]
        let initialized = obsUpdates > 0
        lastPeak = initialized ? rawPeak : -1
        challengerPeak = -1
        challengerStreak = 0
        smoothX = px
        smoothY = py
        if initialized { hasSmooth = true }
        let cell = index.cells[rawPeak]
        return Estimate(
            x: px,
            y: py,
            rawX: px,
            rawY: py,
            peakIndex: rawPeak,
            gridNo: cell.gridNo,
            gridX: cell.gridX,
            gridY: cell.gridY,
            confidence: clusterMass[rawPeak],
            bleUsed: bleUsed,
            initialized: initialized
        )
    }
}
