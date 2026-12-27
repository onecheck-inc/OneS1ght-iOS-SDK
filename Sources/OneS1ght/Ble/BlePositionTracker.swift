//
//  BlePositionTracker.swift
//  한 층의 전파지도와 지금 들리는 등록 기기 세기로 좌표를 계산한다 — Android `BlePositionTracker.kt` 와 같다.
//
//  · 들어오는 것: 등록 기기 광고의 세기([onPacket]), 폰의 움직임([MotionSource]).
//  · 나가는 것: [tick] 한 번에 도면 좌표 하나(아직 자리를 못 잡았으면 nil).
//  · 한 바퀴의 순서: 걸음 모으기 → 기기별 세기 정리 → (방향을 아직 모르면) 걸으면서 방향 찾기 →
//    칸별 확률 갱신([GridHmmEngine]) → 멈춤·흔들림 다듬기([PositionStabilizer]).
//  · 시각은 전부 단조 시계(ms, `BleClock`)다. 스캔이 준 수신 시각도 같은 시계다.
//  · 뺀 기기([exclude] — 이름 겹침 · 계속 어긋남)는 그 세션 동안 계산에 넣지 않는다(들림·안 들림 둘 다).
//  · (iOS 만) 계속 어긋나는 기기 찾기 — `GridHmmSettings.excludePersistentOutliers`. 바로 앞 tick 이 고른 칸의 지도 값과
//    기기마다 들린 세기를 견줘, 한 기기만 [outlierOffDb] 넘게 어긋나고 다른 기기 둘 이상은 [outlierAgreeDb] 안으로 맞는 일이
//    [outlierTicks](3초) 이어지면 그 기기를 뺀다. 계산 안(칸 점수) 대신 여기서 보는 까닭: 칸 점수는 이미 기기 하나의 차이에
//    상한을 둬 한 번 튀는 것은 견딘다. 여기는 「누가 계속 틀리는가」를 세는 자리라 엔진을 건드리지 않고, 끄면 계산이
//    Android 와 한 자리도 다르지 않다.
//  · (iOS 만) 켠 직후 바로 붙이기 — `GridHmmSettings.snapAfterStart`. 첫 자리를 잡은 뒤 약 3초 동안은 점을 천천히 옮기거나
//    멈춰 고정하지 않고 고른 자리에 바로 붙인다(PositionPicker · PositionStabilizer). 켠 직후 틀린 첫 자리에서 기어오는
//    시간을 줄인다. 끄면 계산이 Android 와 한 자리도 다르지 않다.
//  · (iOS 만) 네 방향 평균 지도만 쓰기 — `GridHmmSettings.omniMapOnly`. 방향별 지도를 섞지 않는다(좌표 계산 · 방향 찾기).
//    끄면 계산이 Android 와 한 자리도 다르지 않다.
//  · (iOS 만) 걷는 동안 점의 속도 한도 올리기 — `GridHmmSettings.fastWalkCap`. 빠르게 걸을 때 점이 뒤처지는 것을 줄인다
//    (PositionStabilizer). 끄면 계산이 Android 와 한 자리도 다르지 않다.
//  · (iOS 만) 걷는 동안에도 나침반으로 방향 다시 맞추기는 여기가 아니라 움직임 쪽에 있다 —
//    `CoreMotionPdrTracker(compassWhileWalking:)`.
//  · 한 스레드에서만 부른다. 만들기(칸 그래프·다듬기 표)는 칸 수에 따라 오래 걸리니 메인 스레드 밖에서 하고,
//    만든 뒤에는 한 스레드(메인)에서만 쓴다.
//

import Foundation

final class BlePositionTracker {

    /// 도면 좌표(m).
    struct Fix: Equatable {
        let x: Double
        let y: Double
    }

    /// 계산 주기.
    static let tickMs: Int64 = 100

    /// 들렸던 기기가 이만큼 안 들리면 「안 들림」으로 친다.
    static let strongMissingMs: Int64 = 5_500

