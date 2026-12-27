//
//  GridHmmConfig.swift
//  좌표 계산([GridHmmEngine])에 쓰는 숫자와 스위치 — Android `GridHmmConfig.kt` 와 같은 값이다.
//
//  읽는 법
//  · 계산은 0.1초(tick)마다 한 번 돈다(BlePositionTracker.tickMs). 「tick 당」 숫자는 ×10 하면 1초 기준이다.
//    예) maxStepMoveM 0.12 m/tick = 초속 1.2 m.
//  · 「반영 세기」는 신호 점수를 확률에 얼마나 세게 곱하는지다. 1.0 이면 그대로, 0.5 면 그 절반 세기.
//    클수록 지금 들린 신호를 믿고, 작을수록 걸음과 지난 위치를 믿는다.
//  · 값은 현장 실측으로 맞춘 것이다. 바꾸면 좌표가 바뀐다 — Android 와 같은 값이어야 한다(BleEngineParityTests).
//  · 숫자는 한 곳에만 있다. [GridHmmTuning] 은 엔진 코드가 `tuning.` 으로 읽는 값,
//    [GridHmmConstants] 는 코드에서 바로 읽는 값이다.
//

import Foundation

/// 계산 세기 · 폭 같은 숫자 조정값. 단계 순서대로 적었다.
struct GridHmmTuning {

    // ── 1단계 · 움직인 만큼 옮기기 (MotionPredictor) ──────────────────────────

    /// 서 있을 때 tick 마다 제자리에 남는 확률. 나머지 0.5% 는 이웃 칸으로 번진다(1초면 약 95% 가 남는다).
    var stayStationary: Double = 0.995

    /// 걸음만큼 옮길 때 퍼지는 폭(m), 방향을 알 때. 작을수록 걸음 계산을 더 믿는다.
    /// 0.65 보다 이 값에서 실측 오차가 줄었다 — 걷는 동안 신호가 비슷한 다른 자리로 덜 끌려간다.
    var walkSigmaM: Double = 0.45

    /// 방향 없이 거리만 쓸 때(방향 확정 전 · 주머니 모드)의 폭(m). 걸은 거리만큼 떨어진 둘레에 고리 모양으로 퍼진다.
    var pocketSigmaM: Double = 0.55

    /// 흔들리는데 걸음은 안 잡힐 때 tick 마다 제자리 둘레로 퍼지는 폭(m). 0.2초마다 0.45 m 와 1초 기준으로 같다(0.45/√2).
    var movingDiffusionSigmaM: Double = 0.32

    /// 움직일 때 tick 마다 전체 확률의 이만큼을 모든 칸에 고르게 다시 깐다(1초면 약 2%). 틀린 자리에 갇혀도 빠져나올 수 있게.
    var uniformFloor: Double = 0.002

    /// 서 있을 때는 그 1/3(1초면 약 0.7%). 벽 너머로 순간이동하지 않으면서, 틀린 자리에서는 결국 빠져나오게.
    var uniformFloorStationary: Double = 0.00067

    // ── 2단계 · 신호 반영 (SignalScorer) ──────────────────────────────────────

    /// 들린 세기와 지도 값의 차이를 볼 때 기준 폭(dB). 이 정도 차이는 보통 잡음으로 본다. 작을수록 작은 차이에도 점수가 크게 갈린다.
    var sigmaBleDb: Double = 6.0

    /// 걸을 때 반영 세기. [walkingBleEveryTicks](0.5초)마다 한 번, 0.5배.
    /// 쓰는 신호는 최근 1초치라 앞뒤 반영이 반씩 겹친다 — 1초 기준으로 1.0배가 된다.
    var temperBleWalking: Double = 0.5
    var walkingBleEveryTicks: Int = 5

    /// 서 있을 때 반영 세기. [stationaryBleEveryTicks](1초)마다 한 번, 0.067배 — 걸을 때의 약 1/15.
    /// 서 있으면 비슷한 잡음이 계속 들어오므로, 같은 잡음을 여러 번 믿지 않게 아주 약하게 쌓는다.
    var temperBleStationary: Double = 0.067
    var stationaryBleEveryTicks: Int = 10

