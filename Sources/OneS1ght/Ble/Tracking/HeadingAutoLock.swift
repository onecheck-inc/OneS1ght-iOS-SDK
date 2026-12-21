//
//  HeadingAutoLock.swift
//  나침반 값을 모를 때, 걸음과 세기 변화로 도면 기준 방향을 찾는다 — Android `HeadingAutoLock.kt` 와 같다.
//
//  방향 후보 8개(45° 간격)마다 칸별 확률을 따로 들고 걸음·세기를 반영한다. 한 방향 쪽으로 확률이 충분히 몰린 상태가
//  [lockStreak] 번 이어지고 [minWalkM] 넘게 걸었으면 그 방향으로 정하고, 그 둘레 방향들의 칸별 확률을 넘긴다.
//

import Foundation

final class HeadingAutoLock {
    struct LockResult {
        let offsetDeg: Double
        let concentration: Double
        let walkedM: Double
        let spatialBelief: [Double]
    }

    static let k = 8
    static let stepDeg = 360.0 / Double(k)
    static let minWalkM = 2.5
    static let lockConcentration = 0.72

    static let lockStreak = 8

    private static let outOfRoomPenalty = 0.35

    private static let headingFloor = 0.00025

    private let engine: GridHmmEngine
    private let index: RadioMapIndex
    private let n: Int
    private let a: Int
    private let cx: [Double]
    private let cy: [Double]
    private let roomMinX: Double
    private let roomMaxX: Double
    private let roomMinY: Double
    private let roomMaxY: Double

    private let sinH: [Double]
    private let cosH: [Double]

    private var bel: [[Double]]
    private var nxt: [[Double]]
    private var logL: [[Double]]
    private var wScratch: [Double]

    private var selAnchor: [Int]
    private var selObs: [Double]
    private var selW: [Double]
    private var selBaseW: [Double]
    private var selErr: [Double]
    private var sortIdx: [Int]

    private(set) var isLocked = false

    private(set) var concentration = 0.0

    private(set) var estimatedOffsetDeg = 0.0

    private(set) var walkedM = 0.0

    private var streak = 0

    init(engine: GridHmmEngine) {
        self.engine = engine
        let index = engine.index
        self.index = index
        let n = index.cellCount
        let a = index.anchorCount
        self.n = n
        self.a = a
        cx = index.cells.map(\.cx)
        cy = index.cells.map(\.cy)
        // Kotlin `minOf { }` / `maxOf { }` — Math.min/max 로 접는다. 칸이 없으면 Kotlin 은 예외(NoSuchElementException).
        func fold(_ pick: (MapCell) -> Double, _ op: (Double, Double) -> Double) -> Double {
            var v = pick(index.cells[0])
            for c in index.cells.dropFirst() { v = op(v, pick(c)) }
            return v
        }
        roomMinX = fold({ $0.x0 }, KMath.min)
        roomMaxX = fold({ $0.x1 }, KMath.max)
        roomMinY = fold({ $0.y0 }, KMath.min)
        roomMaxY = fold({ $0.y1 }, KMath.max)

        sinH = (0..<HeadingAutoLock.k).map { sin(KMath.toRadians(Double($0) * HeadingAutoLock.stepDeg)) }
        cosH = (0..<HeadingAutoLock.k).map { cos(KMath.toRadians(Double($0) * HeadingAutoLock.stepDeg)) }

        bel = [[Double]](repeating: [Double](repeating: 0, count: n), count: HeadingAutoLock.k)
        nxt = [[Double]](repeating: [Double](repeating: 0, count: n), count: HeadingAutoLock.k)
        logL = [[Double]](repeating: [Double](repeating: 0, count: n), count: HeadingAutoLock.k)
        wScratch = [Double](repeating: 0, count: n)

        selAnchor = [Int](repeating: 0, count: a)
        selObs = [Double](repeating: 0, count: a)
        selW = [Double](repeating: 0, count: a)
        selBaseW = [Double](repeating: 0, count: a)
        selErr = [Double](repeating: 0, count: a)
        sortIdx = [Int](repeating: 0, count: a)

        reset()
    }

    func reset() {
        let initP = 1.0 / Double(HeadingAutoLock.k * n)
        for h in 0..<HeadingAutoLock.k {
            for c in 0..<n { bel[h][c] = initP }
        }
        isLocked = false
        concentration = 0.0
        estimatedOffsetDeg = 0.0
        walkedM = 0.0
        streak = 0
    }

    func markManuallyConfirmed() {
        isLocked = true
        concentration = 1.0
        streak = 0
    }

