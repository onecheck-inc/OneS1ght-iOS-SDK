//
//  CoreMotionPdrTrackerTests.swift
//  CoreMotion 없이(맥) 센서 입구로 값을 넣어 본 걸음 추적 — 나침반 맞춤·걸음 쌓기·방향 고치기·다시 시작.
//

import XCTest
@testable import OneS1ght

final class CoreMotionPdrTrackerTests: XCTestCase {

    private var now: Int64 = 1_000

    private func makeTracker(game: Bool = true, mag: Bool = true) -> CoreMotionPdrTracker {
        CoreMotionPdrTracker(clock: { [unowned self] in self.now }, sensorsForTesting: (game: game, mag: mag))
    }

    /// 엔진(BleFloorProvider)은 인자 없이 만들고 `MotionSource` 로만 쓴다.
    func testNoArgInit_isMotionSource() {
        let source: MotionSource = CoreMotionPdrTracker()
        XCTAssertFalse(source.hasHeading)
        XCTAssertEqual(source.mapHeadingDeg, 0)
        XCTAssertTrue(source.drainSteps().isEmpty)
    }

    /// 나침반 값을 알면 처음 샘플로 바로 도면 기준 각을 정한다:
    /// 자이로 방향 10°, 자북 방향 60°(→ frameYaw 50°), 도면 위쪽의 나침반 값 30° → 도면 방향 30°.
    func testCompassSeed_alignsMapHeadingFromFirstSamples() {
        let t = makeTracker()
        t.start(compassOffsetDeg: 30, sparseFastEntry: false)
        XCTAssertFalse(t.headingConfirmed)
        XCTAssertFalse(t.hasHeading)

        t.onGameRotation(tMs: 1_000, r: MotionPoses.androidR(headingDeg: 10, pitchDeg: 30))
        XCTAssertTrue(t.hasHeading)
        XCTAssertEqual(t.gyroHeadingDeg, 10, accuracy: 1e-3)
        XCTAssertFalse(t.headingConfirmed, "자북 샘플 전")

        t.onMagRotation(tMs: 1_010, r: MotionPoses.androidR(headingDeg: 60, pitchDeg: 30), accuracyDeg: .nan)
        XCTAssertTrue(t.headingConfirmed)
        XCTAssertEqual(t.offsetDeg, 20, accuracy: 1e-3)
        XCTAssertEqual(t.mapHeadingDeg, 30, accuracy: 1e-3)
        XCTAssertEqual(t.magneticHeadingDeg, 60, accuracy: 1e-3)
        XCTAssertEqual(t.compassMapHeadingDeg, 30, accuracy: 1e-3)

        // 3초가 지나면 맞추기를 끝내고, 그 뒤 자북 값은 도면 기준 각을 바꾸지 않는다.
        now = 4_100
        t.onMagRotation(tMs: 4_100, r: MotionPoses.androidR(headingDeg: 90, pitchDeg: 30), accuracyDeg: .nan)
        now = 4_200
        t.onMagRotation(tMs: 4_200, r: MotionPoses.androidR(headingDeg: 120, pitchDeg: 30), accuracyDeg: .nan)
        XCTAssertEqual(t.offsetDeg, 20, accuracy: 1e-3)
    }

    /// 나침반 값을 모르면 맞추지 않는다 — 도면 방향 = 자이로 방향, 아직 못 믿음.
    func testNoCompassOffset_leavesHeadingUnconfirmed() {
        let t = makeTracker()
        t.start(compassOffsetDeg: nil, sparseFastEntry: false)
        t.onGameRotation(tMs: 1_000, r: MotionPoses.androidR(headingDeg: 123, pitchDeg: 10))
        t.onMagRotation(tMs: 1_000, r: MotionPoses.androidR(headingDeg: 200, pitchDeg: 10), accuracyDeg: .nan)
        XCTAssertFalse(t.headingConfirmed)
        XCTAssertEqual(t.mapHeadingDeg, 123, accuracy: 1e-3)
        XCTAssertTrue(t.compassOffsetDeg.isNaN)

        t.start(compassOffsetDeg: .nan, sparseFastEntry: false)
        XCTAssertTrue(t.compassOffsetDeg.isNaN, "NaN 도 모르는 값")
    }

    /// 게임 회전이 없는 기기(Android 와 같은 대비): 자북 회전이 방향을 맡고, 나침반 맞춤은 frameYaw 0 으로 본다.
    func testWithoutGameRotation_magneticDrivesHeading() {
        let t = makeTracker(game: false, mag: true)
        t.start(compassOffsetDeg: 30, sparseFastEntry: false)
        XCTAssertFalse(t.usesGameRotation)
        t.onMagRotation(tMs: 1_000, r: MotionPoses.androidR(headingDeg: 75, pitchDeg: 20), accuracyDeg: .nan)
        XCTAssertEqual(t.gyroHeadingDeg, 75, accuracy: 1e-3)
        XCTAssertEqual(t.offsetDeg, -30, accuracy: 1e-9)
        XCTAssertEqual(t.mapHeadingDeg, 45, accuracy: 1e-3)
    }

