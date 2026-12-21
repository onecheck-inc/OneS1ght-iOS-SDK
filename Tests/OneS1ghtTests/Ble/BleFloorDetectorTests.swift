//
//  BleFloorDetectorTests.swift
//  층 고르기 규칙 — 점수(3초 안 가장 센 세기) · 0.8 이상 · 2등의 1.5배 · 두 번 연속 · 20초 안 들리면 잃음.
//  세기 -40 dBm = 1.0점, -70 dBm = 0.5점. Android `BleFloorDetectorTest.kt` 와 같다.
//

import XCTest
@testable import OneS1ght

final class BleFloorDetectorTests: XCTestCase {

    private let none = BleFloorDetector.NONE

    /// 두 층, 층마다 기기 두 대.
    private func detector() -> BleFloorDetector { BleFloorDetector(anchorCounts: [2, 2]) }

    func testStrongFloorIsDecidedOnSecondWin() {
        let d = detector()
        d.onHit(floor: 0, anchor: 0, rssi: -40, nowMs: 100)
        XCTAssertEqual(none, d.evaluate(nowMs: 500), "한 번 이긴 것으로는 정하지 않는다")
        d.onHit(floor: 0, anchor: 0, rssi: -40, nowMs: 600)
        XCTAssertEqual(0, d.evaluate(nowMs: 1_000))
        XCTAssertEqual(0, d.current)
        XCTAssertEqual(1.0, d.scoreOf(0), accuracy: 1e-9)
    }

    func testOneWeakDeviceIsNotEnough() {
        let d = detector()
        for t in Int64(0)...10 {
            d.onHit(floor: 0, anchor: 0, rssi: -70, nowMs: t * 500)
            XCTAssertEqual(none, d.evaluate(nowMs: t * 500 + 400))
        }
        XCTAssertEqual(0.5, d.scoreOf(0), accuracy: 1e-9)
    }

    func testTwoWeakDevicesAddUp() {
        let d = detector()
        for t in Int64(0)...1 {
            d.onHit(floor: 0, anchor: 0, rssi: -70, nowMs: t * 500)
            d.onHit(floor: 0, anchor: 1, rssi: -70, nowMs: t * 500)
            d.evaluate(nowMs: t * 500 + 400)
        }
        XCTAssertEqual(0, d.current)
    }

    func testCloseFloorsAreNotDecided_untilOneClearlyWins() {
        let d = detector()
        for t in Int64(0)...5 {
            d.onHit(floor: 0, anchor: 0, rssi: -40, nowMs: t * 500) // 1.0
            d.onHit(floor: 1, anchor: 0, rssi: -46, nowMs: t * 500) // 0.9 — 1.5배가 안 된다
            XCTAssertEqual(none, d.evaluate(nowMs: t * 500 + 400))
        }
        // 다른 층 신호가 3초 넘게 끊기면 점수에서 빠진다
        for t in Int64(6)...14 {
            d.onHit(floor: 0, anchor: 0, rssi: -40, nowMs: t * 500)
            d.evaluate(nowMs: t * 500 + 400)
        }
        XCTAssertEqual(0, d.current)
    }

    func testKeepsFloorThroughShortSilence_losesItAfter20s() {
        let d = detector()
        d.onHit(floor: 0, anchor: 0, rssi: -40, nowMs: 0)
        d.evaluate(nowMs: 400)
        d.onHit(floor: 0, anchor: 0, rssi: -40, nowMs: 500)
        XCTAssertEqual(0, d.evaluate(nowMs: 900))

        XCTAssertEqual(0, d.evaluate(nowMs: 500 + 19_000), "19초 조용한 것으로는 놓지 않는다")
        XCTAssertEqual(none, d.evaluate(nowMs: 500 + 20_000))
    }

    func testSwitchesWhenOtherFloorWinsTwice() {
        let d = detector()
        d.onHit(floor: 0, anchor: 0, rssi: -40, nowMs: 0)
        d.evaluate(nowMs: 400)
        d.onHit(floor: 0, anchor: 0, rssi: -40, nowMs: 500)
        XCTAssertEqual(0, d.evaluate(nowMs: 900))

        // 층을 옮겼다 — 예전 층은 3초 뒤 점수에서 빠지고 새 층이 이긴다
        d.onHit(floor: 1, anchor: 0, rssi: -40, nowMs: 5_000)
        XCTAssertEqual(0, d.evaluate(nowMs: 5_400), "한 번 이긴 것으로는 안 바꾼다")
        d.onHit(floor: 1, anchor: 0, rssi: -40, nowMs: 5_500)
        XCTAssertEqual(1, d.evaluate(nowMs: 5_900))
    }

    func testIgnoresHitsOutsideTheRegisteredList() {
        let d = detector()
        d.onHit(floor: 5, anchor: 0, rssi: -40, nowMs: 0)
        d.onHit(floor: 0, anchor: 9, rssi: -40, nowMs: 0)
        d.onHit(floor: -1, anchor: 0, rssi: -40, nowMs: 0)
        d.evaluate(nowMs: 400)
        XCTAssertEqual(none, d.evaluate(nowMs: 900))
    }

    // ── 마스터(2026-12-19) ──

    /// 두 층: 0층은 기기 2대(마스터 0번), 1층은 기기 8대(마스터 0번).
    private func masterDetector(withMasters: Bool) -> BleFloorDetector {
        BleFloorDetector(
            anchorCounts: [2, 8],
            masters: withMasters ? [0, 0] : [BleFloorDetector.NONE, BleFloorDetector.NONE]
        )
    }