    private static let headingConfirmHits = 2

    /// 이 범위 밖의 세기는 「모름」이거나 칩이 낸 이상값이다.
    private static let rssiMin = -120
    private static let rssiMax = -1

    private let map: BleRadioMap
    private let motion: MotionSource
    private let index: RadioMapIndex

    private let settings = GridHmmSettings()
    private let engine: GridHmmEngine
    private let stabilizer: PositionStabilizer
    private let autoLock: HeadingAutoLock
    private let aligner = HeadingAligner()

    /// 기기별 최근 세기.
    private let windows: [RssiWindow]

    /// 갑자기 튀어 오른 세기를 잠깐 붙잡아 두었다가, 계속 높을 때만 창에 넣는다.
    private let guardFilter: BleCoexGuard

    private var stationarySinceMs: Int64 = 0

    /// 계산에서 뺀 기기(계산 안의 번호).
    private var excluded = Set<Int>()
    /// 기기마다 어긋남이 이어진 tick 수.
    private var outlierStreak: [Int]
    /// 아직 꺼내 가지 않은, 이 계산기가 스스로 뺀 기기([drainOutliers]).
    private var newOutliers: [Int] = []
    /// 바로 앞 tick 이 고른 칸(순번). 아직 없으면 -1.
    private var lastPeak = -1

    /// 계산에 쓰는 기기의 광고가 마지막으로 들어온 시각. 아직 없으면 0.
    private(set) var lastPacketMs: Int64 = 0

    /// - Parameters:
    ///   - excludeOutliers: 계속 어긋나는 기기를 스스로 뺄지(`GridHmmSettings.excludePersistentOutliers`). 기본은 끈다.
    ///   - snapAfterStart: 첫 자리를 잡은 뒤 약 3초 동안 점을 바로 붙일지(`GridHmmSettings.snapAfterStart`). 기본은 끈다.
    ///   - omniMapOnly: 네 방향 평균 지도만 쓸지(`GridHmmSettings.omniMapOnly`). 기본은 끈다.
    ///   - fastWalkCap: 걷는 동안 점의 속도 한도를 올릴지(`GridHmmSettings.fastWalkCap`). 기본은 끈다.
    init(
        map: BleRadioMap,
        motion: MotionSource,
        excludeOutliers: Bool = false,
        snapAfterStart: Bool = false,
        omniMapOnly: Bool = false,
        fastWalkCap: Bool = false
    ) {
        self.map = map
        self.motion = motion
        let index = map.index
        self.index = index
        settings.excludePersistentOutliers = excludeOutliers
        settings.snapAfterStart = snapAfterStart
        settings.omniMapOnly = omniMapOnly
        settings.fastWalkCap = fastWalkCap
        outlierStreak = [Int](repeating: 0, count: index.anchorCount)
        engine = GridHmmEngine(index: index, settings: settings)
        stabilizer = PositionStabilizer(index: index, snapAfterStart: snapAfterStart, fastWalkCap: fastWalkCap)
        autoLock = HeadingAutoLock(engine: engine)
        let windows = (0..<index.anchorCount).map { _ in RssiWindow() }
        self.windows = windows
        // 창 배열(참조)만 붙잡는다 — 계산기 자신을 붙잡으면 서로 놓지 못한다.
        guardFilter = BleCoexGuard(anchorCount: index.anchorCount, deviceOf: BleCoexGuard.deviceGroups(index)) { ai, t, r in
            windows[ai].add(t, r)
        }
    }

    func start() {
        engine.reset()
        stabilizer.reset()
        autoLock.reset()
        aligner.reset()
        stationarySinceMs = 0
        lastPacketMs = 0
        lastPeak = -1
        for i in outlierStreak.indices { outlierStreak[i] = 0 }
        motion.start(compassOffsetDeg: map.compassDeg, sparseFastEntry: false)
    }

    func stop() {
        motion.stop()
    }

