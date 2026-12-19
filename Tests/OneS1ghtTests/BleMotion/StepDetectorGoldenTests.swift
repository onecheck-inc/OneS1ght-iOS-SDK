//
//  StepDetectorGoldenTests.swift
//  Swift `StepDetector` 가 Android `StepDetector.kt` 와 같은 답을 내는가 — Kotlin 이 낸 값과 비트까지 비교한다.
//
//  · 기대값은 Android 소스(`StepDetector.kt`·`GyroPdrTracker.headingFromRotationMatrix`)를 손대지 않고 JVM 에서
//    `WalkTrace` 와 같은 생성기로 돌려 얻은 출력 그대로다(2026-12-19).
//  · 걸음 시각·가속도 창 최댓값/최솟값·센/약한 걸음·표준편차·세는 수는 사칙연산과 제곱근만 거치므로 **정확히 같아야** 한다.
//    atan2 를 거치는 값(방향·회전 속도)만 아주 작은 허용 오차를 둔다(libm 차이).
//

import XCTest
@testable import OneS1ght

final class StepDetectorGoldenTests: XCTestCase {

    private struct G { let i: Int; let t: Int64; let max: Double; let min: Double; let strong: Bool; let head: Double }
    private struct C {
        let i: Int; let moving: Bool; let yaw: Double; let accelStd: Double; let vertStd: Double
        let turn: Double; let lastVert: Double
    }

    private struct Emitted { let i: Int; let step: StepDetector.Step }

    private func run(_ det: StepDetector) -> (steps: [Emitted], checks: [Int: C]) {
        var steps: [Emitted] = []
        var checks: [Int: C] = [:]
        for s in WalkTrace.samples() {
            det.onRotation(tMs: s.tMs, r: s.r)
            let heading = Double(PdrMath.headingFromRotationMatrix(s.r))
            for st in det.onAccel(tMs: s.tMs, ax: s.ax, ay: s.ay, az: s.az, r: s.r,
                                  mapHeadingDeg: heading, rawGyroDeg: heading + 10.0) {
                steps.append(Emitted(i: s.i, step: st))
            }
            if s.i % 150 == 149 {
                checks[s.i] = C(i: s.i, moving: det.isMoving(nowMs: s.tMs), yaw: det.yawRateDps,
                                accelStd: det.accelStd, vertStd: det.verticalStd,
                                turn: det.turnAngleTotalDeg, lastVert: det.lastVertical)
            }
        }
        return (steps, checks)
    }

    private func assertMatches(_ det: StepDetector, _ golden: [G], file: StaticString = #filePath, line: UInt = #line) {
        let (steps, checks) = run(det)
        XCTAssertEqual(steps.count, golden.count, "걸음 수", file: file, line: line)
        for (got, want) in zip(steps, golden) {
            XCTAssertEqual(got.i, want.i, "낸 샘플 번호 t=\(want.t)", file: file, line: line)
            XCTAssertEqual(got.step.timeMs, want.t, file: file, line: line)
            XCTAssertEqual(got.step.swingMax, want.max, "t=\(want.t)", file: file, line: line)
            XCTAssertEqual(got.step.swingMin, want.min, "t=\(want.t)", file: file, line: line)
            XCTAssertEqual(got.step.strong, want.strong, "t=\(want.t)", file: file, line: line)
            XCTAssertEqual(got.step.mapHeadingDeg, want.head, accuracy: 1e-3, "t=\(want.t)", file: file, line: line)
            XCTAssertEqual(got.step.rawGyroDeg, want.head + 10.0, accuracy: 1e-3, file: file, line: line)
        }
        XCTAssertEqual(checks.count, Self.checkpoints.count, file: file, line: line)
        for want in Self.checkpoints {
            guard let got = checks[want.i] else { XCTFail("i=\(want.i) 없음", file: file, line: line); continue }
            XCTAssertEqual(got.moving, want.moving, "i=\(want.i)", file: file, line: line)
            XCTAssertEqual(got.yaw, want.yaw, accuracy: 1e-6, "i=\(want.i)", file: file, line: line)
            XCTAssertEqual(got.accelStd, want.accelStd, "i=\(want.i)", file: file, line: line)
            XCTAssertEqual(got.vertStd, want.vertStd, "i=\(want.i)", file: file, line: line)
            XCTAssertEqual(got.turn, want.turn, accuracy: 1e-6, "i=\(want.i)", file: file, line: line)
            XCTAssertEqual(got.lastVert, want.lastVert, "i=\(want.i)", file: file, line: line)
        }
        // Kotlin: END accepted=45 weak=9 dropped=0 yawRej=6 lastStep=5033840 (두 판 같음)
        XCTAssertEqual(det.stepsAccepted, 45, file: file, line: line)
        XCTAssertEqual(det.weakStepsAccepted, 9, file: file, line: line)
        XCTAssertEqual(det.candidatesDropped, 0, file: file, line: line)
        XCTAssertEqual(det.yawRejected, 6, file: file, line: line)
        XCTAssertEqual(det.lastAcceptedStepMs, 5_033_840, file: file, line: line)
    }