    /// 내 층(0층) 2대가 -62 dBm, 위층(1층) 8대가 -85 dBm 으로 들린다.
    private func hearUnevenFloors(_ d: BleFloorDetector) {
        for t in Int64(0)...3 {
            let at = t * 500
            for a in 0..<2 { d.onHit(floor: 0, anchor: a, rssi: -62, nowMs: at) }
            for a in 0..<8 { d.onHit(floor: 1, anchor: a, rssi: -85, nowMs: at) }
            d.evaluate(nowMs: at + 400)
        }
    }

    func testSumRule_leansToTheFloorWithMoreDevices() {
        // 마스터가 없으면 예전 규칙(합) — 2 × 0.633 = 1.27 < 8 × 0.25 = 2.0 → 위층으로 잘못 정한다(마스터가 필요한 이유).
        let d = masterDetector(withMasters: false)
        hearUnevenFloors(d)
        XCTAssertEqual(1, d.current)
        XCTAssertEqual(false, d.byMaster)
    }

    func testMasterRule_picksTheFloorWhoseMasterIsStrongest() {
        // 마스터끼리 겨룬다 — 0층 마스터 0.633 vs 1층 마스터 0.25 → 0층.
        let d = masterDetector(withMasters: true)
        hearUnevenFloors(d)
        XCTAssertEqual(0, d.current)
        XCTAssertEqual(true, d.byMaster)
    }

    func testFaintOtherFloorMaster_fallsBackToTheSumRule() {
        // 1층 마스터만 바닥 너머로 약하게(-90 dBm = 0.17) 들리고, 0층은 마스터가 아닌 기기 둘이 세다 → 합 규칙으로 0층.
        let d = BleFloorDetector(anchorCounts: [3, 3], masters: [2, 0])
        for t in Int64(0)...3 {
            let at = t * 500
            d.onHit(floor: 0, anchor: 0, rssi: -55, nowMs: at)
            d.onHit(floor: 0, anchor: 1, rssi: -58, nowMs: at)
            d.onHit(floor: 1, anchor: 0, rssi: -90, nowMs: at)
            d.evaluate(nowMs: at + 400)
        }
        XCTAssertEqual(false, d.byMaster)
        XCTAssertEqual(0, d.current)
    }

    func testWalkingUpstairs_switchesWhenTheNewMasterClearlyWins() {
        let d = masterDetector(withMasters: true)
        hearUnevenFloors(d)
        XCTAssertEqual(0, d.current)
        // 계단을 올라 1층 마스터가 -55 dBm, 0층 마스터가 -88 dBm 이 된다.
        for t in Int64(4)...11 { // 앞 층 세기가 3초 창에서 빠진 뒤 두 번 이겨야 바뀐다
            let at = t * 500
            d.onHit(floor: 0, anchor: 0, rssi: -88, nowMs: at)
            d.onHit(floor: 1, anchor: 0, rssi: -55, nowMs: at)
            d.evaluate(nowMs: at + 400)
        }
        XCTAssertEqual(1, d.current)
    }

    // ── 마스터가 일부 층에만 있다(2026-12-21 리뷰 ④) ──

    /// 1F(0층)는 마스터 없이 기기 8대가 세게, 2F(1층)는 마스터가 바닥 너머 -80 dBm(0.33 — 마스터 문턱 0.3 이상)으로 들린다.
    /// 마스터 없는 층이 들리므로 합 규칙이다 — 1F 8 × 0.67 = 5.3 vs 2F 0.33 → 1F.
    func testFloorWithoutAMasterIsHeard_usesTheSumRule() {
        let d = BleFloorDetector(anchorCounts: [8, 3], masters: [BleFloorDetector.NONE, 0])
        for t in Int64(0)...3 {
            let at = t * 500
            for a in 0..<8 { d.onHit(floor: 0, anchor: a, rssi: -60, nowMs: at) }
            d.onHit(floor: 1, anchor: 0, rssi: -80, nowMs: at)
            d.evaluate(nowMs: at + 400)
        }
        XCTAssertEqual(false, d.byMaster)
        XCTAssertEqual(0, d.current)
    }

    /// 마스터 없는 층이 등록돼 있어도 들리지 않으면(합 0) 마스터끼리 겨룬다 — 예전과 같다.
    func testFloorWithoutAMasterIsNotHeard_mastersStillDecide() {
        let d = BleFloorDetector(anchorCounts: [2, 8, 4], masters: [0, 0, BleFloorDetector.NONE])
        hearUnevenFloors(d)
        XCTAssertEqual(true, d.byMaster)
        XCTAssertEqual(0, d.current)
    }

    /// 모든 층이 마스터를 가졌으면 예전과 한 자리도 다르지 않다 — 같은 소리에 같은 점수·같은 층.
    func testEveryFloorHasAMaster_sameAsBefore() {
        let d = masterDetector(withMasters: true)
        hearUnevenFloors(d)
        XCTAssertEqual(true, d.byMaster)
        XCTAssertEqual(0, d.current)
        XCTAssertEqual((-62.0 + 100.0) / 60.0, d.scoreOf(0), accuracy: 1e-9)
        XCTAssertEqual((-85.0 + 100.0) / 60.0, d.scoreOf(1), accuracy: 1e-9)
    }
}
