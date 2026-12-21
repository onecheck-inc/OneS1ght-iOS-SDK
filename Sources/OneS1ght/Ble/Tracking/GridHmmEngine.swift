//
//  GridHmmEngine.swift
//  BLE 좌표 계산 본체 — Android `GridHmmEngine.kt` 와 같다. 칸마다 「폰이 여기 있을 확률」을 들고,
//  tick 마다 세 단계를 차례로 돈다.
//
//    1. MotionPredictor  — 움직인 만큼 확률을 옮긴다.
//    2. SignalScorer     — 들린 세기를 지도와 비교해 확률에 곱한다.
//    3. PositionPicker   — 확률이 몰린 곳에서 위치를 고르고 점을 다듬는다.
//
//  같은 입력이면 좌표가 Android 와 같아야 한다 — BleEngineParityTests 가 확인한다.
//
//  함께 보는 파일
//    GridHmmConfig.swift   — 숫자와 설정 (GridHmmTuning · GridHmmSettings · GridHmmConstants)
//    GridHmmTypes.swift    — 주고받는 값 (Observation · Estimate · MotionState)
//    CellGraph.swift       — 칸끼리의 연결(벽은 막는다)
//    HeadingAligner.swift  — 걸은 방향으로 도면 기준 방향 맞추기
//
//  일부 칸만 수집한 지도는 받지 않는다.
//

import Foundation

final class GridHmmEngine {
    let index: RadioMapIndex
    let settings: GridHmmSettings
    let tuning: GridHmmTuning
    let graph: CellGraph

    private let n: Int
    private var belief: [Double]
    private let predictor: MotionPredictor
    private let scorer: SignalScorer
    private let picker: PositionPicker

    init(index: RadioMapIndex, settings: GridHmmSettings = GridHmmSettings(), tuning: GridHmmTuning = GridHmmTuning()) {
        self.index = index
        self.settings = settings
        self.tuning = tuning
        graph = CellGraph(index)
        n = graph.n
        belief = [Double](repeating: 0, count: graph.n)
        predictor = MotionPredictor(graph: graph, settings: settings, tuning: tuning)
        scorer = SignalScorer(index: index, settings: settings, tuning: tuning)
        picker = PositionPicker(index: index, graph: graph, settings: settings, tuning: tuning)
        reset()
    }

    /// 모든 칸을 같은 확률로 되돌린다.
    func reset() {
        for i in 0..<n { belief[i] = 1.0 / Double(n) }
        scorer.reset()
        picker.reset()
    }

    /// 바깥에서 계산한 칸별 확률로 바꿔 낀다(방향 찾기가 끝났을 때). 고른 칸은 잊는다.
    func adoptBelief(_ newBelief: [Double]) {
        if newBelief.count != n { return }
        var s = 0.0
        for i in 0..<n { s += newBelief[i].kCoerceAtLeast(0.0) }
        if s <= 0.0 || s.isNaN { return }
        for i in 0..<n { belief[i] = newBelief[i].kCoerceAtLeast(0.0) / s }
        picker.forgetPeak()
    }

    /// 칸별 확률의 사본.
    func probabilities() -> [Double] { belief }

    /// 한 tick.
    /// [dispX]/[dispY] 는 지난 tick 뒤 움직인 거리(m, 도면 기준), [headingDeg] 는 폰이 향한 방향(도면 위 = 0).
    /// [headingConfirmed] 가 false 면 방향을 아직 믿지 않는다 — 걸음은 거리만, 지도는 네 방향 평균만 쓴다.
    func tick(
        dispX: Double,
        dispY: Double,
        motion: MotionState,
        headingDeg: Double,
        headingConfirmed: Bool,
        obs: Observation
    ) -> Estimate {
        predictor.predict(&belief, dispX: dispX, dispY: dispY, motion: motion, directional: headingConfirmed)
        let bleUsed = scorer.update(
            &belief, obs: obs, isStationary: motion == .stationary, headingDeg: headingDeg, headingConfirmed: headingConfirmed
        )
        return picker.pick(belief, bleUsed: bleUsed, motion: motion, obsUpdates: scorer.obsUpdates)
    }
}
