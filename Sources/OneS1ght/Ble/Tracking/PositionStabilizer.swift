//
//  PositionStabilizer.swift
//  엔진이 고른 좌표를 한 번 더 다듬는다(멈춤 고정 · 흔들림 줄이기 · 방 밖으로 안 나가게) — Android `PositionStabilizer.kt` 와 같다.
//
//  ⚠️ 칸 쌍을 층 전체(칸 수의 제곱)로 훑는 표 두 개(losWithin18 · within18)를 만들 때 짓는다 — Android 도 같다.
//     큰 층에서는 오래 걸리므로 메인 스레드 밖에서 만든다.
//

import Foundation

final class PositionStabilizer {
    static let defaultUseWallLogic = false

    static let losClusterRadiusM = 1.8

    static let losTopK = 5

    static let zuptConfirmStillTicks = 10

    static let zuptWarmupObsUpdates = 15

    static let spreadNormM = 3.2

    static let lpfWalkBaseAlpha = 0.22
    static let lpfWalkGainAlpha = 0.34

    static let stillDeadbandM = 0.12
    static let lpfStillBaseAlpha = 0.10
    static let lpfStillGainAlpha = 0.20

    static let maxStepWalkM = 0.12
    static let maxStepMoveM = 0.09
    static let maxStepStillM = 0.05

    /// (iOS 만) 걷는 동안의 한도를 올린 값 — `GridHmmSettings.fastWalkCap` 을 켰을 때 [maxStepWalkM] 대신 쓴다.
    /// 초속 1.4 m 쯤(보통 걸음)까지 점이 따라간다.
    static let maxStepWalkFastM = 0.157

    static let sparseLpfWalkBaseAlpha = 0.42
    static let sparseLpfWalkGainAlpha = 0.36
    static let sparseLpfMoveBaseAlpha = 0.32
    static let sparseLpfMoveGainAlpha = 0.30
    static let sparseMaxStepWalkM = 0.28
    static let sparseMaxStepMoveM = 0.18
    static let sparseMaxStepZuptUnlockM = 0.18
    static let sparseZuptUnlockGapM = 4.0
    static let sparseZuptUnlockMinConf = 0.12
    static let sparseZuptUnlockStreak = 15

    static let roomMarginM = 0.15
    static let blockedMarginM = 0.04

    let index: RadioMapIndex

    let useWallLogic: Bool

    private let losClusterRadiusM: Double

    private var losWithin18: [[Int]] = []

    private var within18: [[Int]] = []

    // 방의 범위 — 칸과 막힌 칸 전체를 감싸는 네모. 지도에서 읽는다(칸 좌표가 0,0 에서 시작한다고 가정하지 않는다).
    private let roomMinX: Double
    private let roomMaxX: Double
    private let roomMinY: Double
    private let roomMaxY: Double

    private let spreadNormM: Double

    private var hasSmooth = false
    private var filterX = 0.0
    private var filterY = 0.0
    private var obsUpdates = 0
    private var stillStreakTicks = 0

    private var sparseUnlockStreak = 0

    private(set) var lastZuptFrozen = false
    private(set) var lastCorridorClamped = false
    private(set) var lastAlpha = 0.0
    private(set) var lastSpatialSpreadM = 0.0

    private(set) var lastEstimate: Estimate?

    /// (iOS 만) 첫 자리를 잡은 뒤 얼마 동안은 다듬지 않고 바로 붙인다 — `GridHmmSettings.snapAfterStart`. 끄면(기본) Android 와 같다.
    private let snapAfterStart: Bool
    /// (iOS 만) 걷는 동안의 한도를 올린다 — `GridHmmSettings.fastWalkCap`. 끄면(기본) Android 와 같다.
    private let fastWalkCap: Bool
    /// 첫 자리를 잡은 뒤 지난 tick 수.
    private var ticksSinceFirstFix = 0

