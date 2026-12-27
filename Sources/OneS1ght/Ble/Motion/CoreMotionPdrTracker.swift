//
//  CoreMotionPdrTracker.swift
//  폰의 움직임(걸음·방향)을 CoreMotion 으로 읽어 좌표 계산에 준다 — Android `GyroPdrTracker.kt` 의 iOS 판.
//
//  · 센서 대응(Android → iOS):
//    - 게임 회전 벡터(자이로+가속도, 자력계 없음, 기준 북 임의) → 기기 움직임 `.xArbitraryZVertical`, 50 Hz.
//      `.xArbitraryCorrectedZVertical` 은 자력계로 방향을 고치므로 쓰지 않는다 — 매장 안 철제 선반·전기 설비가
//      자력계를 흔들어도 자이로 방향은 흔들리지 않게 하려는 Android 설계를 그대로 따른다.
//    - 회전 벡터(자력계 북 기준) → 기기 움직임 `.xMagneticNorthZVertical`, 약 15 Hz(Android SENSOR_DELAY_UI 66,667 µs).
//      Android 도 자북 기준이다(진북 아님). 나침반 맞춤(`CompassNorthSeed`)과 진단 값(`magneticHeadingDeg`)에만 쓴다.
//    - 가속도계(중력 포함, m/s²) → 게임 쪽 기기 움직임의 `gravity + userAcceleration`(g) 에 −9.80665 를 곱한 값.
//      같은 샘플의 회전 행렬과 시각이 같다(Android 는 센서가 따로라 시각이 조금씩 어긋난다).
//    - 걸음 감지 센서 → 쓰지 않는다. Android 도 그 수(`hwStepCount`)를 세기만 하고 계산에는 안 쓰며,
//      권한이 없으면 아예 안 켠다. iOS 에서 켜려면 `CMPedometer` + 호스트 앱 Info.plist `NSMotionUsageDescription`
//      (동작·피트니스 권한 창)이 필요해 Android 의 「권한 없음」 경로를 그대로 탄다: `hasHardwareStepDetector` = false.
//  · 기준 좌표계가 둘이라 `CMMotionManager` 도 둘이다 — 한 매니저는 기준 좌표계 하나로만 기기 움직임을 낸다.
//    자북 기준 하나로 둘 다 계산하면 자이로 방향까지 자력계에 끌려가 Android 와 달라진다.
//  · 센서 시각: `CMLogItem.timestamp`(부팅 뒤 초, `systemUptime` 과 같은 기준) → `BleClock.ms(fromUptime:)`.
//    Android 는 센서 시계가 기기마다 달라 최소 지연으로 맞추지만, iOS 는 같은 시계라 그대로 쓴다.
//  · 회전 행렬·가속도는 `PdrMath` 가 Android 규약으로 바꿔 `StepDetector`·`CompassNorthSeed` 에 넣는다 —
//    같은 입력이면 Android 와 같은 걸음·같은 방향이 나온다.
//  · 스레드: CoreMotion 값은 메인 큐로 받는다. 엔진도 메인에서 부른다 — Android 의 @Synchronized·@Volatile 자리.
//  · 센서 값이 들어오는 입구(`onGameRotation`·`onMagRotation`·`onAccelerometer`)는 CoreMotion 을 모른다 —
//    맥 테스트가 같은 입구로 값을 넣는다. CoreMotion 코드는 iOS 에서만 컴파일한다.
//  · (iOS 만) 걷는 동안에도 나침반으로 방향 다시 맞추기 — `compassWhileWalking`. 켠 자리의 3초 값만 믿지 않는다:
//    그 자리에서 나침반이 틀어져 있으면 도면 기준 각이 끝까지 그만큼 어긋난다. 나침반이 틀어지는 정도는 자리마다
//    달라서, 걸으며 지나온 여러 자리의 값을 평균 내면 한 자리 값보다 덜 틀린다. 그래서 걸음마다 그 걸음 동안의
//    「자력계 기준 − 자이로 기준」(`CompassNorthSeed.frameYawDeg`) 평균 쪽으로 도면 기준 각을 조금씩 옮긴다.
//    서 있는 동안의 값은 쓰지 않는다(한 자리 값만 쌓인다). 나침반(켠 뒤 3초)으로 방향을 정한 때에만 하고,
//    걸으면서 찾았거나 손으로 맞춘 방향은 건드리지 않는다. 끄면(기본) 계산이 Android 와 한 자리도 다르지 않다.
//

import Foundation
#if canImport(CoreMotion) && os(iOS)
import CoreMotion
#endif

