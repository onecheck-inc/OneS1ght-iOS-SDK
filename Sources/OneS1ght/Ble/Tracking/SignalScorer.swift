//
//  SignalScorer.swift
//  좌표 계산 2단계: 지금 들린 세기를 칸마다 지도 값과 비교해 확률에 곱한다 — Android `SignalScorer.kt` 와 같다.
//
//  - 비교는 기기끼리의 세기 차이로 한다: 칸마다 (들린 값 − 지도 값)의 가운데 값을 빼고 남은 차이만 본다.
//    폰마다 수신 감도가 몇 dB 씩 달라도 결과가 같다.
//  - 지도 값은 폰이 향한 방향(도면 기준 위 · 오른쪽 · 아래 · 왼쪽 네 번 수집)을 섞어 쓴다.
//    처음 몇 번과 방향을 아직 모를 때는 네 방향 평균(omni)만 쓴다.
//  - 크게 틀린 기기 하나가 점수를 망치지 않게 차이에 상한을 둔다. 흔들리는 기기는 덜 믿는다.
//  - 서 있을 때는 몇 tick 에 한 번만, 약하게 반영한다 — 같은 순간의 잡음을 여러 번 믿지 않게.
//  - 들리던 기기가 안 들리면 그 기기가 세게 들리던 칸의 점수를 깎는다.
//

import Foundation

final class SignalScorer {
    private let index: RadioMapIndex
    private let settings: GridHmmSettings
    private let tuning: GridHmmTuning
    private let n: Int
    private let a: Int
    private var logL: [Double]

    // 이번 tick 에 쓰는 기기들(앞에서 m 개만 쓴다).
    private var selAnchor: [Int]
    private var selObs: [Double]
    private var selW: [Double]
    private var selBaseW: [Double]
    private var selRef: [Double]
    private var selErr: [Double]
    private var selRel: [Double]
    private var sortIdx: [Int]

    /// 기기 2개 이상으로 신호를 반영한 횟수. 0 이면 아직 위치를 모른다.
    private(set) var obsUpdates = 0

    /// Kotlin `Int.MAX_VALUE / 2` — 시작하자마자 반영하게 크게 둔다.
    private static let ticksLongAgo = Int(Int32.max) / 2
    private var bleTicksSinceUpdate = SignalScorer.ticksLongAgo

    /// 이만큼의 기기로 반영해야 「위치를 한 번 잡았다」로 센다.
    private static let minBleForInit = 2

    init(index: RadioMapIndex, settings: GridHmmSettings, tuning: GridHmmTuning) {
        self.index = index
        self.settings = settings
        self.tuning = tuning
        n = index.cellCount
        a = index.anchorCount
        logL = [Double](repeating: 0, count: n)
        selAnchor = [Int](repeating: 0, count: a)
        selObs = [Double](repeating: 0, count: a)
        selW = [Double](repeating: 0, count: a)
        selBaseW = [Double](repeating: 0, count: a)
        selRef = [Double](repeating: 0, count: a)
        selErr = [Double](repeating: 0, count: a)
        selRel = [Double](repeating: 0, count: a)
        sortIdx = [Int](repeating: 0, count: a)
    }

    func reset() {
        obsUpdates = 0
        bleTicksSinceUpdate = SignalScorer.ticksLongAgo
    }

    /// [belief] 에 신호 점수를 곱하고 다시 합 1 로 맞춘다. 반영한 기기 수를 돌려준다(0 = 이번엔 안 함).
    func update(
        _ belief: inout [Double],
        obs: Observation,
        isStationary: Bool,
        headingDeg: Double,
        headingConfirmed: Bool
    ) -> Int {
        for c in 0..<n { logL[c] = 0.0 }

        let warmingUp = obsUpdates < tuning.warmupTicks
        let directionalAllowed = headingConfirmed && obsUpdates >= tuning.omniWarmupTicks
        let motionAware = settings.tech2MotionState
        let bleEvery = Swift.max(isStationary ? tuning.stationaryBleEveryTicks : tuning.walkingBleEveryTicks, 1)

        let bleWalkScale = settings.bleWalkScale
        let walkingTemper = bleWalkScale == GridHmmConstants.defaultBleWalkScale
            ? tuning.temperBleWalking : tuning.temperBleWalking * bleWalkScale
        let rawBleTemper = (motionAware && isStationary && !warmingUp) ? tuning.temperBleStationary : walkingTemper

        // 매 tick 반영할 때(처음 몇 번 · 정지/걸음 구분 끔)는 주기만큼 나눠 약하게 한다.
        let bleTemper = ((warmingUp || !motionAware) && bleEvery > 1) ? rawBleTemper / Double(bleEvery) : rawBleTemper
        bleTicksSinceUpdate += 1
        let applyBle = !motionAware || warmingUp || bleTicksSinceUpdate >= bleEvery
        var bleUsed = 0

        if applyBle {
            bleUsed = addLikelihood(obs.ble, headingDeg, tuning.sigmaBleDb, bleTemper, obs.bleSpread, directionalAllowed)
            if bleUsed > 0 { bleTicksSinceUpdate = 0 }
        }
        if bleUsed >= SignalScorer.minBleForInit { obsUpdates += 1 }

        if applyBle {
            for ai in obs.missingStrongBle {
                if ai < 0 || ai >= a { continue }
                let anchor = index.anchors[ai]
                if anchor.isTv && !settings.includeTv { continue }
                let strong = index.strongCells[ai]
                let pen = bleTemper * GridHmmConstants.missingStrongPenalty
                for c in 0..<n where strong[c] { logL[c] += pen }
            }
        }

        var maxL = -Double.infinity
        for c in 0..<n { maxL = KMath.max(maxL, logL[c]) }
        var s = 0.0
        for c in 0..<n {
            belief[c] *= exp(logL[c] - maxL)
            s += belief[c]
        }
        if s <= 0.0 || s.isNaN {
            for c in 0..<n { belief[c] = 1.0 / Double(n) }
        } else {
            for c in 0..<n { belief[c] /= s }
        }
        return bleUsed
    }