    /// 기본 판정 — 박자 맞는 후보 4개가 모이면 한꺼번에 낸다.
    func testDefaultDetector_matchesKotlinBitForBit() {
        assertMatches(StepDetector(), Self.defaultSteps)
    }

    /// 넓은 매장 판정 — 센 걸음 두 개면 바로, 약한 걸음은 3개 박자로 낸다(같은 걸음, 더 이른 샘플).
    func testSparseDetector_matchesKotlinBitForBit() {
        assertMatches(StepDetector.forSparseLargeStore(), Self.sparseSteps)
    }

    /// 보폭 — Kotlin `GyroPdrTracker.weinbergStepLength` 출력.
    func testWeinbergStepLength_matchesKotlin() {
        let cases: [(Double, Double, Double, Double)] = [
            (13.0, 9.0, 0.5374011537017761, 0.6986214998123089),
            (9.9, 9.85, 0.35, 0.35),
            (40.0, 0.0, 0.75, 0.75),
            (11.2, 8.7, 0.4778247032795155, 0.6211721142633702),
        ]
        for (mx, mn, scale1, scale13) in cases {
            XCTAssertEqual(CoreMotionPdrTracker.weinbergStepLength(accelMax: mx, accelMin: mn, scale: 1.0), scale1, accuracy: 1e-12)
            XCTAssertEqual(CoreMotionPdrTracker.weinbergStepLength(accelMax: mx, accelMin: mn, scale: 1.3), scale13, accuracy: 1e-12)
        }
    }

    // MARK: - Kotlin 출력 (STEP 줄)