    /// 이 기기를 계산에서 뺀다(계산 안의 번호 — [BleRadioMap.anchorIndex]). 없는 번호면 아무 일도 하지 않는다.
    func exclude(anchorIndex: Int) {
        guard anchorIndex >= 0 && anchorIndex < windows.count else { return }
        excluded.insert(anchorIndex)
    }

    /// 계속 어긋나서 이 계산기가 스스로 뺀 기기 — 꺼내 가면 비운다.
    func drainOutliers() -> [Int] {
        defer { newOutliers.removeAll() }
        return newOutliers
    }

    /// - Parameters:
    ///   - anchorIndex: [BleRadioMap.anchorIndex] 가 준 번호.
    ///   - atMs: 스캔이 준 수신 시각.
    ///   - nowMs: 지금.
    func onPacket(anchorIndex: Int, atMs: Int64, rssi: Int, nowMs: Int64) {
        if rssi < BlePositionTracker.rssiMin || rssi > BlePositionTracker.rssiMax
            || anchorIndex < 0 || anchorIndex >= windows.count || excluded.contains(anchorIndex) { return }
        lastPacketMs = nowMs
        guardFilter.onPacket(anchorIndex, atMs, rssi)
    }

    /// [tickMs] 마다 부른다.
    func tick(nowMs: Int64) -> Fix? {
        guardFilter.flush(nowMs)

        let steps = motion.drainSteps()
        var dx = 0.0
        var dy = 0.0
        var rawDx = 0.0
        var rawDy = 0.0
        var stepLen = 0.0
        for s in steps {
            let rad = KMath.toRadians(s.mapHeadingDeg)
            dx += s.lengthM * sin(rad)
            dy += s.lengthM * cos(rad)
            let rawRad = KMath.toRadians(s.rawGyroDeg)
            rawDx += s.lengthM * sin(rawRad)
            rawDy += s.lengthM * cos(rawRad)
            stepLen += s.lengthM
        }
        let moving = motion.isMoving(nowMs: nowMs)
        let stationary = !moving
        var heading = motion.mapHeadingDeg
        var confirmed = motion.headingConfirmed
        if stationary {
            if stationarySinceMs == 0 { stationarySinceMs = nowMs }
        } else {
            stationarySinceMs = 0
        }

        // Android 는 HashMap 에 담아 돈다 — 그 도는 순서 그대로 둔다(합의 끝자리가 같게).
        var bleKeys: [Int] = []
        var bleValues: [Int: Double] = [:]
        var spread: [Int: Double] = [:]
        var missing: [Int] = []
        for a in index.anchors where !excluded.contains(a.index) {
            let w = windows[a.index]
            if let v = w.estimate(nowMs, stationary: stationary, stationarySinceMs: stationarySinceMs) {
                if bleValues.updateValue(v, forKey: a.index) == nil { bleKeys.append(a.index) }
            }
            spread[a.index] = w.spread(nowMs)
            // 한 번은 들렸는데 한동안 안 들린다 — 그 기기가 세게 들리던 칸에 있을 가능성을 낮춘다.
            if w.lastSeenMs > 0 && nowMs - w.lastSeenMs >= BlePositionTracker.strongMissingMs { missing.append(a.index) }
        }
        if settings.excludePersistentOutliers { countOutliers(bleValues) }
        // iterationOrder 는 bleKeys 를 다시 놓을 뿐이라 값은 늘 있다 — 그래도 강제로 꺼내지 않는다.
        let ble = JavaHashMapOrder.iterationOrder(intKeysInsertedInOrder: bleKeys).compactMap { k in
            bleValues[k].map { (anchor: k, dbm: $0) }
        }
        let obs = Observation(ble: ble, missingStrongBle: missing, bleSpread: spread)

        // 도면 기준 방향을 아직 모르면(나침반으로 못 맞췄다) 걸음과 세기 변화로 찾는다.
        if !confirmed && motion.hasHeading {
            let lock = autoLock.tick(
                rawDx: rawDx, rawDy: rawDy, stepLenThisTick: stepLen, rawGyroDeg: motion.gyroHeadingDeg,
                isStationary: stationary, obs: obs, settings: settings
            )
            if let lock {
                motion.confirmHeadingAuto(newOffsetDeg: lock.offsetDeg)
                engine.adoptBelief(lock.spatialBelief)
                aligner.reset()
                confirmed = true
                heading = motion.mapHeadingDeg
                // 방금 모은 걸음도 새로 정한 방향으로 다시 계산한다.
                dx = 0.0
                dy = 0.0
                for s in steps {
                    let rad = KMath.toRadians(RadioMapIndex.norm360(s.rawGyroDeg + lock.offsetDeg))
                    dx += s.lengthM * sin(rad)
                    dy += s.lengthM * cos(rad)
                }
            }
        }

        let lastStepMs = motion.lastStepMs
        let state: MotionState
        if !moving {
            state = .stationary
        } else if lastStepMs > 0 && nowMs - lastStepMs < MotionTiming.stationaryAfterMs {
            state = .walking
        } else {
            state = .moving
        }
        let engineEst = engine.tick(dispX: dx, dispY: dy, motion: state, headingDeg: heading, headingConfirmed: confirmed, obs: obs)
        let est = stabilizer.apply(engineEst, belief: engine.probabilities(), motion: state)

        // 곧게 걸으면 좌표가 움직인 방향으로 도면 기준 방향을 맞춘다 — 방향을 아직 못 믿을 때만.
        let correction = confirmed ? 0.0 : aligner.update(
            pdrX: motion.pdrX, pdrY: motion.pdrY, stepLengthThisTick: stepLen, estX: est.x, estY: est.y,
            isStationary: stationary, headingConfirmed: false
        )
        if correction != 0.0 {
            motion.applyHeadingCorrection(correction)
            if aligner.confirmHits >= BlePositionTracker.headingConfirmHits { motion.confirmHeadingByTrajectory() }
        }

        lastPeak = est.initialized ? est.peakIndex : -1
        return est.initialized ? Fix(x: est.x + map.offsetX, y: est.y + map.offsetY) : nil
    }

