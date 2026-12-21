//
//  StepDetector.swift
//  가속도의 위아래 성분으로 걸음을 찾는다 — Android `StepDetector.kt` 를 숫자까지 그대로 옮겼다.
//
//  · 입력 단위는 Android 와 같다: 가속도 m/s²(중력 포함), 회전 행렬은 Android 규약(기기 → 세계 ENU, 행 우선 Float 9칸).
//    iOS 센서 값은 `PdrMath` 가 이 모양으로 바꿔 넣는다(`CoreMotionPdrTracker`).
//  · 약 50 Hz 로 들어온다고 본다(창 50칸 ≈ 1초, 움직임 창 25칸 ≈ 0.5초).
//  · 걷기 시작은 바로 믿지 않는다 — 비슷한 박자의 걸음 후보가 몇 개 모여야(또는 센 걸음 두 개) 한꺼번에 낸다.
//    한 번 걷기 시작하면(`walkHoldMs` 안) 걸음마다 바로 낸다.
//  · 순수 계산 — 센서·시계를 모른다. 시각(단조 시계 ms)은 부르는 쪽이 준다. 한 스레드에서만 부른다.
//

import Foundation

final class StepDetector {

    /// 찾은 걸음 하나.
    struct Step: Equatable {
        let timeMs: Int64
        /// 걸음 직전 1초 창의 가속도 크기 최댓값·최솟값(m/s²) — 보폭 계산에 쓴다.
        let swingMax: Double
        let swingMin: Double
        let mapHeadingDeg: Double
        let rawGyroDeg: Double
        /// 센 걸음인가(봉우리 ≥ `stepPeakMinMs2`). 아니면 약한 걸음.
        let strong: Bool

        init(timeMs: Int64, swingMax: Double, swingMin: Double, mapHeadingDeg: Double, rawGyroDeg: Double,
             strong: Bool = true) {
            self.timeMs = timeMs
            self.swingMax = swingMax
            self.swingMin = swingMin
            self.mapHeadingDeg = mapHeadingDeg
            self.rawGyroDeg = rawGyroDeg
            self.strong = strong
        }
    }

    // MARK: - 상수 (Android companion object 와 같은 값)

    static let stepHighMs2 = 0.36
    static let stepLowMs2 = 0.12
    static let stepPeakMinMs2 = 0.68
    static let stepPeakWeakMs2 = 0.45

    static let weakTroughMs2 = -0.30
    static let weakMinVertStdMs2 = 0.33

    static let stepTroughMs2 = -0.20
    static let minStepIntervalMs: Int64 = 350

    static let peakMinVertStdMs2 = 0.25

    static let maxYawRateDps = 90.0
    static let maxYawRateWalkingDps = 160.0

    static let sparseEntryRhythmSteps = 3
    static let sparseEntryMaxYawRateDps = 120.0

    static let yawWindowMs: Int64 = 300
    static let yawMinSpanMs: Int64 = 120

    static let chainMinMs: Int64 = 350
    static let chainMaxMs: Int64 = 1_400
    static let candidateExpireMs: Int64 = 1_550

    static let weakChainMinMs: Int64 = 360
    static let weakChainRhythmTol = 0.30
    static let strideRhythmTol = 0.25

    static let entryMaxPeakMs2 = 2.6

    /// 마지막 걸음 뒤 이만큼은 걷는 중으로 본다 — 엔진의 정지 판정과 같은 값(`MotionTiming.walkHoldMs`).
    static let walkHoldMs: Int64 = MotionTiming.walkHoldMs

    static let motionVertStdMs2 = 0.42
    static let motionSustainMs: Int64 = 1_200
    static let motionHoldMs: Int64 = 1_000

    private static let window = 50
    private static let motionWindow = 25
    private static let gravity = 9.80665

    /// 넓은 매장(기기가 듬성듬성한 곳)용 — 센 걸음 두 개면 바로 걷기로 보고, 박자 확인도 3걸음으로 줄인다.
    static func forSparseLargeStore() -> StepDetector {
        StepDetector(
            strongPairEntry: true,
            entryRhythmSteps: sparseEntryRhythmSteps,
            entryMaxYawRateDps: sparseEntryMaxYawRateDps
        )
    }

    // MARK: - 설정

    private let weakSteps: Bool
    private let strongPairEntry: Bool
    private let entryRhythmSteps: Int
    private let entryMaxPeakMs2: Double
    private let entryMinIntervalMs: Int64
    private let entryAcceptBuffered: Bool
    private let chainMaxMs: Int64
    private let candidateExpireMs: Int64
    private let walkHoldMs: Int64
    private let entryStrideRhythmTol: Double
    private let entryMaxYawRateDps: Double