    init(
        index: RadioMapIndex,
        useWallLogic: Bool = PositionStabilizer.defaultUseWallLogic,
        snapAfterStart: Bool = false,
        fastWalkCap: Bool = false
    ) {
        self.index = index
        self.useWallLogic = useWallLogic
        self.snapAfterStart = snapAfterStart
        self.fastWalkCap = fastWalkCap
        losClusterRadiusM = PositionStabilizer.losClusterRadiusM
            * KMath.max(1.0, index.gridSizeM / GridHmmConstants.baseGridSizeM)

        // Kotlin `minOfOrNull` / `maxOfOrNull` — Math.min/max 로 접는다(NaN 을 퍼뜨린다).
        let roomCells = index.cells + index.blockedCells
        func fold(_ pick: (MapCell) -> Double, _ op: (Double, Double) -> Double) -> Double {
            guard let first = roomCells.first else { return 0.0 }
            var v = pick(first)
            for c in roomCells.dropFirst() { v = op(v, pick(c)) }
            return v
        }
        roomMinX = fold({ $0.x0 }, KMath.min)
        roomMaxX = fold({ $0.x1 }, KMath.max)
        roomMinY = fold({ $0.y0 }, KMath.min)
        roomMaxY = fold({ $0.y1 }, KMath.max)

        spreadNormM = index.isSparseMap
            ? KMath.max(PositionStabilizer.spreadNormM, (roomMaxX - roomMinX) * 0.25)
            : PositionStabilizer.spreadNormM

        let cells = index.cells
        let r = losClusterRadiusM
        losWithin18 = (0..<index.cellCount).map { i in
            let ci = cells[i]
            return (0..<index.cellCount).filter { j in
                let cj = cells[j]
                return hypot(cj.cx - ci.cx, cj.cy - ci.cy) <= r && segmentClear(ci.cx, ci.cy, cj.cx, cj.cy)
            }
        }
        within18 = (0..<index.cellCount).map { i in
            let ci = cells[i]
            return (0..<index.cellCount).filter { j in
                let cj = cells[j]
                return hypot(cj.cx - ci.cx, cj.cy - ci.cy) <= r
            }
        }
    }

    private func corridorIfEnabled(_ xM: Double, _ yM: Double) -> (Double, Double, Bool) {
        if useWallLogic { return projectToCorridor(xM, yM) }
        return (
            xM.kCoerceIn(roomMinX + PositionStabilizer.roomMarginM, roomMaxX - PositionStabilizer.roomMarginM),
            yM.kCoerceIn(roomMinY + PositionStabilizer.roomMarginM, roomMaxY - PositionStabilizer.roomMarginM),
            false
        )
    }

    func reset() {
        hasSmooth = false
        ticksSinceFirstFix = 0
        filterX = 0.0
        filterY = 0.0
        obsUpdates = 0
        stillStreakTicks = 0
        sparseUnlockStreak = 0
        lastZuptFrozen = false
        lastCorridorClamped = false
        lastAlpha = 0.0
        lastSpatialSpreadM = 0.0
        lastEstimate = nil
    }

    func setStartPosition(cellIndex: Int, xM: Double, yM: Double) -> Estimate {
        let (px, py, clamped) = corridorIfEnabled(xM, yM)
        hasSmooth = true
        filterX = px
        filterY = py
        obsUpdates = PositionStabilizer.zuptWarmupObsUpdates + 1
        stillStreakTicks = 0
        sparseUnlockStreak = 0
        lastZuptFrozen = false
        lastCorridorClamped = clamped
        lastAlpha = 1.0
        lastSpatialSpreadM = 0.0
        let cell = index.cells[cellIndex]
        let out = Estimate(
            x: px, y: py, rawX: px, rawY: py,
            peakIndex: cellIndex, gridNo: cell.gridNo, gridX: cell.gridX, gridY: cell.gridY,
            confidence: 1.0, bleUsed: 0, initialized: true
        )
        lastEstimate = out
        return out
    }