    func tick(
        rawDx: Double,
        rawDy: Double,
        stepLenThisTick: Double,
        rawGyroDeg: Double,
        isStationary: Bool,
        obs: Observation,
        settings: GridHmmSettings
    ) -> LockResult? {
        let K = HeadingAutoLock.k
        if isLocked || rawGyroDeg.isNaN { return nil }
        walkedM += stepLenThisTick

        let graph = engine.graph
        let tuning = engine.tuning
        let dist = hypot(rawDx, rawDy)
        let stay = isStationary ? tuning.stayStationary : 0.97
        let walkSigma = tuning.walkSigmaM
        let inv2s2 = 1.0 / (2.0 * walkSigma * walkSigma)
        let useNear = dist + 3.0 * walkSigma <= graph.nearRadiusM

        var totalMass = 0.0
        for h in 0..<K {
            for c in 0..<n { nxt[h][c] = 0.0 }
            if dist < GridHmmConstants.minDisplacementM {
                for i in 0..<n {
                    let bi = bel[h][i]
                    if bi < 1e-15 { continue }
                    let nb = graph.neighbors[i]
                    if nb.isEmpty {
                        nxt[h][i] += bi
                        continue
                    }
                    nxt[h][i] += bi * stay
                    let share = bi * (1.0 - stay) / Double(nb.count)
                    for j in nb { nxt[h][j] += share }
                }
            } else {
                let dxH = rawDx * cosH[h] + rawDy * sinH[h]
                let dyH = -rawDx * sinH[h] + rawDy * cosH[h]
                for i in 0..<n {
                    let bi = bel[h][i]
                    if bi < 1e-12 { continue }
                    let tx = cx[i] + dxH
                    let ty = cy[i] + dyH
                    let outPen = (tx < roomMinX || tx > roomMaxX || ty < roomMinY || ty > roomMaxY)
                        ? HeadingAutoLock.outOfRoomPenalty : 1.0
                    let targets = useNear ? graph.near[i] : graph.farPassable[i]
                    var wsum = 0.0
                    for k in targets.indices {
                        let j = targets[k]
                        let ex = cx[j] - tx
                        let ey = cy[j] - ty
                        let w = exp(-(ex * ex + ey * ey) * inv2s2)
                        wScratch[k] = w
                        wsum += w
                    }
                    if wsum < 1e-12 {
                        nxt[h][i] += bi * HeadingAutoLock.outOfRoomPenalty
                    } else {
                        let sc = (bi * outPen) / wsum
                        for k in targets.indices { nxt[h][targets[k]] += wScratch[k] * sc }
                    }
                }
            }
            for c in 0..<n { totalMass += nxt[h][c] }
        }

        let uf = isStationary ? tuning.uniformFloorStationary : tuning.uniformFloor
        if totalMass > 0.0 {
            for h in 0..<K {
                var hSum = 0.0
                for c in 0..<n { hSum += nxt[h][c] }
                let hMass = (1.0 - HeadingAutoLock.headingFloor) * (hSum / totalMass) + HeadingAutoLock.headingFloor / Double(K)
                if hSum > 1e-15 {
                    let scale = hMass * (1.0 - uf) / hSum
                    let floorCell = hMass * uf / Double(n)
                    for c in 0..<n { bel[h][c] = nxt[h][c] * scale + floorCell }
                } else {
                    for c in 0..<n { bel[h][c] = hMass / Double(n) }
                }
            }
        }

        let bleTemper = isStationary
            ? tuning.temperBleStationary
            : tuning.temperBleWalking / Double(Swift.max(tuning.walkingBleEveryTicks, 1))
        let bleBlend = settings.robustLikelihood ? GridHmmConstants.robustDirectionalBlend : tuning.directionalBlend
        var globalMaxL = -Double.infinity
        for h in 0..<K {
            for c in 0..<n { logL[h][c] = 0.0 }
            let hdgH = RadioMapIndex.norm360(rawGyroDeg + Double(h) * HeadingAutoLock.stepDeg)
            addLikelihood(h, obs.ble, hdgH, bleBlend, tuning.sigmaBleDb, bleTemper, settings)
            for ai in obs.missingStrongBle {
                if ai < 0 || ai >= a { continue }
                let anchor = index.anchors[ai]
                if anchor.isTv && !settings.includeTv { continue }
                let strong = index.strongCells[ai]
                let pen = index.isSparseMap
                    ? bleTemper * GridHmmConstants.sparseMissingPenalty * anchor.weight
                    : bleTemper * GridHmmConstants.missingStrongPenalty
                for c in 0..<n where strong[c] { logL[h][c] += pen }
            }
            if index.isSparseMap && !obs.missingUnseenTier1Ble.isEmpty {
                for ai in obs.missingUnseenTier1Ble {
                    if ai < 0 || ai >= a { continue }
                    let anchor = index.anchors[ai]
                    if anchor.isSparse || (anchor.isTv && !settings.includeTv) { continue }
                    let strong = index.strongCells[ai]
                    let pen = bleTemper * GridHmmConstants.sparseUnseenTier1Penalty * anchor.weight
                    for c in 0..<n where strong[c] { logL[h][c] += pen }
                }
            }
            for c in 0..<n where logL[h][c] > globalMaxL { globalMaxL = logL[h][c] }
        }

        var gSum = 0.0
        for h in 0..<K {
            for c in 0..<n {
                let v = bel[h][c] * exp(logL[h][c] - globalMaxL)
                bel[h][c] = v
                gSum += v
            }
        }
        if gSum <= 0.0 || gSum.isNaN {
            reset()
            return nil
        }
        for h in 0..<K {
            for c in 0..<n { bel[h][c] /= gSum }
        }

        var sSin = 0.0
        var sCos = 0.0
        for h in 0..<K {
            var ph = 0.0
            for c in 0..<n { ph += bel[h][c] }
            sSin += ph * sinH[h]
            sCos += ph * cosH[h]
        }
        let r = hypot(sSin, sCos)
        let estOff = RadioMapIndex.norm360(KMath.toDegrees(atan2(sSin, sCos)))
        concentration = r
        estimatedOffsetDeg = estOff

        if walkedM >= HeadingAutoLock.minWalkM && r >= HeadingAutoLock.lockConcentration {
            streak += 1
            if streak >= HeadingAutoLock.lockStreak {
                isLocked = true
                return LockResult(
                    offsetDeg: RadioMapIndex.norm180(estOff),
                    concentration: r,
                    walkedM: walkedM,
                    spatialBelief: winningSpatialBelief(estOff)
                )
            }
        } else {
            streak = 0
        }
        return nil
    }