    init(
        weakSteps: Bool = true,
        strongPairEntry: Bool = false,
        entryRhythmSteps: Int = 4,
        entryMaxPeakMs2: Double = StepDetector.entryMaxPeakMs2,
        entryMinIntervalMs: Int64 = StepDetector.weakChainMinMs,
        entryAcceptBuffered: Bool = true,
        chainMaxMs: Int64 = StepDetector.chainMaxMs,
        candidateExpireMs: Int64 = StepDetector.candidateExpireMs,
        walkHoldMs: Int64 = StepDetector.walkHoldMs,
        entryStrideRhythmTol: Double = StepDetector.strideRhythmTol,
        entryMaxYawRateDps: Double = StepDetector.maxYawRateDps
    ) {
        self.weakSteps = weakSteps
        self.strongPairEntry = strongPairEntry
        self.entryRhythmSteps = entryRhythmSteps
        self.entryMaxPeakMs2 = entryMaxPeakMs2
        self.entryMinIntervalMs = entryMinIntervalMs
        self.entryAcceptBuffered = entryAcceptBuffered
        self.chainMaxMs = chainMaxMs
        self.candidateExpireMs = candidateExpireMs
        self.walkHoldMs = walkHoldMs
        self.entryStrideRhythmTol = entryStrideRhythmTol
        self.entryMaxYawRateDps = entryMaxYawRateDps
    }

    // MARK: - 상태

    private var magWin = [Double](repeating: 0, count: StepDetector.window)
    private var vertWin = [Double](repeating: 0, count: StepDetector.window)
    private var winCount = 0
    private var winIdx = 0

    private var gravityBaseline = StepDetector.gravity
    private var smoothVert = 0.0
    private var aboveHigh = false
    private var peakVert = 0.0
    private var seenTrough = false

    private var troughMin = 0.0
    private var peakYawMax = 0.0

    private var lastYawDeg = Double.nan
    private var turnAngleDeg = 0.0
    private var turnSamples: [(tMs: Int64, deg: Double)] = []
    private var prevR = [Float](repeating: 0, count: 9)
    private var hasPrevR = false

    private var candidates: [Step] = []
    private var lastPeakMs: Int64 = 0
    private var vertAboveSinceMs: Int64 = 0
    private var lastMotionMs: Int64 = 0

    /// 마지막으로 받아들인 걸음 시각. 아직 없으면 0.
    private(set) var lastAcceptedStepMs: Int64 = 0

    /// 최근 1초 가속도 크기의 표준편차(m/s²).
    private(set) var accelStd = 0.0

    /// 최근 1초 위아래 가속도(중력 뺀 값)의 표준편차(m/s²).
    private(set) var verticalStd = 0.0

    /// 최근 0.3초 동안 돈 각속도(°/s).
    private(set) var yawRateDps = 0.0

    /// 지금까지 돈 각도 합(°).
    var turnAngleTotalDeg: Double { turnAngleDeg }

    private(set) var lastVertical = 0.0
    private(set) var lastMagnitude = 0.0

    private(set) var weakStepsAccepted = 0

    private(set) var stepsAccepted = 0

    /// 박자가 안 맞거나 너무 세서 버린 걸음 후보 수.
    private(set) var candidatesDropped = 0

    /// 너무 빨리 돌고 있어서 버린 걸음 수.
    private(set) var yawRejected = 0

    func reset() {
        winCount = 0
        winIdx = 0
        gravityBaseline = Self.gravity
        smoothVert = 0.0
        aboveHigh = false
        peakVert = 0.0
        seenTrough = false
        troughMin = 0.0
        peakYawMax = 0.0
        lastYawDeg = Double.nan
        turnAngleDeg = 0.0
        turnSamples.removeAll()
        hasPrevR = false
        candidates.removeAll()
        lastPeakMs = 0
        vertAboveSinceMs = 0
        lastMotionMs = 0
        lastAcceptedStepMs = 0
        accelStd = 0.0
        verticalStd = 0.0
        yawRateDps = 0.0
        stepsAccepted = 0
        weakStepsAccepted = 0
        candidatesDropped = 0
        yawRejected = 0
    }

    // MARK: - 회전 입력

    /// 방향 각(°)으로 돈 양을 쌓는다.
    func onYaw(tMs: Int64, yawDeg: Double) {
        if yawDeg.isNaN { return }
        if !lastYawDeg.isNaN { turnAngleDeg += PdrMath.norm180(yawDeg - lastYawDeg) }
        lastYawDeg = yawDeg
        pushTurn(tMs)
    }

    /// 회전 행렬(Android 규약)로 돈 양을 쌓는다 — 직전 행렬과의 수평 회전각.
    func onRotation(tMs: Int64, r: [Float]) {
        if r.count < 9 { return }
        if hasPrevR {
            let c: Float = r[0] * prevR[0] + r[1] * prevR[1] + r[2] * prevR[2]
            let sn: Float = r[3] * prevR[0] + r[4] * prevR[1] + r[5] * prevR[2]
            turnAngleDeg += PdrMath.toDegrees(atan2(Double(sn), Double(c)))
        }
        for i in 0..<9 { prevR[i] = r[i] }
        hasPrevR = true
        pushTurn(tMs)
    }