    func apply(_ engineEst: Estimate, belief: [Double], motion: MotionState) -> Estimate {
        // 엔진은 늘 지도 안의 칸을 고른다. 그래도 칸 번호가 지도 밖이면 그 칸을 읽지 않고 숫자가 아닌 좌표를 낸다 —
        // provider 가 그 층의 좌표만 끈다(Android 는 여기서 예외로 같은 곳에 닿는다). 앱을 멈추지 않는다.
        guard engineEst.peakIndex >= 0 && engineEst.peakIndex < index.cellCount && belief.count == index.cellCount else {
            var out = engineEst
            out.x = .nan
            out.y = .nan
            lastEstimate = out
            return out
        }
        let minBleObs = index.isSparseMap ? 1 : 2
        if engineEst.bleUsed >= minBleObs { obsUpdates += 1 }
        let isStationary = motion == .stationary
        stillStreakTicks = isStationary ? stillStreakTicks + 1 : 0
        if !isStationary { sparseUnlockStreak = 0 }

        let (losRawX, losRawY) = computeLosTopKCentroid(engineEst.peakIndex, belief)

        let spreadM = computePosteriorSpreadM(belief)
        lastSpatialSpreadM = spreadM
        // (iOS 만) 첫 자리를 잡은 뒤 얼마 동안은 느리게 다가가거나 멈춰 고정하지 않고 바로 붙인다.
        if engineEst.initialized { ticksSinceFirstFix += 1 }
        let justStarted = snapAfterStart && ticksSinceFirstFix <= GridHmmConstants.startSnapTicks

        if !engineEst.initialized {
            filterX = losRawX
            filterY = losRawY
            lastZuptFrozen = false
            lastCorridorClamped = false
            lastAlpha = 0.0
            var out = engineEst
            out.x = filterX
            out.y = filterY
            out.rawX = losRawX
            out.rawY = losRawY
            lastEstimate = out
            return out
        }

        if !hasSmooth || obsUpdates <= GridHmmConstants.initSnapTicks || justStarted {
            let (px, py, clamped) = corridorIfEnabled(losRawX, losRawY)
            filterX = px
            filterY = py
            hasSmooth = true
            lastZuptFrozen = false
            lastCorridorClamped = clamped
            lastAlpha = 1.0
        } else {
            let zuptUnlockBySparseBle: Bool
            if index.isSparseMap && isStationary {
                let gapM = hypot(losRawX - filterX, losRawY - filterY)
                if gapM >= PositionStabilizer.sparseZuptUnlockGapM
                    && engineEst.confidence >= PositionStabilizer.sparseZuptUnlockMinConf {
                    sparseUnlockStreak += 1
                } else {
                    sparseUnlockStreak = 0
                }

                zuptUnlockBySparseBle = sparseUnlockStreak >= PositionStabilizer.sparseZuptUnlockStreak
            } else {
                zuptUnlockBySparseBle = false
            }
            let zuptFrozen = isStationary &&
                stillStreakTicks >= PositionStabilizer.zuptConfirmStillTicks &&
                obsUpdates > PositionStabilizer.zuptWarmupObsUpdates &&
                !zuptUnlockBySparseBle
            lastZuptFrozen = zuptFrozen

            if zuptFrozen {
                lastAlpha = 0.0
                lastCorridorClamped = false
            } else {
                let sharpness = (0.5 * engineEst.confidence + 0.5 * (1.0 - (spreadM / spreadNormM).kCoerceIn(0.0, 1.0)))
                    .kCoerceIn(0.0, 1.0)

                let alpha: Double
                let maxStepM: Double
                if isStationary {
                    let gap = hypot(losRawX - filterX, losRawY - filterY)
                    alpha = gap < PositionStabilizer.stillDeadbandM
                        ? 0.0 : (PositionStabilizer.lpfStillBaseAlpha + PositionStabilizer.lpfStillGainAlpha * sharpness)
                    maxStepM = (index.isSparseMap && zuptUnlockBySparseBle && gap >= 2.0)
                        ? PositionStabilizer.sparseMaxStepZuptUnlockM : PositionStabilizer.maxStepStillM
                } else if index.isSparseMap {
                    if motion == .walking {
                        alpha = PositionStabilizer.sparseLpfWalkBaseAlpha + PositionStabilizer.sparseLpfWalkGainAlpha * sharpness
                        maxStepM = PositionStabilizer.sparseMaxStepWalkM
                    } else {
                        alpha = PositionStabilizer.sparseLpfMoveBaseAlpha + PositionStabilizer.sparseLpfMoveGainAlpha * sharpness
                        maxStepM = PositionStabilizer.sparseMaxStepMoveM
                    }
                } else {
                    alpha = PositionStabilizer.lpfWalkBaseAlpha + PositionStabilizer.lpfWalkGainAlpha * sharpness
                    let walkStepM = fastWalkCap ? PositionStabilizer.maxStepWalkFastM : PositionStabilizer.maxStepWalkM
                    maxStepM = motion == .walking ? walkStepM : PositionStabilizer.maxStepMoveM
                }
                lastAlpha = alpha

                var dx = alpha * (losRawX - filterX)
                var dy = alpha * (losRawY - filterY)
                let step = hypot(dx, dy)
                if step > maxStepM && step > 1e-9 {
                    let scale = maxStepM / step
                    dx *= scale
                    dy *= scale
                }
                let candX = filterX + dx
                let candY = filterY + dy

                let (px, py, clamped) = corridorIfEnabled(candX, candY)
                filterX = px
                filterY = py
                lastCorridorClamped = clamped
            }
        }

        let found = index.cellIndexAt(filterX, filterY)
        let cellIdx = found >= 0 ? found : engineEst.peakIndex
        let cell = index.cells[cellIdx]
        var out = engineEst
        out.x = filterX
        out.y = filterY
        out.rawX = losRawX
        out.rawY = losRawY
        out.gridNo = cell.gridNo
        out.gridX = cell.gridX
        out.gridY = cell.gridY
        lastEstimate = out
        return out
    }