final class CoreMotionPdrTracker: MotionSource {

    // MARK: - 상수 (Android companion object 와 같은 값)

    static let weinbergK = 0.38
    static let minAccelSwing = 0.1
    static let minStepM = 0.35
    static let maxStepM = 0.75

    static let defaultStrideScale = 1.0
    static let minStrideScale = 0.5
    static let maxStrideScale = 1.5

    static let stationaryAfterMs: Int64 = MotionTiming.stationaryAfterMs

    /// (compassWhileWalking) 걸음 하나가 도면 기준 각을 나침반 쪽으로 옮기는 몫을 정하는 거리(m) —
    /// 이만큼 걸으면 남은 차이의 약 63% 를 옮긴다.
    static let compassFollowDistM = 40.0
    /// (compassWhileWalking) 켠 자리 3초 값의 무게(걸음 수로 친 값). 걷기 시작한 직후에는
    /// 「켠 자리 값 + 그동안의 걸음」 평균으로 맞추고, 그 몫이 `compassFollowDistM` 의 몫보다 작아지면 그쪽을 쓴다.
    static let compassSeedSteps = 5.0

    /// Android SENSOR_DELAY_GAME(20,000 µs) — 게임 회전·가속도.
    static let gameIntervalS: TimeInterval = 0.020
    /// Android SENSOR_DELAY_UI(66,667 µs) — 자북 기준 회전.
    static let uiIntervalS: TimeInterval = 0.066667

    /// (compassWhileWalking) 걸음 하나가 남은 방향 차이 가운데 옮기는 몫(0~1).
    /// 처음에는 평균의 몫(1 / (켠 자리 무게 + 지금까지 걸음 + 1)), 그 몫이 거리로 정한 몫보다 작아지면 거리 쪽.
    static func compassFollowGain(stepLengthM: Double, stepsSoFar: Int) -> Double {
        max(1.0 - exp(-stepLengthM / compassFollowDistM), 1.0 / (compassSeedSteps + Double(stepsSoFar) + 1.0))
    }

    /// 걸음 하나의 길이(m) — Weinberg 식. 1초 창의 가속도 크기 흔들림으로 보폭을 잰다.
    static func weinbergStepLength(accelMax: Double, accelMin: Double, scale: Double) -> Double {
        min(max(weinbergK * pow(max(accelMax - accelMin, minAccelSwing), 0.25) * scale, minStepM), maxStepM)
    }

    // MARK: - 상태

    private let clock: () -> Int64
    /// 테스트가 정한 센서 유무. nil 이면 실기기 CoreMotion 을 켠다.
    private let sensorsForTesting: (game: Bool, mag: Bool)?

    private var gameR = [Float](repeating: 0, count: 9)
    private var magR = [Float](repeating: 0, count: 9)
    private var hasGameR = false
    private var hasMagR = false
    private var detector = StepDetector()

    private(set) var sparseFastEntry = false

    private(set) var gyroHeadingDeg: Double = Double.nan

    /// 자북 기준 방향(°). 진단용.
    private(set) var magneticHeadingDeg: Double = Double.nan

    /// 자이로 방향 → 도면 방향으로 더하는 각(°).
    private(set) var offsetDeg: Double = 0.0

    private(set) var headingConfirmed = false

    private(set) var manuallyAligned = false

    private(set) var stepCount = 0

    /// 걸음 감지 센서가 센 걸음 수 — iOS 는 그 센서를 안 켜서 늘 0(Android 권한 없음과 같다).
    private(set) var hwStepCount = 0

    private(set) var accelStd = 0.0

    private(set) var verticalStd = 0.0

    private(set) var yawRateDps = 0.0

    var stepCandidatesDropped: Int { detector.candidatesDropped }
    var stepYawRejected: Int { detector.yawRejected }

    private(set) var pdrX = 0.0
    private(set) var pdrY = 0.0

    private(set) var lastStepMs: Int64 = 0

    /// 보폭 배율.
    var stepLengthScale = CoreMotionPdrTracker.defaultStrideScale

    private(set) var hasHardwareStepDetector = false
    private(set) var usesGameRotation = false

    private var compassSeed: CompassNorthSeed?

    /// 걷는 동안에도 나침반으로 도면 기준 각을 다시 맞출지(파일 머리말). 기본은 끈다.
    private let compassWhileWalking: Bool
    /// 도면 기준 각을 나침반(켠 뒤 3초)으로 정했는가.
    private var seededByCompass = false
    /// 이번 걸음 동안 모은 「자력계 기준 − 자이로 기준」.
    private var walkYawSin = 0.0
    private var walkYawCos = 0.0
    private var walkYawSamples = 0
    /// 걸으면서 도면 기준 각을 옮긴 걸음 수.
    private(set) var compassFollowSteps = 0