    /// 돈 각도 합을 바깥에서 그대로 준다.
    func onTurnAngle(tMs: Int64, totalDeg: Double) {
        turnAngleDeg = totalDeg
        pushTurn(tMs)
    }

    private func pushTurn(_ tMs: Int64) {
        if turnSamples.isEmpty || tMs >= turnSamples[turnSamples.count - 1].tMs {
            turnSamples.append((tMs: tMs, deg: turnAngleDeg))
        }
        while turnSamples.count > 1 && tMs - turnSamples[0].tMs > Self.yawWindowMs { turnSamples.removeFirst() }
        let first = turnSamples[0]
        let spanMs = tMs - first.tMs
        yawRateDps = spanMs >= Self.yawMinSpanMs ? abs(turnAngleDeg - first.deg) / (Double(spanMs) / 1000.0) : 0.0
    }

    // MARK: - 걸음

    /// 흔들리고 있는가(위아래 흔들림이 이어지거나, 걸음이 끊긴 지 `walkHoldMs` 안).
    func isMoving(nowMs: Int64) -> Bool {
        (lastMotionMs > 0 && nowMs - lastMotionMs <= Self.motionHoldMs) ||
            (lastAcceptedStepMs > 0 && nowMs - lastAcceptedStepMs < walkHoldMs)
    }

    /// 가속도 한 샘플(Android 단위·기기 좌표). 회전 행렬이 있으면 위쪽 성분을, 없으면 크기를 쓴다.
    /// - Returns: 이번에 받아들인 걸음들(대개 비었고, 걷기 시작이 확인되면 모아 둔 후보까지 한꺼번에).
    func onAccel(
        tMs: Int64,
        ax: Double,
        ay: Double,
        az: Double,
        r: [Float]?,
        mapHeadingDeg: Double,
        rawGyroDeg: Double
    ) -> [Step] {
        let magnitude = (ax * ax + ay * ay + az * az).squareRoot()

        let vertical: Double
        if let r, r.count >= 9 {
            vertical = Double(r[6]) * ax + Double(r[7]) * ay + Double(r[8]) * az
        } else {
            vertical = magnitude
        }
        return onVertical(tMs: tMs, vertical: vertical, magnitude: magnitude,
                          mapHeadingDeg: mapHeadingDeg, rawGyroDeg: rawGyroDeg)
    }