    private static let defaultSteps: [G] = [
        G(i: 249, t: 5003420, max: 11.637161157366675, min: 8.024208475198533, strong: true, head: 0.0),
        G(i: 249, t: 5003940, max: 11.637161157366675, min: 8.000689669955229, strong: true, head: 0.0),
        G(i: 249, t: 5004460, max: 11.663266271762977, min: 7.981100400497585, strong: true, head: 0.0),
        G(i: 249, t: 5004980, max: 11.663266271762977, min: 7.981100400497585, strong: true, head: 0.0),
        G(i: 275, t: 5005500, max: 11.648598991427031, min: 8.010564352748636, strong: true, head: 0.0),
        G(i: 301, t: 5006020, max: 11.648598991427031, min: 7.959755868265985, strong: true, head: 0.0),
        G(i: 327, t: 5006540, max: 11.637727621552429, min: 7.959755868265985, strong: true, head: 0.0),
        G(i: 353, t: 5007060, max: 11.61495709684299, min: 7.997245761574393, strong: true, head: 0.0),
        G(i: 379, t: 5007580, max: 11.636833262296243, min: 8.01120662974267, strong: true, head: 0.0),
        G(i: 405, t: 5008100, max: 11.641628447137602, min: 7.992287052745406, strong: true, head: 0.0),
        G(i: 431, t: 5008620, max: 11.641628447137602, min: 7.992287052745406, strong: true, head: 0.0),
        G(i: 457, t: 5009140, max: 11.65592424982549, min: 8.027478517977684, strong: true, head: 0.0),
        G(i: 483, t: 5009660, max: 11.65592424982549, min: 8.027478517977684, strong: true, head: 0.0),
        G(i: 509, t: 5010180, max: 11.588916707570624, min: 7.994640890145609, strong: true, head: 0.0),
        G(i: 535, t: 5010700, max: 11.688352785489677, min: 7.994640890145609, strong: true, head: 0.0),
        G(i: 561, t: 5011220, max: 11.688352785489677, min: 8.013989894972415, strong: true, head: 0.0),
        G(i: 587, t: 5011740, max: 11.616046872513163, min: 8.016530110555824, strong: true, head: 0.0),
        G(i: 613, t: 5012260, max: 11.692350464602292, min: 7.965454187981184, strong: true, head: 0.0),
        G(i: 639, t: 5012780, max: 11.692350464602292, min: 7.947194646187324, strong: true, head: 0.0),
        G(i: 671, t: 5013420, max: 11.59665048619769, min: 7.993333425965293, strong: true, head: 26.399097442626953),
        G(i: 697, t: 5013940, max: 11.625473509956235, min: 8.011074408916462, strong: true, head: 57.59803009033203),
        G(i: 723, t: 5014460, max: 11.633313044707748, min: 7.9694483270759235, strong: true, head: 88.79695892333984),
        G(i: 749, t: 5014980, max: 11.633313044707748, min: 7.9694483270759235, strong: true, head: 119.99589538574219),
        G(i: 775, t: 5015500, max: 11.60700756839509, min: 7.995924148091925, strong: true, head: 151.19482421875),
        G(i: 801, t: 5016020, max: 11.631372970800655, min: 8.024643680864417, strong: true, head: 179.99383544921875),
        G(i: 1093, t: 5020060, max: 10.460242982367898, min: 9.225775467151298, strong: false, head: 179.99383544921875),
        G(i: 1093, t: 5020660, max: 10.460242982367898, min: 9.168430988411691, strong: false, head: 179.99383544921875),
        G(i: 1093, t: 5021260, max: 10.450866958158214, min: 9.222004681203604, strong: false, head: 179.99383544921875),
        G(i: 1093, t: 5021860, max: 10.450866958158214, min: 9.161055511121608, strong: false, head: 179.99383544921875),
        G(i: 1123, t: 5022460, max: 10.449321029040673, min: 9.16978268552957, strong: false, head: 179.99383544921875),
        G(i: 1153, t: 5023060, max: 10.460927665943649, min: 9.228495221670384, strong: false, head: 179.99383544921875),
        G(i: 1183, t: 5023660, max: 10.460927665943649, min: 9.176114259316734, strong: false, head: 179.99383544921875),
        G(i: 1213, t: 5024260, max: 10.463382293227088, min: 9.171907158851447, strong: false, head: 179.99383544921875),
        G(i: 1243, t: 5024860, max: 10.463382293227088, min: 9.181773930056456, strong: false, head: 179.99383544921875),
        G(i: 1503, t: 5028440, max: 11.187849736718503, min: 8.401830450129985, strong: true, head: 59.997798919677734),
        G(i: 1503, t: 5028980, max: 11.253381072690978, min: 8.386609309466472, strong: true, head: 59.997798919677734),
        G(i: 1503, t: 5029520, max: 11.253381072690978, min: 8.340181220537954, strong: true, head: 59.997798919677734),
        G(i: 1503, t: 5030060, max: 11.226159142925226, min: 8.340181220537954, strong: true, head: 59.997798919677734),
        G(i: 1529, t: 5030580, max: 11.277368631530523, min: 8.380668883632259, strong: true, head: 59.997798919677734),
        G(i: 1557, t: 5031140, max: 11.277368631530523, min: 8.34125535084839, strong: true, head: 59.997798919677734),
        G(i: 1584, t: 5031680, max: 11.209493937733725, min: 8.34125535084839, strong: true, head: 59.997798919677734),
        G(i: 1611, t: 5032220, max: 11.214478703000605, min: 8.369618202648207, strong: true, head: 59.997798919677734),
        G(i: 1638, t: 5032760, max: 11.214478703000605, min: 8.369618202648207, strong: true, head: 59.997798919677734),
        G(i: 1665, t: 5033300, max: 11.200449833850595, min: 8.373748002956553, strong: true, head: 59.997798919677734),
        G(i: 1692, t: 5033840, max: 11.200449833850595, min: 8.373748002956553, strong: true, head: 59.997798919677734),
    ]