    /// 도면 위쪽을 볼 때의 나침반 값(°). 모르면 NaN.
    private(set) var compassOffsetDeg: Double = Double.nan

    /// 나침반 정확도(°) — iOS 기기 움직임은 각도로 된 정확도를 주지 않아 늘 NaN
    /// (Android 회전 벡터가 정확도를 안 줄 때와 같다).
    private(set) var compassAccuracyDeg: Double = Double.nan

    /// 나침반만으로 본 도면 방향(°). 진단용.
    var compassMapHeadingDeg: Double {
        if magneticHeadingDeg.isNaN || compassOffsetDeg.isNaN { return Double.nan }
        return PdrMath.norm360(magneticHeadingDeg - compassOffsetDeg)
    }

    private var pending: [StepEvent] = []
    private var running = false
    /// start 마다 올린다 — stop 뒤에 큐에 남아 있던 센서 값이 다음 측위에 섞이지 않게 한다
    /// (Android 는 리스너를 떼면 더 안 온다).
    private var generation = 0

    var mapHeadingDeg: Double {
        gyroHeadingDeg.isNaN ? 0.0 : PdrMath.norm360(gyroHeadingDeg + offsetDeg)
    }

    var hasHeading: Bool { !gyroHeadingDeg.isNaN }

    #if canImport(CoreMotion) && os(iOS)
    private let gameManager = CMMotionManager()
    private let magManager = CMMotionManager()
    #endif

    /// - Parameters:
    ///   - clock: 지금(단조 시계 ms). 나침반 맞춤 시간 재기에 쓴다.
    ///   - sensorsForTesting: 테스트 전용 — 센서 유무를 정하고 CoreMotion 은 켜지 않는다.
    ///   - compassWhileWalking: 걷는 동안에도 나침반으로 도면 기준 각을 다시 맞출지(파일 머리말). 기본은 끈다.
    init(
        clock: @escaping () -> Int64 = BleClock.nowMs,
        sensorsForTesting: (game: Bool, mag: Bool)? = nil,
        compassWhileWalking: Bool = false
    ) {
        self.clock = clock
        self.sensorsForTesting = sensorsForTesting
        self.compassWhileWalking = compassWhileWalking
    }

    deinit {
        #if canImport(CoreMotion) && os(iOS)
        gameManager.stopDeviceMotionUpdates()
        magManager.stopDeviceMotionUpdates()
        #endif
    }

    // MARK: - MotionSource

    func start(compassOffsetDeg: Double?, sparseFastEntry: Bool) {
        if running { stop() }
        running = true
        generation &+= 1
        self.sparseFastEntry = sparseFastEntry
        detector = sparseFastEntry ? StepDetector.forSparseLargeStore() : StepDetector()
        resetPath()
        gyroHeadingDeg = Double.nan
        magneticHeadingDeg = Double.nan
        if let offset = compassOffsetDeg, !offset.isNaN {
            self.compassOffsetDeg = offset
            let seed = CompassNorthSeed(compassOffsetDeg: offset)
            seed.start(nowMs: clock())
            compassSeed = seed
        } else {
            self.compassOffsetDeg = Double.nan
            compassSeed = nil
        }
        compassAccuracyDeg = Double.nan
        offsetDeg = 0.0
        headingConfirmed = false
        manuallyAligned = false
        seededByCompass = false
        clearWalkYaw()
        compassFollowSteps = 0
        hwStepCount = 0
        detector.reset()
        hasGameR = false
        hasMagR = false
        accelStd = 0.0
        verticalStd = 0.0
        yawRateDps = 0.0
        hasHardwareStepDetector = false

        if let sensors = sensorsForTesting {
            usesGameRotation = sensors.game
            return
        }
        #if canImport(CoreMotion) && os(iOS)
        startCoreMotion()
        #else
        usesGameRotation = false
        #endif
    }

    func stop() {
        running = false
        #if canImport(CoreMotion) && os(iOS)
        gameManager.stopDeviceMotionUpdates()
        magManager.stopDeviceMotionUpdates()
        #endif
    }

    func resetPath() {
        pdrX = 0.0
        pdrY = 0.0
        stepCount = 0
        lastStepMs = 0
        pending.removeAll()
    }