    /// 바로 앞 tick 이 고른 칸의 지도 값과 지금 세기를 기기마다 견줘, 계속 혼자 크게 어긋나는 기기를 뺀다(파일 머리말).
    private func countOutliers(_ values: [Int: Double]) {
        let a = index.anchorCount
        guard lastPeak >= 0, lastPeak < index.cellCount, values.count >= GridHmmConstants.outlierMinAgreeing + 1 else {
            for i in outlierStreak.indices { outlierStreak[i] = 0 }
            return
        }
        let ref = settings.pathLossSmoothing ? index.omniPathLossFilled : index.omniFilled
        var residual: [Int: Double] = [:]
        for (ai, dbm) in values { residual[ai] = dbm - Double(ref[lastPeak * a + ai]) }
        // 폰마다 다른 수신 감도는 모든 기기에 같이 실린다 — 가운데 값을 빼고 본다(칸 점수가 기기 간 차이로 비교하는 것과 같다).
        let sorted = residual.values.sorted()
        let mid = sorted.count / 2
        let center = sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
        for ai in 0..<a where !excluded.contains(ai) {
            guard let r = residual[ai], abs(r - center) > GridHmmConstants.outlierOffDb else {
                outlierStreak[ai] = 0
                continue
            }
            let agreeing = residual.reduce(0) { n, e in
                n + (e.key != ai && abs(e.value - center) <= GridHmmConstants.outlierAgreeDb ? 1 : 0)
            }
            guard agreeing >= GridHmmConstants.outlierMinAgreeing else {
                outlierStreak[ai] = 0
                continue
            }
            outlierStreak[ai] += 1
            if outlierStreak[ai] >= GridHmmConstants.outlierTicks {
                excluded.insert(ai)
                newOutliers.append(ai)
                outlierStreak[ai] = 0
            }
        }
    }
}