    /// 기기 하나의 차이 상한(dB). [GridHmmSettings.robustLikelihood] 를 끈 때만 쓴다(켠 때는 [GridHmmSettings.residualCapDb]).
    var huberCapDb: Double = 15.0

    // 계산 방식 선택 — 기본값 그대로 쓴다.

    /// 기준점(기기들 차이의 가운데)을 평균 대신 가운데 값으로. robustLikelihood 가 켜져 있으면 어차피 가운데 값이다.
    var robustCenter: Bool = false

    /// 기기가 4개 이상이면 가장 크게 틀린 기기 하나를 빼고 계산한다.
    var dropWorstAnchor: Bool = false

    /// robustLikelihood 를 끈 때 방향별 지도의 비중(1 = 방향별 지도만, 0 = 네 방향 평균만).
    var directionalBlend: Double = 1.0

    /// 가까운 두 방향을 섞지 않고 가장 가까운 한 방향 지도만 쓴다.
    var nearestDirection: Bool = false

    /// 센 기기에 준 무게를 기준점 계산에도 쓴다.
    var signalWeightAffectsCenter: Bool = false

    // ── 시작 직후 ──────────────────────────────────────────────────────────────

    /// 처음 6번 반영(신호가 들리면 약 0.6초)은 서 있어도 tick 마다 반영해 첫 위치를 빨리 잡는다. 대신 세기는 주기만큼 나눠 약하게.
    var warmupTicks: Int = 6

    /// 처음 6번 반영은 네 방향 평균 지도만 쓴다 — 방향이 아직 틀렸거나 한 방향 수집분의 잡음에 휘둘리지 않게.
    var omniWarmupTicks: Int = 6

    /// 처음 몇 번 반영까지 점을 다듬지 않고 바로 붙인다. 값과 이유는 [GridHmmConstants.initSnapTicks].
    var initSnapTicks: Int = GridHmmConstants.initSnapTicks

    // ── 3단계 · 위치 고르기 (PositionPicker) ──────────────────────────────────

    /// 고른 자리에서 [GridHmmConstants.estimateRadiusM] 넘게 떨어진 곳이 이기면, 그쪽이 이만큼 tick 연속 이겨야 옮긴다.
    /// 서 있을 때 8번(0.8초) · 움직일 때 6번(0.6초). 몇 배 이겨야 하는지는 [GridHmmConstants.farJumpRatioStill].
    /// 서 있을 때 두 자리를 오가는 것과, 걷다가 한 번에 3 m 넘게 튀는 것을 함께 막는다.
    var farJumpStreakStill: Int = 8
    var farJumpStreakMoving: Int = 6

    /// 아주 먼(4 m 넘게) 곳으로 옮길 때는 더 까다롭게 — 움직일 때 1.85배 · 12번(1.2초), 서 있을 때 2.0배 · 14번(1.4초).
    /// 신호가 비슷한 먼 칸으로 한 번에 건너뛰는 것을 늦춘다. 2.5 m 부터 적용하면 실측에서 오히려 나빴다 —
    /// 그 거리의 점프는 절반이 맞는 쪽으로 가는 교정이었다.
    var farJumpLongDistM: Double = 4.0
    var farJumpLongRatioMoving: Double = 1.85
    var farJumpLongStreakMoving: Int = 12
    var farJumpLongRatioStill: Double = 2.00
    var farJumpLongStreakStill: Int = 14

    // ── 점 다듬기 (PositionPicker) ────────────────────────────────────────────

    /// 움직일 때 점이 tick 마다 목표까지 남은 거리의 44%(= 1 − 0.56)씩 다가간다.
    var dotSmoothing: Double = 0.56

    /// 서 있을 때는 25%(= 1 − 0.75)씩. 남은 거리가 [GridHmmConstants.stillDeadbandM] 안이면 움직이지 않는다.
    var dotSmoothingStill: Double = 0.75

    /// 점이 tick 마다 갈 수 있는 최대 거리(m). 걸음 0.12(초속 1.2 m) · 걸음 없이 흔들림 0.09(0.9 m) · 서 있음 0.05(0.5 m).
    /// 실내에서 잰 걸음 속도(가운데 값 초속 0.86 m, 빠른 쪽 10% 는 1.09 m 이상)보다 조금 넉넉하게 잡았다.
    var maxStepMoveM: Double = 0.12
    var maxStepNoStepM: Double = 0.09
    var maxStepStillM: Double = 0.05