    func onVertical(
        tMs: Int64,
        vertical: Double,
        magnitude: Double,
        mapHeadingDeg: Double,
        rawGyroDeg: Double
    ) -> [Step] {
        let window = Self.window
        let motionWindow = Self.motionWindow

        lastVertical = vertical
        lastMagnitude = magnitude
        gravityBaseline = 0.98 * gravityBaseline + 0.02 * vertical
        let linVert = vertical - gravityBaseline

        magWin[winIdx] = magnitude
        vertWin[winIdx] = linVert
        winIdx = (winIdx + 1) % window
        if winCount < window { winCount += 1 }
        var mMean = 0.0
        var vMean = 0.0
        var winMin = Double.greatestFiniteMagnitude
        var winMax = -Double.greatestFiniteMagnitude
        for i in 0..<winCount {
            let m = magWin[i]
            mMean += m
            vMean += vertWin[i]
            if m < winMin { winMin = m }
            if m > winMax { winMax = m }
        }
        mMean /= Double(winCount)
        vMean /= Double(winCount)
        var mVar = 0.0
        var vVar = 0.0
        for i in 0..<winCount {
            let dm = magWin[i] - mMean
            let dv = vertWin[i] - vMean
            mVar += dm * dm
            vVar += dv * dv
        }
        accelStd = (mVar / Double(winCount)).squareRoot()
        verticalStd = (vVar / Double(winCount)).squareRoot()

        // 짧은 창(0.5초)의 위아래 흔들림이 1.2초 넘게 이어지면 「움직이는 중」.
        let shortN = min(winCount, motionWindow)
        var sMean = 0.0
        for k in 1...shortN { sMean += vertWin[(winIdx - k + window) % window] }
        sMean /= Double(shortN)
        var sVar = 0.0
        for k in 1...shortN {
            let d = vertWin[(winIdx - k + window) % window] - sMean
            sVar += d * d
        }
        let shortVertStd = (sVar / Double(shortN)).squareRoot()
        if shortN >= motionWindow && shortVertStd >= Self.motionVertStdMs2 {
            if vertAboveSinceMs == 0 { vertAboveSinceMs = tMs }
            if tMs - vertAboveSinceMs >= Self.motionSustainMs { lastMotionMs = tMs }
        } else {
            vertAboveSinceMs = 0
        }

        if let last = candidates.last, tMs - last.timeMs > candidateExpireMs {
            candidatesDropped += candidates.count
            candidates.removeAll()
        }

        // 봉우리 찾기: 위로 넘었다가(stepHigh) 다시 내려오면(stepLow) 봉우리 하나.
        smoothVert = 0.6 * smoothVert + 0.4 * linVert
        if smoothVert < Self.stepTroughMs2 { seenTrough = true }
        if smoothVert < troughMin { troughMin = smoothVert }
        if !aboveHigh {
            if smoothVert > Self.stepHighMs2 {
                aboveHigh = true
                peakVert = smoothVert
                peakYawMax = yawRateDps
            }
            return []
        }
        if smoothVert > peakVert { peakVert = smoothVert }
        if yawRateDps > peakYawMax { peakYawMax = yawRateDps }
        if smoothVert >= Self.stepLowMs2 { return [] }

        aboveHigh = false
        let strong = peakVert >= Self.stepPeakMinMs2
        let trough = troughMin
        let validShape: Bool
        if strong {
            validShape = seenTrough && verticalStd >= Self.peakMinVertStdMs2
        } else {
            validShape = weakSteps && peakVert >= Self.stepPeakWeakMs2 && trough <= Self.weakTroughMs2 &&
                verticalStd >= Self.weakMinVertStdMs2
        }
        if !validShape || tMs - lastPeakMs < Self.minStepIntervalMs { return [] }
        seenTrough = false
        troughMin = 0.0

        let isWalkingChain = lastAcceptedStepMs > 0 && tMs - lastAcceptedStepMs < walkHoldMs
        let yawLimit = isWalkingChain ? Self.maxYawRateWalkingDps : entryMaxYawRateDps
        if peakYawMax > yawLimit {
            yawRejected += 1
            return []
        }
        lastPeakMs = tMs
        let step = Step(timeMs: tMs, swingMax: winMax, swingMin: winMin, mapHeadingDeg: mapHeadingDeg,
                        rawGyroDeg: rawGyroDeg, strong: strong)

        if isWalkingChain {
            accept(step)
            return [step]
        }

        // 여기부터 걷기 시작 확인 — 후보를 모은다.
        if peakVert > entryMaxPeakMs2 {
            candidatesDropped += candidates.count + 1
            candidates.removeAll()
            return []
        }

        if let last = candidates.last, tMs - last.timeMs > chainMaxMs {
            candidatesDropped += candidates.count
            candidates.removeAll()
        }
        candidates.append(step)
        let n = candidates.count

        if strongPairEntry && n >= 2 {
            let a = candidates[n - 2]
            let gap = tMs - a.timeMs
            if a.strong && strong && gap >= Self.chainMinMs && gap <= chainMaxMs {
                candidatesDropped += n - 2
                candidates.removeAll()
                accept(a)
                accept(step)
                return [a, step]
            }
        }

        let k = max(entryRhythmSteps, 2)
        if n >= k {
            let seq = Array(candidates.suffix(k))
            var gaps: [Int64] = []
            for i in 0..<(seq.count - 1) { gaps.append(seq[i + 1].timeMs - seq[i].timeMs) }
            // k ≥ 2 라 gaps 는 늘 하나 이상이다 — 그래도 강제로 꺼내지 않는다.
            guard let gapMax = gaps.max(), let gapMin = gaps.min() else { return [] }
            let longest = Double(gapMax)
            let singleRhythmOk = Double(gapMax - gapMin) <= Self.weakChainRhythmTol * longest
            var strideRhythmOk = false
            if !singleRhythmOk && entryStrideRhythmTol > 0.0 && gaps.count >= 3 {
                var strides: [Int64] = []
                for i in 0..<(gaps.count - 1) { strides.append(gaps[i] + gaps[i + 1]) }
                if let strideMax = strides.max(), let strideMin = strides.min() {
                    strideRhythmOk = Double(strideMax - strideMin) <= entryStrideRhythmTol * Double(strideMax)
                }
            }
            if gaps.allSatisfy({ $0 >= entryMinIntervalMs && $0 <= chainMaxMs }) && (singleRhythmOk || strideRhythmOk) {
                let accepted = entryAcceptBuffered ? candidates : seq
                candidatesDropped += n - accepted.count
                candidates.removeAll()
                for c in accepted { accept(c) }
                return accepted
            }
        }
        let keep = entryAcceptBuffered ? max(k, 8) : k
        while candidates.count > keep {
            candidates.removeFirst()
            candidatesDropped += 1
        }
        return []
    }

    private func accept(_ s: Step) {
        stepsAccepted += 1
        if !s.strong { weakStepsAccepted += 1 }
        lastAcceptedStepMs = s.timeMs
    }
}
