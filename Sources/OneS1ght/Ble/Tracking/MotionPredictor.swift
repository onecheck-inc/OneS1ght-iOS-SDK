//
//  MotionPredictor.swift
//  좌표 계산 1단계: 폰이 움직인 만큼 칸별 확률을 옮긴다 — Android `MotionPredictor.kt` 와 같다.
//
//  - 서 있음: 대부분 제자리, 조금만 이웃 칸으로 번진다.
//  - 흔들림(걸음 없음): 제자리 둘레로 고르게 퍼진다.
//  - 걸음: 걸음 방향 · 거리만큼 옮긴다. 방향을 아직 모르면(또는 주머니 모드) 거리만 쓰고
//    둘레 고리 모양으로 퍼뜨린다.
//  끝에 모든 칸에 아주 작은 확률을 깔아 둔다 — 한 곳에 갇혀 못 빠져나오는 걸 막는다.
//

import Foundation

final class MotionPredictor {
    private let graph: CellGraph
    private let settings: GridHmmSettings
    private let tuning: GridHmmTuning
    private let n: Int
    private let cx: [Double]
    private let cy: [Double]
    private var next: [Double]
    private var wScratch: [Double]

    init(graph: CellGraph, settings: GridHmmSettings, tuning: GridHmmTuning) {
        self.graph = graph
        self.settings = settings
        self.tuning = tuning
        n = graph.n
        cx = graph.cx
        cy = graph.cy
        next = [Double](repeating: 0, count: graph.n)
        wScratch = [Double](repeating: 0, count: graph.n)
    }

    /// [belief] 를 제자리에서 바꾼다. [directional] 이 false 면 걸음 방향을 안 쓴다.
    func predict(_ belief: inout [Double], dispX: Double, dispY: Double, motion: MotionState, directional: Bool) {
        for i in 0..<n { next[i] = 0.0 }
        let dist = hypot(dispX, dispY)
        if dist < GridHmmConstants.minDisplacementM && motion == .moving {
            spread(belief, 0.0, 0.0, tuning.movingDiffusionSigmaM, ring: false)
        } else if dist < GridHmmConstants.minDisplacementM {
            for i in 0..<n {
                let bi = belief[i]
                let nb = graph.neighbors[i]
                if nb.isEmpty {
                    next[i] += bi
                    continue
                }
                next[i] += bi * tuning.stayStationary
                let share = bi * (1.0 - tuning.stayStationary) / Double(nb.count)
                for j in nb { next[j] += share }
            }
        } else {
            let ring = settings.pocketMode || !directional
            let sigma = ring ? tuning.pocketSigmaM : tuning.walkSigmaM
            spread(belief, dispX, dispY, sigma, ring: ring)
        }

        var s = 0.0
        for i in 0..<n { s += next[i] }
        let uFloor = motion == .stationary ? tuning.uniformFloorStationary : tuning.uniformFloor
        let floorP = uFloor / Double(n)
        if s <= 1e-15 || s.isNaN {
            for i in 0..<n { belief[i] = (1.0 - uFloor) * belief[i] + floorP }
        } else {
            for i in 0..<n { belief[i] = (1.0 - uFloor) * next[i] / s + floorP }
        }
    }

    /// 칸마다 (dispX, dispY) 만큼 떨어진 곳을 중심으로 [sigma] 폭의 종 모양으로 나눠 준다.
    /// [ring] 이면 방향 없이 거리만 맞는 둘레로 나눠 준다. 갈 수 있는 칸이 하나도 안 맞으면 제자리에 둔다.
    private func spread(_ belief: [Double], _ dispX: Double, _ dispY: Double, _ sigma: Double, ring: Bool) {
        let dist = hypot(dispX, dispY)
        let inv2s2 = 1.0 / (2.0 * sigma * sigma)
        let useNear = dist + 3.0 * sigma <= graph.nearRadiusM
        for i in 0..<n {
            let bi = belief[i]
            let targets = useNear ? graph.near[i] : graph.farPassable[i]
            var wsum = 0.0
            for k in targets.indices {
                let j = targets[k]
                let dx = cx[j] - cx[i]
                let dy = cy[j] - cy[i]
                let e: Double
                if ring {
                    let r = hypot(dx, dy) - dist
                    e = r * r
                } else {
                    let ex = dx - dispX
                    let ey = dy - dispY
                    e = ex * ex + ey * ey
                }
                let w = exp(-e * inv2s2)
                wScratch[k] = w
                wsum += w
            }
            if wsum < 1e-12 {
                next[i] += bi
                continue
            }
            let scale = bi / wsum
            for k in targets.indices { next[targets[k]] += wScratch[k] * scale }
        }
    }
}