    private static let sparseSteps: [G] = [
        G(i: 197, t: 5003420, max: 11.637161157366675, min: 8.024208475198533, strong: true, head: 0.0),
        G(i: 197, t: 5003940, max: 11.637161157366675, min: 8.000689669955229, strong: true, head: 0.0),
        G(i: 223, t: 5004460, max: 11.663266271762977, min: 7.981100400497585, strong: true, head: 0.0),
        G(i: 249, t: 5004980, max: 11.663266271762977, min: 7.981100400497585, strong: true, head: 0.0),
        G(i: 275, t: 5005500, max: 11.648598991427031, min: 8.010564352748636, strong: true, head: 0.0),
        G(i: 301, t: 5006020, max: 11.648598991427031, min: 7.959755868265985, strong: true, head: 0.0),
        G(i: 327, t: 5006540, max: 11.637727621552429, min: 7.959755868265985, strong: true, head: 0.0),
        G(i: 353, t: 5007060, max: 11.61495709684299, min: 7.997245761574393, strong: true, head: 0.0),
        G(i: 379, t: 5007580, max: 11.636833262296243, min: 8.01120662974267, strong: true, head: 0.0),
        G(i: 405, t: 5008100, max: 11.641628447137602, min: 7.992287052745406, strong: true, head: 0.0),
        G(i: 431, t: 5008620, max: 11.641628447137602, min: 7.992287052745406, strong: true, head: 0.0),
        G(i: 457, t: 5009140, max: 11.65592424982549, min: 8.027478517977684, strong: true, head: 0.0),
        G(i: 483, t: 5009660, max: 11.65592424982549, min: 8.027478517977684, strong: true, head: 0.0),
        G(i: 509, t: 5010180, max: 11.588916707570624, min: 7.994640890145609, strong: true, head: 0.0),
        G(i: 535, t: 5010700, max: 11.688352785489677, min: 7.994640890145609, strong: true, head: 0.0),
        G(i: 561, t: 5011220, max: 11.688352785489677, min: 8.013989894972415, strong: true, head: 0.0),
        G(i: 587, t: 5011740, max: 11.616046872513163, min: 8.016530110555824, strong: true, head: 0.0),
        G(i: 613, t: 5012260, max: 11.692350464602292, min: 7.965454187981184, strong: true, head: 0.0),
        G(i: 639, t: 5012780, max: 11.692350464602292, min: 7.947194646187324, strong: true, head: 0.0),
        G(i: 671, t: 5013420, max: 11.59665048619769, min: 7.993333425965293, strong: true, head: 26.399097442626953),
        G(i: 697, t: 5013940, max: 11.625473509956235, min: 8.011074408916462, strong: true, head: 57.59803009033203),
        G(i: 723, t: 5014460, max: 11.633313044707748, min: 7.9694483270759235, strong: true, head: 88.79695892333984),
        G(i: 749, t: 5014980, max: 11.633313044707748, min: 7.9694483270759235, strong: true, head: 119.99589538574219),
        G(i: 775, t: 5015500, max: 11.60700756839509, min: 7.995924148091925, strong: true, head: 151.19482421875),
        G(i: 801, t: 5016020, max: 11.631372970800655, min: 8.024643680864417, strong: true, head: 179.99383544921875),
        G(i: 1063, t: 5020060, max: 10.460242982367898, min: 9.225775467151298, strong: false, head: 179.99383544921875),
        G(i: 1063, t: 5020660, max: 10.460242982367898, min: 9.168430988411691, strong: false, head: 179.99383544921875),
        G(i: 1063, t: 5021260, max: 10.450866958158214, min: 9.222004681203604, strong: false, head: 179.99383544921875),
        G(i: 1093, t: 5021860, max: 10.450866958158214, min: 9.161055511121608, strong: false, head: 179.99383544921875),
        G(i: 1123, t: 5022460, max: 10.449321029040673, min: 9.16978268552957, strong: false, head: 179.99383544921875),
        G(i: 1153, t: 5023060, max: 10.460927665943649, min: 9.228495221670384, strong: false, head: 179.99383544921875),
        G(i: 1183, t: 5023660, max: 10.460927665943649, min: 9.176114259316734, strong: false, head: 179.99383544921875),
        G(i: 1213, t: 5024260, max: 10.463382293227088, min: 9.171907158851447, strong: false, head: 179.99383544921875),
        G(i: 1243, t: 5024860, max: 10.463382293227088, min: 9.181773930056456, strong: false, head: 179.99383544921875),
        G(i: 1449, t: 5028440, max: 11.187849736718503, min: 8.401830450129985, strong: true, head: 59.997798919677734),
        G(i: 1449, t: 5028980, max: 11.253381072690978, min: 8.386609309466472, strong: true, head: 59.997798919677734),
        G(i: 1476, t: 5029520, max: 11.253381072690978, min: 8.340181220537954, strong: true, head: 59.997798919677734),
        G(i: 1503, t: 5030060, max: 11.226159142925226, min: 8.340181220537954, strong: true, head: 59.997798919677734),
        G(i: 1529, t: 5030580, max: 11.277368631530523, min: 8.380668883632259, strong: true, head: 59.997798919677734),
        G(i: 1557, t: 5031140, max: 11.277368631530523, min: 8.34125535084839, strong: true, head: 59.997798919677734),
        G(i: 1584, t: 5031680, max: 11.209493937733725, min: 8.34125535084839, strong: true, head: 59.997798919677734),
        G(i: 1611, t: 5032220, max: 11.214478703000605, min: 8.369618202648207, strong: true, head: 59.997798919677734),
        G(i: 1638, t: 5032760, max: 11.214478703000605, min: 8.369618202648207, strong: true, head: 59.997798919677734),
        G(i: 1665, t: 5033300, max: 11.200449833850595, min: 8.373748002956553, strong: true, head: 59.997798919677734),
        G(i: 1692, t: 5033840, max: 11.200449833850595, min: 8.373748002956553, strong: true, head: 59.997798919677734),
    ]