    func drainSteps() -> [StepEvent] {
        if pending.isEmpty { return [] }
        let out = pending
        pending.removeAll()
        return out
    }

    func isMoving(nowMs: Int64) -> Bool { detector.isMoving(nowMs: nowMs) }

    func isStationary(nowMs: Int64) -> Bool { !isMoving(nowMs: nowMs) }

    /// 지금 폰이 보는 쪽을 도면 위쪽으로 정한다.
    @discardableResult
    func alignNorthNow() -> Bool {
        if gyroHeadingDeg.isNaN { return false }
        offsetDeg = PdrMath.norm180(-gyroHeadingDeg)
        compassSeed = nil
        seededByCompass = false
        headingConfirmed = true
        manuallyAligned = true
        return true
    }

    func applyHeadingCorrection(_ deg: Double) {
        offsetDeg = PdrMath.norm180(offsetDeg + deg)
    }

    func confirmHeadingAuto(newOffsetDeg: Double) {
        offsetDeg = PdrMath.norm180(newOffsetDeg)
        compassSeed = nil
        seededByCompass = false
        headingConfirmed = true
    }

    func confirmHeadingByTrajectory() {
        if headingConfirmed { return }
        headingConfirmed = true
    }

    // MARK: - 센서 입구 (Android 규약 값, CoreMotion 을 모른다)

    /// 게임 회전(자력계 없음) 한 샘플. `r` = Android 규약 회전 행렬.
    func onGameRotation(tMs: Int64, r: [Float]) {
        guard r.count >= 9 else { return }   // 9칸이 아니면 그 샘플만 버린다(읽다 앱이 멈추지 않게)
        for i in 0..<9 { gameR[i] = r[i] }
        hasGameR = true
        gyroHeadingDeg = Double(PdrMath.headingFromRotationMatrix(gameR))

        detector.onRotation(tMs: tMs, r: gameR)
        yawRateDps = detector.yawRateDps
    }

    /// 자북 기준 회전 한 샘플. `accuracyDeg` = 방향 정확도(°), 모르면 NaN.
    func onMagRotation(tMs: Int64, r: [Float], accuracyDeg: Double) {
        guard r.count >= 9 else { return }   // 9칸이 아니면 그 샘플만 버린다
        for i in 0..<9 { magR[i] = r[i] }
        hasMagR = true
        let mag = Double(PdrMath.headingFromRotationMatrix(magR))
        magneticHeadingDeg = mag

        compassAccuracyDeg = accuracyDeg
        if !usesGameRotation {
            gyroHeadingDeg = mag
            detector.onRotation(tMs: tMs, r: magR)
            yawRateDps = detector.yawRateDps
        }
        feedCompass()
    }

    /// 가속도 한 샘플(Android 단위: m/s², 중력 포함, 기기 좌표).
    func onAccelerometer(tMs: Int64, ax: Double, ay: Double, az: Double) {
        let r: [Float]?
        if hasGameR {
            r = gameR
        } else if hasMagR {
            r = magR
        } else {
            r = nil
        }
        let rawGyro = gyroHeadingDeg.isNaN ? 0.0 : gyroHeadingDeg
        let steps = detector.onAccel(tMs: tMs, ax: ax, ay: ay, az: az, r: r,
                                     mapHeadingDeg: mapHeadingDeg, rawGyroDeg: rawGyro)
        accelStd = detector.accelStd
        verticalStd = detector.verticalStd
        for st in steps { onStep(st) }
    }

    private func feedCompass() {
        guard let seed = compassSeed else {
            collectWalkYaw()
            return
        }
        let yaw: Double
        if usesGameRotation {
            if !hasGameR { return }
            yaw = CompassNorthSeed.frameYawDeg(rMag: magR, rGame: gameR)
        } else {
            yaw = 0.0
        }
        let off = seed.onSample(nowMs: clock(), frameYawDeg: yaw, accuracyDeg: compassAccuracyDeg,
                                turnRateDps: yawRateDps)
        if seed.done {
            compassSeed = nil
            return
        }
        if off.isNaN { return }
        offsetDeg = off
        seededByCompass = true
        if !headingConfirmed { headingConfirmed = true }
    }

    // MARK: - 걷는 동안 나침반으로 다시 맞추기 (compassWhileWalking)

    private var followsCompass: Bool {
        compassWhileWalking && seededByCompass && compassSeed == nil && usesGameRotation
    }

    private func clearWalkYaw() {
        walkYawSin = 0.0
        walkYawCos = 0.0
        walkYawSamples = 0
    }