    private func winningSpatialBelief(_ lockedOffDeg: Double) -> [Double] {
        var out = [Double](repeating: 0, count: n)
        var sum = 0.0
        for h in 0..<HeadingAutoLock.k {
            if abs(RadioMapIndex.norm180(Double(h) * HeadingAutoLock.stepDeg - lockedOffDeg)) <= HeadingAutoLock.stepDeg + 1.0 {
                for c in 0..<n {
                    out[c] += bel[h][c]
                    sum += bel[h][c]
                }
            }
        }
        if sum > 0.0 {
            for c in 0..<n { out[c] /= sum }
        } else {
            for c in 0..<n { out[c] = 1.0 / Double(n) }
        }
        return out
    }

    /// 방향 후보 [h] 의 칸별 신호 점수(로그)를 logL[h] 에 더한다.
    private func addLikelihood(
        _ h: Int,
        _ obs: [(anchor: Int, dbm: Double)],
        _ headingDeg: Double,
        _ blend: Double,
        _ sigma: Double,
        _ temper: Double,
        _ settings: GridHmmSettings
    ) {
        var m = 0
        for (ai, v) in obs {
            // 기기마다 한 번만 온다(BlePositionTracker) — 그래도 기기 수보다 많이 오면 자리 밖을 쓰지 않는다(앱이 멈춘다).
            if m >= a { break }
            if ai < 0 || ai >= a || v.isNaN { continue }
            let anchor = index.anchors[ai]
            if anchor.isTv && !settings.includeTv { continue }
            selAnchor[m] = ai
            selObs[m] = v
            selW[m] = anchor.weight
            selBaseW[m] = anchor.weight
            m += 1
        }
        let rawDiff = settings.diffRssi
        let useSparseSoftDiff = index.isSparseMap && rawDiff
        let singleAnchorFallback = index.isSparseMap && !useSparseSoftDiff && rawDiff && m == 1
        if m == 0 || (rawDiff && m < 2 && !useSparseSoftDiff && !singleAnchorFallback) { return }
        let diff = rawDiff && !singleAnchorFallback
        let effSigma = singleAnchorFallback ? sigma * 1.4 : sigma
        let effTemper = singleAnchorFallback ? temper * 0.5 : temper

        var wSum = 0.0
        for k in 0..<m { wSum += selBaseW[k] }

        let swExp = settings.signalWeightExponent.kCoerceIn(
            GridHmmConstants.minSignalWeightExponent,
            GridHmmConstants.maxSignalWeightExponent
        )
        if swExp > 0.0 && m >= GridHmmConstants.signalWeightMinAnchors && wSum > 0.0 {
            var obsSum = 0.0
            for k in 0..<m { obsSum += selBaseW[k] * selObs[k] }
            let obsMean = obsSum / wSum
            var newWSum = 0.0
            for k in 0..<m {
                let mult = pow(10.0, swExp * (selObs[k] - obsMean) / 20.0)
                    .kCoerceIn(GridHmmConstants.signalWeightMinMult, GridHmmConstants.signalWeightMaxMult)
                let w = selBaseW[k] * mult
                selW[k] = w
                newWSum += w
            }
            if newWSum > 0.0 {
                let norm = wSum / newWSum
                for k in 0..<m { selW[k] *= norm }
            }
        }
        let centerW = engine.tuning.signalWeightAffectsCenter ? selW : selBaseW

        let pos = RadioMapIndex.norm360(headingDeg) / 90.0
        let r0 = KMath.toInt(floor(pos)) % 4
        let r1 = (r0 + 1) % 4
        let f = pos - floor(pos)
        let usePl = settings.pathLossSmoothing
        let roundSrc = usePl ? index.roundPathLossFilled : index.roundFilled
        let t0 = roundSrc[r0]
        let t1 = roundSrc[r1]
        let tNearest = roundSrc[KMath.toInt(floor(pos + 0.5)) % 4]
        let useNearest = engine.tuning.nearestDirection
        let omni = usePl ? index.omniPathLossFilled : index.omniFilled
        let inv2s2 = 1.0 / (2.0 * effSigma * effSigma)
        let robust = settings.robustLikelihood

        let cap = robust ? GridHmmConstants.legacyRobustCapDb : engine.tuning.huberCapDb
        let medianCenter = robust || engine.tuning.robustCenter

        for c in 0..<n {
            let base = c * a
            for k in 0..<m {
                let idx = base + selAnchor[k]
                let ref: Double
                if blend <= 0.0 {
                    ref = Double(omni[idx])
                } else {
                    let dir = useNearest ? Double(tNearest[idx]) : (1.0 - f) * Double(t0[idx]) + f * Double(t1[idx])
                    ref = blend >= 1.0 ? dir : blend * dir + (1.0 - blend) * Double(omni[idx])
                }
                selErr[k] = selObs[k] - ref
            }
            let center: Double
            if !diff {
                center = 0.0
            } else if useSparseSoftDiff {
                let rawCenter: Double
                if m >= 3 && medianCenter {
                    rawCenter = weightedMedian(m, wSum, centerW)
                } else {
                    var s = 0.0
                    for k in 0..<m { s += centerW[k] * selErr[k] }
                    rawCenter = s / wSum
                }
                center = rawCenter * (wSum / (wSum + GridHmmConstants.sparseOffsetPriorLambda))
            } else if medianCenter {
                center = weightedMedian(m, wSum, centerW)
            } else {
                var s = 0.0
                for k in 0..<m { s += centerW[k] * selErr[k] }
                center = s / wSum
            }
            var cost: Double
            if useSparseSoftDiff {
                let bCap = center.kCoerceIn(-cap, cap)
                cost = GridHmmConstants.sparseOffsetPriorLambda * bCap * bCap
            } else {
                cost = 0.0
            }
            for k in 0..<m {
                var d = selErr[k] - center
                if d > cap { d = cap } else if d < -cap { d = -cap }
                cost += selW[k] * d * d
            }
            logL[h][c] += -effTemper * cost * inv2s2
        }
    }

    private func weightedMedian(_ m: Int, _ wSum: Double, _ weights: [Double]) -> Double {
        for k in 0..<m { sortIdx[k] = k }
        if m > 1 {
            for i in 1..<m {
                let v = sortIdx[i]
                var j = i - 1
                while j >= 0 && selErr[sortIdx[j]] > selErr[v] {
                    sortIdx[j + 1] = sortIdx[j]
                    j -= 1
                }
                sortIdx[j + 1] = v
            }
        }
        let half = wSum / 2.0
        var acc = 0.0
        for i in 0..<m {
            let k = sortIdx[i]
            acc += weights[k]
            if acc > half + 1e-9 { return selErr[k] }
            if acc >= half - 1e-9 { return (selErr[k] + selErr[sortIdx[Swift.min(i + 1, m - 1)]]) / 2.0 }
        }
        return selErr[sortIdx[m - 1]]
    }
}