    /// 서 있을 때, 1.5 m 넘게 떨어져 있고 그 둘레 확률이 45% 안 되는 곳으로는 점을 끌고 가지 않는다(헛것으로 본다).
    var stillGhostGapM: Double = 1.5
    var stillGhostMaxConf: Double = 0.45
}

/// 계산 단계 켜고 끄기 · 방식 선택. SDK 는 기본값만 쓴다.
final class GridHmmSettings {
    /// 기기끼리의 세기 차이로 비교한다 — 폰마다 다른 수신 감도가 상쇄된다.
    var diffRssi: Bool = true

    /// 이름 표시로 TV 류라고 알려진 기기도 쓴다.
    var includeTv: Bool = true

    /// 주머니 모드 — 방향별 지도를 쓰지 않고, 걸음은 거리만 쓴다.
    var pocketMode: Bool = false

    /// 한 기기가 크게 틀려도 점수를 망치지 않게, 차이에 상한([residualCapDb])을 두고 기준점을 가운데 값으로 잡는다.
    var robustLikelihood: Bool = true

    /// 기기 하나의 차이를 이 dB 넘게는 세지 않는다. [effectiveResidualCapDb] 가 허용 범위로 자른다.
    var residualCapDb: Double = GridHmmConstants.defaultResidualCapDb

    /// 세게(가까이) 들리는 기기에 무게를 더 줄지 — 0 끔 · 0.5 약하게 · 1 강하게 · 2 최대.
    var signalWeightExponent: Double = GridHmmConstants.defaultSignalWeightExponent

    /// 걸을 때 반영 세기 배율(1 = 그대로).
    var bleWalkScale: Double = GridHmmConstants.defaultBleWalkScale

    /// true 면 거리 감쇠 모형으로 다듬은 지도 값을, false 면 수집한 값을 그대로 쓴다.
    var pathLossSmoothing: Bool = GridHmmConstants.defaultPathLossSmoothing

    // 단계별 켜기. 1 방향별 지도 · 2 정지/걸음 구분 · 4 기기 간 차이 비교 · 5 튀는 값 상한 · 6 멀리 튀기 막기.
    // (3 은 동시 스캔 보호 — BleCoexGuard 가 늘 하므로 여기엔 없다.)
    var tech1DirectionalDb: Bool = true
    var tech2MotionState: Bool = true
    var tech4DiffRssi: Bool = true
    var tech5OutlierCap: Bool = true
    var tech6AntiJump: Bool = true

    /// (iOS 만 — 디바이스 이름으로 맞출 때) 전파지도와 계속 크게 어긋나는 기기를 그 세션의 계산에서 뺀다(BlePositionTracker ③).
    /// 기본은 끈다 — 끄면 계산은 Android 와 한 자리도 다르지 않다(엔진 일치 시험이 그대로 맞는다). BleFloorProvider 가 iOS 에서 켠다.
    var excludePersistentOutliers: Bool = false

    /// (iOS 만) 첫 자리를 잡은 뒤 [GridHmmConstants.startSnapTicks](약 3초) 동안은 점을 다듬지 않고 고른 자리에 바로 붙인다
    /// (PositionPicker · PositionStabilizer). 그동안은 서 있을 때의 느린 이동 · 멈춤 고정을 하지 않는다. 켠 직후 틀린 첫 자리에서
    /// 점이 천천히 기어오는 것을 막는다. 그 뒤로는 예전과 같다.
    /// 기본은 끈다 — 끄면 계산은 Android 와 한 자리도 다르지 않다(엔진 일치 시험이 그대로 맞는다). BleFloorProvider 가 iOS 에서 켠다.
    var snapAfterStart: Bool = false

    /// (iOS 만) 좌표 계산과 방향 찾기에 네 방향 평균 지도만 쓴다 — 방향별 지도를 섞지 않는다([robustDirectionalBlend] 가 0).
    /// 한 방향으로 잠깐 서서 모은 값은 흔들림이 커서, 섞으면 오히려 자리를 틀리게 고른다.
    /// 기본은 끈다 — 끄면 계산은 Android 와 한 자리도 다르지 않다. BleFloorProvider 가 iOS 에서 켠다.
    var omniMapOnly: Bool = false