    // MARK: - Kotlin 출력 (CHK 줄 — 두 판 같음)

    private static let checkpoints: [C] = [
        C(i: 149, moving: false, yaw: 0.0, accelStd: 0.03548163330011021, vertStd: 0.035037520452085615, turn: 0.0, lastVert: 9.809006731413112),
        C(i: 299, moving: true, yaw: 0.0, accelStd: 1.2820655701237873, vertStd: 1.2625117342702612, turn: 0.0, lastVert: 10.285244875649406),
        C(i: 449, moving: true, yaw: 0.0, accelStd: 1.2428378444067618, vertStd: 1.228975989935022, turn: 0.0, lastVert: 11.648498771160071),
        C(i: 599, moving: true, yaw: 0.0, accelStd: 1.2616039886412531, vertStd: 1.241132003205415, turn: 0.0, lastVert: 10.236917940782806),
        C(i: 749, moving: true, yaw: 59.99795109784122, accelStd: 1.2602310350876091, vertStd: 1.2369119811834692, turn: -119.99591067175514, lastVert: 9.35580092559452),
        C(i: 899, moving: false, yaw: 2.08444816962583E-8, accelStd: 0.034042268328639776, vertStd: 0.03872383187688229, turn: -179.99387142572624, lastVert: 9.82179667974375),
        C(i: 1049, moving: false, yaw: 2.08444816962583E-8, accelStd: 0.39470421552000146, vertStd: 0.3888492638777348, turn: -179.9938713631928, lastVert: 10.10825263322209),
        C(i: 1199, moving: true, yaw: 2.08444816962583E-8, accelStd: 0.4052583360683119, vertStd: 0.3987512544028805, turn: -179.99387130065935, lastVert: 10.046424964512212),
        C(i: 1349, moving: true, yaw: 200.0013257515669, accelStd: 0.8430052283156836, vertStd: 0.8301803601379631, turn: -579.9965043098413, lastVert: 9.099416073786946),
        C(i: 1499, moving: true, yaw: 1.0672170560610539E-4, accelStd: 1.0089086232215894, vertStd: 0.9923430990399618, turn: -779.9976125274097, lastVert: 10.557396422311744),
        C(i: 1649, moving: true, yaw: 1.0672170560610539E-4, accelStd: 0.9979302534462934, vertStd: 0.9794802047402235, turn: -779.9972923622929, lastVert: 9.76746847134057),
        C(i: 1799, moving: false, yaw: 1.0672170560610539E-4, accelStd: 0.03541803532998157, vertStd: 0.034935173318418104, turn: -779.9969721971761, lastVert: 9.781195338121801),
    ]
}