    /// 걷는 동안(마지막 걸음 뒤 `stationaryAfterMs` 안)의 나침반 샘플 하나를 모은다. 빨리 도는 동안의 값은 버린다.
    private func collectWalkYaw() {
        guard followsCompass, hasGameR else { return }
        if lastStepMs <= 0 || clock() - lastStepMs >= Self.stationaryAfterMs { return }
        if yawRateDps > CompassNorthSeed.maxTurnDps { return }
        let r = PdrMath.toRadians(CompassNorthSeed.frameYawDeg(rMag: magR, rGame: gameR))
        walkYawSin += sin(r)
        walkYawCos += cos(r)
        walkYawSamples += 1
    }

    /// 걸음 하나 — 그 걸음 동안 모은 나침반 값 쪽으로 도면 기준 각을 조금 옮긴다.
    private func followCompass(stepLengthM: Double) {
        defer { clearWalkYaw() }
        guard followsCompass, walkYawSamples > 0 else { return }
        let target = PdrMath.norm180(PdrMath.toDegrees(atan2(walkYawSin, walkYawCos)) - compassOffsetDeg)
        let gain = Self.compassFollowGain(stepLengthM: stepLengthM, stepsSoFar: compassFollowSteps)
        offsetDeg = PdrMath.norm180(offsetDeg + gain * PdrMath.norm180(target - offsetDeg))
        compassFollowSteps += 1
    }

    private func onStep(_ st: StepDetector.Step) {
        let length = Self.weinbergStepLength(accelMax: st.swingMax, accelMin: st.swingMin, scale: stepLengthScale)
        let rad = PdrMath.toRadians(st.mapHeadingDeg)
        pdrX += length * sin(rad)
        pdrY += length * cos(rad)
        stepCount += 1
        followCompass(stepLengthM: length)
        lastStepMs = st.timeMs
        pending.append(StepEvent(timeMs: st.timeMs, lengthM: length, mapHeadingDeg: st.mapHeadingDeg,
                                 rawGyroDeg: st.rawGyroDeg))
    }
}

// MARK: - CoreMotion (iOS 실기기)

#if canImport(CoreMotion) && os(iOS)
extension CoreMotionPdrTracker {

    private func startCoreMotion() {
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        let gameOk = gameManager.isDeviceMotionAvailable && frames.contains(.xArbitraryZVertical)
        let magOk = magManager.isDeviceMotionAvailable && frames.contains(.xMagneticNorthZVertical)
        usesGameRotation = gameOk
        let gen = generation

        if gameOk {
            gameManager.deviceMotionUpdateInterval = Self.gameIntervalS
            gameManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] dm, _ in
                guard let self, let dm, self.running, self.generation == gen else { return }
                let tMs = BleClock.ms(fromUptime: dm.timestamp)
                self.onGameRotation(tMs: tMs, r: PdrMath.androidRotationMatrix(referenceToDevice: dm.attitude.rotationMatrix.rowMajor))
                self.feedAcceleration(dm, tMs: tMs)
            }
        }
        if magOk {
            // 게임 회전이 없으면(Android 와 같은 대비) 자북 쪽이 방향·가속도를 다 맡으니 같은 50 Hz 로 받는다.
            magManager.deviceMotionUpdateInterval = gameOk ? Self.uiIntervalS : Self.gameIntervalS
            magManager.startDeviceMotionUpdates(using: .xMagneticNorthZVertical, to: .main) { [weak self] dm, _ in
                guard let self, let dm, self.running, self.generation == gen else { return }
                let tMs = BleClock.ms(fromUptime: dm.timestamp)
                self.onMagRotation(tMs: tMs, r: PdrMath.androidRotationMatrix(referenceToDevice: dm.attitude.rotationMatrix.rowMajor),
                                   accuracyDeg: Double.nan)
                if !gameOk { self.feedAcceleration(dm, tMs: tMs) }
            }
        }
    }

    private func feedAcceleration(_ dm: CMDeviceMotion, tMs: Int64) {
        let a = PdrMath.androidAcceleration(
            gravity: (dm.gravity.x, dm.gravity.y, dm.gravity.z),
            user: (dm.userAcceleration.x, dm.userAcceleration.y, dm.userAcceleration.z)
        )
        onAccelerometer(tMs: tMs, ax: a.x, ay: a.y, az: a.z)
    }
}

private extension CMRotationMatrix {
    /// m11, m12, m13, m21, … m33.
    var rowMajor: [Double] { [m11, m12, m13, m21, m22, m23, m31, m32, m33] }
}
#endif
