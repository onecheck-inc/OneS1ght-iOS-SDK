//
//  CompassWhileWalkingTests.swift
//  (iOS 만) 걷는 동안에도 나침반으로 도면 기준 방향 다시 맞추기 — `CoreMotionPdrTracker(compassWhileWalking:)`.
//  지어낸 걷기 기록(`WalkTrace`)에, 자이로 기준에서 정해진 각만큼 돌아간 가짜 나침반 값을 같이 넣어 본다.
//  실제 장소의 정확도를 재는 테스트가 아니다.
//
//  · 켜면 걸음마다 도면 기준 각이 그 걸음 동안의 나침반 쪽으로 조금씩 옮겨 간다.
//  · 서 있는 동안 · 나침반으로 방향을 정하지 않은 때(걸으면서 찾음 · 손으로 맞춤 · 도면의 나침반 값 모름)에는 안 옮긴다.
//  · 끄면(기본) 예전 그대로다 — 켠 뒤 3초가 지나면 나침반이 방향을 바꾸지 않는다.
//

import XCTest
@testable import OneS1ght

final class CompassWhileWalkingTests: XCTestCase {

    private var now: Int64 = 0

    /// 도면 위쪽을 볼 때의 나침반 값(지어낸 값).
    private static let mapNorthDeg = 30.0
    /// 켠 자리에서 본 「자력계 기준 − 자이로 기준」.
    private static let seedYawDeg = 50.0
    /// 걷는 동안의 나침반은 켠 자리보다 이만큼 더 돌아가 있다 — 켠 자리에서 나침반이 틀어져 있던 셈.
    private static let walkShiftDeg = 24.0

    private func makeTracker(follow: Bool, game: Bool = true) -> CoreMotionPdrTracker {
        CoreMotionPdrTracker(
            clock: { [unowned self] in self.now }, sensorsForTesting: (game: game, mag: true),
            compassWhileWalking: follow
        )
    }

    /// 자이로 기준 자세 `r` 을 위에서 볼 때 시계 방향으로 `deg` 돌린 자력계 기준 자세 — `frameYawDeg` 가 `deg` 가 된다.
    private static func magR(from r: [Float], yawDeg deg: Double) -> [Float] {
        let c = Float(cos(PdrMath.toRadians(deg)))
        let s = Float(sin(PdrMath.toRadians(deg)))
        var out = r
        for j in 0..<3 {
            out[j] = c * r[j] + s * r[3 + j]
            out[3 + j] = -s * r[j] + c * r[3 + j]
        }
        return out
    }

    /// 걷기 전 4초: 켠 자리에서 나침반으로 방향을 정하고(3초), 그 창이 끝나게 둔다.
    private func seed(_ t: CoreMotionPdrTracker, mapNorthDeg: Double? = CompassWhileWalkingTests.mapNorthDeg) {
        let r = WalkTrace.samples()[0].r
        now = WalkTrace.t0 - 4_000
        t.start(compassOffsetDeg: mapNorthDeg, sparseFastEntry: false)
        t.onGameRotation(tMs: now, r: r)
        t.onMagRotation(tMs: now, r: Self.magR(from: r, yawDeg: Self.seedYawDeg), accuracyDeg: .nan)
        now = WalkTrace.t0 - 500
        t.onMagRotation(tMs: now, r: Self.magR(from: r, yawDeg: Self.seedYawDeg), accuracyDeg: .nan)
    }

    /// 걷기 기록을 넣는다. 나침반 값은 세 샘플에 하나(약 15 Hz), 자이로 기준에서 `yawDeg` 돌아가 있다.
    private func walk(_ t: CoreMotionPdrTracker, yawDeg: Double, accel: Bool = true) {
        for s in WalkTrace.samples() {
            now = s.tMs
            t.onGameRotation(tMs: s.tMs, r: s.r)
            if accel { t.onAccelerometer(tMs: s.tMs, ax: s.ax, ay: s.ay, az: s.az) }
            if s.i % 3 == 0 {
                t.onMagRotation(tMs: s.tMs, r: Self.magR(from: s.r, yawDeg: yawDeg), accuracyDeg: .nan)
            }
        }
    }

    private static var seedOffsetDeg: Double { seedYawDeg - mapNorthDeg }

    /// 끄면(기본) 켠 뒤 3초가 지난 나침반 값은 도면 기준 각을 바꾸지 않는다.
    func testOff_compassAfterSeedIsIgnored() {
        let t = makeTracker(follow: false)
        seed(t)
        XCTAssertEqual(t.offsetDeg, Self.seedOffsetDeg, accuracy: 1e-3)
        walk(t, yawDeg: Self.seedYawDeg + Self.walkShiftDeg)
        XCTAssertEqual(t.stepCount, 45)
        XCTAssertEqual(t.offsetDeg, Self.seedOffsetDeg, accuracy: 1e-3)
        XCTAssertEqual(t.compassFollowSteps, 0)
    }

    /// 켜면 걸음마다 나침반 쪽으로 옮겨 간다 — 걸음 n 개 뒤에는 차이의 n / (n + 켠 자리 무게) 만큼.
    func testOn_walkingPullsHeadingTowardCompass() {
        let t = makeTracker(follow: true)
        seed(t)
        XCTAssertTrue(t.headingConfirmed)
        XCTAssertEqual(t.offsetDeg, Self.seedOffsetDeg, accuracy: 1e-3)
        walk(t, yawDeg: Self.seedYawDeg + Self.walkShiftDeg)

        XCTAssertEqual(t.stepCount, 45, "걸음 수는 켜든 끄든 같다")
        let n = Double(t.compassFollowSteps)
        XCTAssertGreaterThan(t.compassFollowSteps, 20)
        XCTAssertLessThan(t.compassFollowSteps, 45, "서 있다 뗀 첫 걸음 · 빨리 도는 동안의 걸음은 나침반 값이 없어 세지 않는다")
        let moved = PdrMath.norm180(t.offsetDeg - Self.seedOffsetDeg)
        XCTAssertEqual(moved, Self.walkShiftDeg * n / (n + CoreMotionPdrTracker.compassSeedSteps), accuracy: 1e-2)
        XCTAssertTrue(t.headingConfirmed)
    }