    /// (iOS 만) 걷는 동안 점이 tick 마다 갈 수 있는 최대 거리를 [PositionStabilizer.maxStepWalkFastM] 으로 올린다.
    /// 계산이 실제로는 0.1초보다 조금 길게 돌아, 0.12 m/tick 은 초속 1.1 m 쯤이다 — 그보다 빨리 걸으면 점이 뒤처진다.
    /// 걸음 없이 흔들릴 때 · 서 있을 때의 한도는 그대로다.
    /// 기본은 끈다 — 끄면 계산은 Android 와 한 자리도 다르지 않다. BleFloorProvider 가 iOS 에서 켠다.
    var fastWalkCap: Bool = false

    /// robustLikelihood 를 켠 때 방향별 지도의 비중. [omniMapOnly] 면 0, 아니면 [GridHmmConstants.robustDirectionalBlend].
    var robustDirectionalBlend: Double { omniMapOnly ? 0.0 : GridHmmConstants.robustDirectionalBlend }

    func effectiveResidualCapDb() -> Double {
        residualCapDb.kCoerceIn(GridHmmConstants.minResidualCapDb, GridHmmConstants.maxResidualCapDb)
    }
}

/// 코드에서 바로 읽는 고정값.
enum GridHmmConstants {

    // ── 칸 · 반경 ──
    // 실제 칸 크기는 층마다 서버가 준다(radio-map 의 grid_size_m). 없으면 그 층은 좌표를 내지 않는다.
    // 아래 반경들은 칸 한 변이 baseGridSizeM 인 지도에서 맞춘 값이다. 칸이 그보다 크면 반경을 같은 비율로 늘리고,
    // 작으면 m 그대로 쓴다(CellGraph · PositionStabilizer 의 gridScale).

    /// 반경 값들을 맞춘 지도의 칸 한 변(m). 칸 크기를 정하는 값이 아니다.
    static let baseGridSizeM = 0.91

    /// 서 있을 때 확률이 번지는 이웃 범위(m). 0.91 m 칸에서 상하좌우와 대각선(1.29 m)은 넣고 두 칸 옆(1.82 m)은 빼는 거리.
    /// 칸이 1.2 m 면 1.78 m 로 늘어나 대각선(1.70 m)까지 들어간다.
    static let neighborRadiusM = 1.35

    /// 걸음으로 옮길 때 먼저 보는 범위(m). 계산을 줄이려는 것 — 걸은 거리 + 폭×3 이 이보다 크면 [farRadiusM] 안을 본다.
    static let nearRadiusM = 3.6

    /// 걸음이 [nearRadiusM] 를 넘을 때 보는 범위(m). 한 번(0.1초)에 옮기는 거리는 몇 걸음(~3 m)이고 퍼짐 폭은 0.55 m 이하라
    /// 이 밖의 칸은 무게가 0 이다(걸은 거리 + 폭×6 < 7 m). 예전엔 층 전체를 봐서 칸 수의 제곱만큼 시간·메모리가 들었다
    /// (2,000칸 13초 — 앱 응답 없음).
    static let farRadiusM = 10.0

    /// 위치를 고를 때 한 덩어리로 보는 반경(m). 칸마다 이 안의 확률을 더해 가장 큰 곳을 고른다.
    static let estimateRadiusM = 1.8

    /// 고른 칸 둘레에서 확률 상위 몇 칸을 가중 평균해 좌표로 쓰나.
    static let estimateTopK = 5

    /// 이보다 짧은 이동(m)은 안 움직인 것으로 본다.
    static let minDisplacementM = 0.05

    // ── 신호 반영 ──

    /// 기기 하나의 차이 상한(dB) 기본값과 허용 범위. 크게 틀린 기기 하나가 점수를 망치지 않게 한다.
    static let defaultResidualCapDb = 15.0
    static let minResidualCapDb = 6.0
    static let maxResidualCapDb = 20.0

    // ── 계속 어긋나는 기기 빼기(excludePersistentOutliers) ──