    /// 칸마다 신호 점수(로그)를 [logL] 에 더한다. 쓴 기기 수를 돌려준다.
    private func addLikelihood(
        _ obs: [(anchor: Int, dbm: Double)],
        _ headingDeg: Double,
        _ sigma: Double,
        _ temper: Double,
        _ spread: [Int: Double]?,
        _ directionalAllowed: Bool
    ) -> Int {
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

            // 흔들리는 기기일수록 비중을 줄인다(폭을 키운 만큼).
            let sp = settings.tech5OutlierCap ? (spread?[ai] ?? 0.0) : 0.0
            if sp > 0.0 && !sp.isNaN {
                let eff = hypot(sigma, GridHmmConstants.spreadSigmaGain * sp)
                    .kCoerceIn(sigma, KMath.max(sigma, GridHmmConstants.maxEffSigmaBleDb))
                selRel[m] = (sigma * sigma) / (eff * eff)
            } else {
                selRel[m] = 1.0
            }
            m += 1
        }
        let diff = settings.diffRssi && settings.tech4DiffRssi
        // 차이로 비교하려면 기기가 2개는 있어야 한다.
        if m == 0 || (diff && m < 2) { return 0 }

        var wSum = 0.0
        for k in 0..<m { wSum += selBaseW[k] }
        let swExp = settings.signalWeightExponent.kCoerceIn(
            GridHmmConstants.minSignalWeightExponent, GridHmmConstants.maxSignalWeightExponent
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

        let centerW = tuning.signalWeightAffectsCenter ? selW : selBaseW

        // 방향: 0~360 을 네 번 수집(0 위 · 1 오른쪽 · 2 아래 · 3 왼쪽) 사이에서 섞는다.
        let pocket = settings.pocketMode
        let pos = RadioMapIndex.norm360(headingDeg) / 90.0
        let r0 = KMath.toInt(floor(pos)) % 4
        let r1 = (r0 + 1) % 4
        let f = pos - floor(pos)

        let usePl = settings.pathLossSmoothing
        let roundSrc = usePl ? index.roundPathLossFilled : index.roundFilled
        let t0 = roundSrc[r0]
        let t1 = roundSrc[r1]
        let tNearest = roundSrc[KMath.toInt(floor(pos + 0.5)) % 4]
        let useNearest = tuning.nearestDirection
        let omni = usePl ? index.omniPathLossFilled : index.omniFilled
        let inv2s2 = 1.0 / (2.0 * sigma * sigma)
        let robust = settings.robustLikelihood
        let cap: Double
        if !settings.tech5OutlierCap {
            cap = .infinity
        } else if robust {
            cap = settings.effectiveResidualCapDb()
        } else {
            cap = tuning.huberCapDb
        }
        let blend: Double
        if !settings.tech1DirectionalDb || !directionalAllowed {
            blend = 0.0
        } else if robust {
            blend = GridHmmConstants.robustDirectionalBlend
        } else {
            blend = tuning.directionalBlend
        }
        let medianCenter = robust || tuning.robustCenter
        let dropWorst = tuning.dropWorstAnchor && m >= 4

        for c in 0..<n {
            let base = c * a

            for k in 0..<m {
                let idx = base + selAnchor[k]
                let ref: Double
                if pocket || blend <= 0.0 {
                    ref = Double(omni[idx])
                } else {
                    let dir = useNearest ? Double(tNearest[idx]) : (1.0 - f) * Double(t0[idx]) + f * Double(t1[idx])
                    ref = blend >= 1.0 ? dir : blend * dir + (1.0 - blend) * Double(omni[idx])
                }
                selRef[k] = ref
                selErr[k] = selObs[k] - ref
            }
            let center: Double
            if !diff {
                center = 0.0
            } else if medianCenter {
                center = weightedMedian(m, wSum, centerW)
            } else {
                var s = 0.0
                for k in 0..<m { s += centerW[k] * selErr[k] }
                center = s / wSum
            }
            var cost = 0.0
            var worst = 0.0
            for k in 0..<m {
                var d = selErr[k] - center

                if d > cap { d = cap } else if d < -cap { d = -cap }
                let ck = selW[k] * d * d * selRel[k]
                cost += ck
                if ck > worst { worst = ck }
            }
            if dropWorst { cost -= worst }
            logL[c] += -temper * cost * inv2s2
        }
        return m
    }

    /// [selErr] 앞 m 개의 가중 가운데 값.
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