    /// 걷는 동안의 나침반이 켠 자리와 같으면 켜도 방향이 그대로다.
    func testOn_sameCompassWhileWalking_keepsHeading() {
        let t = makeTracker(follow: true)
        seed(t)
        walk(t, yawDeg: Self.seedYawDeg)
        XCTAssertGreaterThan(t.compassFollowSteps, 20)
        XCTAssertEqual(t.offsetDeg, Self.seedOffsetDeg, accuracy: 1e-2)
    }

    /// 서 있는 동안(걸음 없음)에는 나침반이 달라져도 옮기지 않는다.
    func testOn_standingDoesNotFollow() {
        let t = makeTracker(follow: true)
        seed(t)
        walk(t, yawDeg: Self.seedYawDeg + Self.walkShiftDeg, accel: false)
        XCTAssertEqual(t.stepCount, 0)
        XCTAssertEqual(t.compassFollowSteps, 0)
        XCTAssertEqual(t.offsetDeg, Self.seedOffsetDeg, accuracy: 1e-3)
    }

    /// 도면의 나침반 값을 모르면(방향을 나침반으로 못 정했다) 켜도 하지 않는다.
    func testOn_withoutMapNorth_doesNotFollow() {
        let t = makeTracker(follow: true)
        seed(t, mapNorthDeg: nil)
        XCTAssertFalse(t.headingConfirmed)
        walk(t, yawDeg: Self.seedYawDeg + Self.walkShiftDeg)
        XCTAssertEqual(t.stepCount, 45)
        XCTAssertEqual(t.compassFollowSteps, 0)
        XCTAssertEqual(t.offsetDeg, 0, accuracy: 1e-9)
    }

    /// 걸으면서 찾은 방향 · 손으로 맞춘 방향은 건드리지 않는다.
    func testOn_headingSetOtherwise_isLeftAlone() {
        let auto = makeTracker(follow: true)
        seed(auto)
        auto.confirmHeadingAuto(newOffsetDeg: 70)
        walk(auto, yawDeg: Self.seedYawDeg + Self.walkShiftDeg)
        XCTAssertEqual(auto.compassFollowSteps, 0)
        XCTAssertEqual(auto.offsetDeg, 70, accuracy: 1e-9)

        let manual = makeTracker(follow: true)
        seed(manual)
        XCTAssertTrue(manual.alignNorthNow())
        let fixed = manual.offsetDeg
        walk(manual, yawDeg: Self.seedYawDeg + Self.walkShiftDeg)
        XCTAssertEqual(manual.compassFollowSteps, 0)
        XCTAssertEqual(manual.offsetDeg, fixed, accuracy: 1e-9)
    }

    /// 게임 회전이 없는 기기는 방향 자체가 자력계 기준이라 다시 맞출 것이 없다.
    func testOn_withoutGameRotation_doesNotFollow() {
        let t = makeTracker(follow: true, game: false)
        seed(t)
        XCTAssertEqual(t.offsetDeg, -Self.mapNorthDeg, accuracy: 1e-9)
        walk(t, yawDeg: Self.seedYawDeg + Self.walkShiftDeg)
        XCTAssertEqual(t.compassFollowSteps, 0)
        XCTAssertEqual(t.offsetDeg, -Self.mapNorthDeg, accuracy: 1e-9)
    }

    /// 다시 시작하면 옮긴 걸음 수와 방향을 비우고, 켠 자리 값부터 다시 정한다.
    func testRestart_clearsFollowState() {
        let t = makeTracker(follow: true)
        seed(t)
        walk(t, yawDeg: Self.seedYawDeg + Self.walkShiftDeg)
        XCTAssertGreaterThan(t.compassFollowSteps, 0)
        seed(t)
        XCTAssertEqual(t.compassFollowSteps, 0)
        XCTAssertEqual(t.offsetDeg, Self.seedOffsetDeg, accuracy: 1e-3)
    }

    /// 걸음 하나의 몫: 처음에는 평균의 몫, 오래 걸으면 거리로 정한 몫.
    func testGain_startsAsMeanThenDistance() {
        let first = CoreMotionPdrTracker.compassFollowGain(stepLengthM: 0.7, stepsSoFar: 0)
        XCTAssertEqual(first, 1.0 / (CoreMotionPdrTracker.compassSeedSteps + 1.0), accuracy: 1e-12)
        let tenth = CoreMotionPdrTracker.compassFollowGain(stepLengthM: 0.7, stepsSoFar: 9)
        XCTAssertEqual(tenth, 1.0 / (CoreMotionPdrTracker.compassSeedSteps + 10.0), accuracy: 1e-12)
        let late = CoreMotionPdrTracker.compassFollowGain(stepLengthM: 0.7, stepsSoFar: 10_000)
        XCTAssertEqual(late, 1.0 - exp(-0.7 / CoreMotionPdrTracker.compassFollowDistM), accuracy: 1e-12)
        XCTAssertGreaterThan(first, tenth)
        XCTAssertGreaterThan(tenth, late)
    }
}