    /// 걷기 기록을 넣으면 걸음 45개(Kotlin 과 같은 수)가 나오고, 보폭·자취가 쌓인다.
    func testWalkTrace_emitsStepEventsAndAccumulatesPdr() {
        let t = makeTracker()
        t.start(compassOffsetDeg: nil, sparseFastEntry: false)
        var events: [StepEvent] = []
        for s in WalkTrace.samples() {
            t.onGameRotation(tMs: s.tMs, r: s.r)
            t.onAccelerometer(tMs: s.tMs, ax: s.ax, ay: s.ay, az: s.az)
            events += t.drainSteps()
        }
        XCTAssertEqual(events.count, 45)
        XCTAssertEqual(t.stepCount, 45)
        XCTAssertEqual(t.lastStepMs, 5_033_840)
        XCTAssertEqual(t.stepYawRejected, 6)
        XCTAssertTrue(t.drainSteps().isEmpty, "꺼낸 걸음은 다시 안 나온다")
        XCTAssertFalse(t.isMoving(nowMs: WalkTrace.t0 + Int64(WalkTrace.sampleCount - 1) * 20))
        XCTAssertTrue(t.isStationary(nowMs: WalkTrace.t0 + Int64(WalkTrace.sampleCount - 1) * 20))
        XCTAssertEqual(t.hwStepCount, 0)
        XCTAssertFalse(t.hasHardwareStepDetector)

        var x = 0.0
        var y = 0.0
        for e in events {
            XCTAssertGreaterThanOrEqual(e.lengthM, CoreMotionPdrTracker.minStepM)
            XCTAssertLessThanOrEqual(e.lengthM, CoreMotionPdrTracker.maxStepM)
            XCTAssertEqual(MotionPoses.angleDiff(e.rawGyroDeg, e.mapHeadingDeg), 0, accuracy: 1e-9, "맞춘 각이 0 이면 둘이 같다")
            x += e.lengthM * sin(PdrMath.toRadians(e.mapHeadingDeg))
            y += e.lengthM * cos(PdrMath.toRadians(e.mapHeadingDeg))
        }
        XCTAssertEqual(t.pdrX, x, accuracy: 1e-9)
        XCTAssertEqual(t.pdrY, y, accuracy: 1e-9)
        XCTAssertGreaterThan(t.pdrY, 5, "처음엔 북쪽으로 걸었다")
    }

    func testHeadingCorrections() {
        let t = makeTracker()
        t.start(compassOffsetDeg: nil, sparseFastEntry: true)
        XCTAssertTrue(t.sparseFastEntry)
        XCTAssertFalse(t.alignNorthNow(), "방향 값이 아직 없다")

        t.onGameRotation(tMs: 1_000, r: MotionPoses.androidR(headingDeg: 100, pitchDeg: 0))
        t.applyHeadingCorrection(-170)
        XCTAssertEqual(t.offsetDeg, -170, accuracy: 1e-9)
        t.applyHeadingCorrection(-20)
        XCTAssertEqual(t.offsetDeg, 170, accuracy: 1e-9, "−180~180 로 접는다")
        XCTAssertFalse(t.headingConfirmed)

        t.confirmHeadingByTrajectory()
        XCTAssertTrue(t.headingConfirmed)

        t.confirmHeadingAuto(newOffsetDeg: 400)
        XCTAssertEqual(t.offsetDeg, 40, accuracy: 1e-9)
        XCTAssertEqual(t.mapHeadingDeg, 140, accuracy: 1e-3)

        XCTAssertTrue(t.alignNorthNow())
        XCTAssertTrue(t.manuallyAligned)
        XCTAssertEqual(t.mapHeadingDeg, 0, accuracy: 1e-3)
    }

    /// 다시 시작하면 자취·걸음·방향을 비운다.
    func testRestart_clearsPathAndHeading() {
        let t = makeTracker()
        t.start(compassOffsetDeg: 30, sparseFastEntry: false)
        for s in WalkTrace.samples().prefix(700) {
            t.onGameRotation(tMs: s.tMs, r: s.r)
            t.onAccelerometer(tMs: s.tMs, ax: s.ax, ay: s.ay, az: s.az)
        }
        XCTAssertGreaterThan(t.stepCount, 0)
        t.confirmHeadingAuto(newOffsetDeg: 12)

        t.start(compassOffsetDeg: nil, sparseFastEntry: false)
        XCTAssertEqual(t.stepCount, 0)
        XCTAssertEqual(t.pdrX, 0)
        XCTAssertEqual(t.pdrY, 0)
        XCTAssertEqual(t.lastStepMs, 0)
        XCTAssertTrue(t.drainSteps().isEmpty)
        XCTAssertFalse(t.hasHeading)
        XCTAssertFalse(t.headingConfirmed)
        XCTAssertEqual(t.offsetDeg, 0)
        XCTAssertEqual(t.stepCandidatesDropped, 0)
    }
}