    private func computeLosTopKCentroid(_ peakIndex: Int, _ belief: [Double]) -> (Double, Double) {
        let table = useWallLogic ? losWithin18 : within18
        // 예전엔 번호가 표 밖일 때 그 칸을 읽어(같은 번호라 역시 밖) 앱이 멈췄다 — 읽지 않는다([apply] 가 먼저 거른다).
        guard peakIndex >= 0 && peakIndex < table.count && peakIndex < index.cellCount else { return (.nan, .nan) }
        // Kotlin `sortedByDescending { belief[it] }.take(LOS_TOP_K)` — 같은 값은 원래 순서대로.
        let top = stableSorted(table[peakIndex]) { belief[$0] > belief[$1] }.prefix(PositionStabilizer.losTopK)
        var wSum = 0.0
        var sx = 0.0
        var sy = 0.0
        for ci in top {
            let w = belief[ci]
            wSum += w
            sx += w * index.cells[ci].cx
            sy += w * index.cells[ci].cy
        }
        return wSum > 0.0 ? (sx / wSum, sy / wSum) : (index.cells[peakIndex].cx, index.cells[peakIndex].cy)
    }

    private func computePosteriorSpreadM(_ belief: [Double]) -> Double {
        var mx = 0.0
        var my = 0.0
        for i in 0..<index.cellCount {
            let p = belief[i]
            mx += p * index.cells[i].cx
            my += p * index.cells[i].cy
        }
        var variance = 0.0
        for i in 0..<index.cellCount {
            let dx = index.cells[i].cx - mx
            let dy = index.cells[i].cy - my
            variance += belief[i] * (dx * dx + dy * dy)
        }
        return sqrt(variance.kCoerceAtLeast(0.0))
    }

    func projectToCorridor(_ xM: Double, _ yM: Double) -> (Double, Double, Bool) {
        let margin = PositionStabilizer.blockedMarginM
        let minX = roomMinX + PositionStabilizer.roomMarginM
        let maxX = roomMaxX - PositionStabilizer.roomMarginM
        let minY = roomMinY + PositionStabilizer.roomMarginM
        let maxY = roomMaxY - PositionStabilizer.roomMarginM
        var x = xM.kCoerceIn(minX, maxX)
        var y = yM.kCoerceIn(minY, maxY)
        var clamped = false

        for _ in 0..<2 {
            guard let hit = index.blockedCells.first(where: { b in
                x >= b.x0 && x <= b.x1 && y >= b.y0 && y <= b.y1
            }) else { return (x, y, clamped) }

            clamped = true
            var candidates: [(Double, Double, Double)] = []
            if hit.x0 - margin >= minX {
                let nx = hit.x0 - margin
                candidates.append((abs(x - nx), nx, y))
            }
            if hit.x1 + margin <= maxX {
                let nx = hit.x1 + margin
                candidates.append((abs(nx - x), nx, y))
            }
            if hit.y0 - margin >= minY {
                let ny = hit.y0 - margin
                candidates.append((abs(y - ny), x, ny))
            }
            if hit.y1 + margin <= maxY {
                let ny = hit.y1 + margin
                candidates.append((abs(ny - y), x, ny))
            }
            candidates = stableSorted(candidates) { $0.0 < $1.0 }
            let safe = candidates.first(where: { c in
                !index.blockedCells.contains { ob in c.1 >= ob.x0 && c.1 <= ob.x1 && c.2 >= ob.y0 && c.2 <= ob.y1 }
            }) ?? candidates.first
            if let safe {
                x = safe.1
                y = safe.2
            }
        }
        return (x, y, clamped)
    }

    private func segmentClear(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Bool {
        if index.blockedCells.isEmpty { return true }
        let shrink = 0.02
        let lx = KMath.min(x0, x1)
        let hx = KMath.max(x0, x1)
        let ly = KMath.min(y0, y1)
        let hy = KMath.max(y0, y1)
        let cands = index.blockedCells.filter { b in
            b.x1 - shrink >= lx && b.x0 + shrink <= hx && b.y1 - shrink >= ly && b.y0 + shrink <= hy
        }
        if cands.isEmpty { return true }
        let dist = hypot(x1 - x0, y1 - y0)
        let steps = Swift.max(1, KMath.toInt(ceil(dist / 0.05)))
        for s in 0...steps {
            let t = Double(s) / Double(steps)
            let px = x0 + (x1 - x0) * t
            let py = y0 + (y1 - y0) * t
            for b in cands {
                if px > b.x0 + shrink && px < b.x1 - shrink && py > b.y0 + shrink && py < b.y1 - shrink {
                    return false
                }
            }
        }
        return true
    }
}