    /// 지금 자리의 지도 값과 이만큼(dB) 넘게 어긋나면 「어긋남」. 폰마다 다른 수신 감도는 기기들 차이의 가운데 값을 빼고 본다.
    static let outlierOffDb = 20.0
    /// 다른 기기가 이 안(dB)이면 「맞음」 — 지금 자리를 믿을 만한가의 근거.
    static let outlierAgreeDb = 8.0
    /// 「맞음」 기기가 이만큼은 있어야 어긋남을 센다(지금 자리가 틀렸을 수도 있으니).
    static let outlierMinAgreeing = 2
    /// 어긋남이 이만큼 이어져야(tick, 0.1초씩 → 3초) 뺀다.
    static let outlierTicks = 30

    /// 방향 찾기(HeadingAutoLock)가 쓰는 차이 상한(dB). 좌표 계산은 [defaultResidualCapDb] 를 쓴다 — 실측으로 맞출 때부터 둘이 달랐다.
    static let legacyRobustCapDb = 8.0

    /// robustLikelihood 를 켠 때 방향별 지도와 네 방향 평균을 반반 섞는다.
    static let robustDirectionalBlend = 0.5

    /// 흔들리는 기기는 기준 폭([GridHmmTuning.sigmaBleDb])을 √(폭² + (0.7 × 흔들림)²) 으로 넓혀 덜 믿는다. 넓혀도 12 dB 까지.
    static let spreadSigmaGain = 0.7
    static let maxEffSigmaBleDb = 12.0

    /// 들리던 기기가 안 들리면, 그 기기가 세게 들리던 칸의 점수를 (반영 세기 × 2.5) 만큼 깎는다.
    static let missingStrongPenalty = -2.5

    /// 센 기기 무게([GridHmmSettings.signalWeightExponent])의 기본값(0 = 끔)과 허용 범위.
    static let defaultSignalWeightExponent = 0.0
    static let minSignalWeightExponent = 0.0
    static let maxSignalWeightExponent = 2.0

    /// 기기가 이보다 적으면 한 대에 쏠릴 수 있어 센 기기 무게를 주지 않는다.
    static let signalWeightMinAnchors = 4

    /// 센 기기 무게를 줘도 한 기기의 무게는 0.4~2.5배 안에서만 바꾼다.
    static let signalWeightMinMult = 0.4
    static let signalWeightMaxMult = 2.5

    /// [GridHmmSettings.bleWalkScale] 기본값(1 = 그대로).
    static let defaultBleWalkScale = 1.0

    /// [GridHmmSettings.pathLossSmoothing] 기본값(false = 수집한 지도 값 그대로).
    static let defaultPathLossSmoothing = false

    // ── 위치 고르기 · 점 다듬기 ──

    /// 시작 직후 처음 4번 반영(약 0.4초)까지는 점을 다듬지 않고 바로 붙인다 — 틀린 첫 자리에서 천천히 기어오는 것을 막는다. PositionStabilizer 도 같이 쓴다.
    static let initSnapTicks = 4

    /// (iOS 만) 첫 자리를 잡은 뒤 이만큼 tick(약 3초)은 점을 바로 붙인다 — [GridHmmSettings.snapAfterStart] 가 쓴다.
    static let startSnapTicks = 27

    /// 먼 곳이 몇 배 이겨야 옮기나 — 서 있을 때 1.45배 · 움직일 때 1.30배. 몇 tick 연속이어야 하는지는 [GridHmmTuning.farJumpStreakStill].
    static let farJumpRatioStill = 1.45
    static let farJumpRatioMoving = 1.30

    /// 지금 자리 둘레 확률이 15% 아래면(아직 긴가민가) 먼 곳이 1.15배 · 1번만 이겨도 옮긴다 — 틀린 자리에 붙어 있지 않게.
    static let lowConfThreshold = 0.15

    /// 서 있을 때 이보다(m) 작은 차이로는 점을 움직이지 않는다 — 제자리에서 떨리지 않게.
    static let stillDeadbandM = 0.12

    // ── 희소 지도용. 방향 찾기(HeadingAutoLock)의 희소 지도 갈래에만 남아 있다. 희소 지도는 받지 않으므로 지금은 쓰이지 않는다. ──

    static let sparseOffsetPriorLambda = 0.25
    static let sparseMissingPenalty = -1.2
    static let sparseUnseenTier1Penalty = -0.95
}
