//
//  BlePositionTrackerTests.swift
//  전파지도 + 들리는 세기 + 움직임 → 좌표. 지어낸 방([RadioMapFixture])에서, 어떤 자리의 세기를 들려 주면
//  그 자리 근처 좌표가 나오는지를 본다. 실제 장소의 정확도를 재는 테스트가 아니다. Android `BlePositionTrackerTest.kt` 와 같다.
//

import XCTest
@testable import OneS1ght

final class BlePositionTrackerTests: XCTestCase {

    private let map = RadioMapFixture.map()
    private let motion = FakeMotion()
    private lazy var tracker = BlePositionTracker(map: map, motion: motion)
    private var now: Int64 = 10_000

    /// 칸 좌표 ([x], [y]) 에 있을 때 들릴 세기를 네 기기 모두에서 한 번씩 들려 준다.
    private func hearAt(_ x: Double, _ y: Double) {
        for d in RadioMapFixture.devices {
            tracker.onPacket(anchorIndex: map.anchorIndex(d.id), atMs: now, rssi: RadioMapFixture.rssiAt(d, x, y), nowMs: now)
        }
    }

    /// 0.1초씩 [ms] 동안 돌린다. 0.2초마다 ([x], [y]) 의 세기를 들려 준다. - Returns: 마지막 좌표
    private func standAt(_ x: Double, _ y: Double, _ ms: Int64) -> BlePositionTracker.Fix? {
        var last: BlePositionTracker.Fix?
        var tickNo = 0
        let until = now + ms
        while now < until {
            if tickNo % 2 == 0 { hearAt(x, y) }
            now += BlePositionTracker.tickMs
            last = tracker.tick(nowMs: now)
            tickNo += 1
        }
        return last
    }

    func testStartHandsTheCompassValueToTheMotionSource() throws {
        tracker.start()
        XCTAssertEqual(1, motion.starts)
        XCTAssertEqual(90.0, try XCTUnwrap(motion.compassOffsetDeg), accuracy: 1e-9)

        tracker.stop()
        XCTAssertEqual(1, motion.stops)
    }

    func testNoSignal_noPosition() {
        tracker.start()
        var last: BlePositionTracker.Fix?
        for _ in 0..<50 {
            now += BlePositionTracker.tickMs
            last = tracker.tick(nowMs: now)
        }
        XCTAssertNil(last, "아무것도 안 들리면 좌표를 지어내지 않는다")
        XCTAssertEqual(0, tracker.lastPacketMs)
    }

    func testStandingStill_settlesNearThePlaceWhoseSignalIsHeard_inFloorPlanCoordinates() throws {
        tracker.start()
        let fix = try XCTUnwrap(standAt(6.5, 1.5, 20_000))

        let error = hypot(fix.x - (6.5 + RadioMapFixture.offsetX), fix.y - (1.5 + RadioMapFixture.offsetY))
        XCTAssertTrue(error < 1.0, "들려 준 자리에서 \(String(format: "%.2f", error)) m 떨어진 좌표가 나왔다")
        XCTAssertTrue((now - 500)...now ~= tracker.lastPacketMs, "마지막으로 들린 때를 기억한다")
    }

    func testWalkingAcrossTheRoom_followsTheWalk() throws {
        tracker.start()
        let begin = try XCTUnwrap(standAt(1.5, 2.5, 15_000))
        XCTAssertTrue(begin.x < 3.0 + RadioMapFixture.offsetX, "왼쪽에서 시작한다(x=\(begin.x))")

        // 오른쪽(90°)으로 0.5초에 0.6 m 씩 5 m 를 걷는다 — 걷는 자리의 세기도 같이 들려 준다.
        var x = 1.5
        var last: BlePositionTracker.Fix?
        var tickNo = 0
        while x < 6.5 {
            if tickNo % 5 == 0 {
                x += 0.6
                motion.step(atMs: now, lengthM: 0.6, headingDeg: 90.0)
            }
            if tickNo % 2 == 0 { hearAt(x, 2.5) }
            now += BlePositionTracker.tickMs
            last = tracker.tick(nowMs: now)
            tickNo += 1
        }
        motion.moving = false
        let end = try XCTUnwrap(standAt(x, 2.5, 10_000) ?? last)

        XCTAssertTrue(end.x > begin.x + 3.0, "오른쪽으로 옮겨 갔다(x=\(end.x))")
        let error = hypot(end.x - (x + RadioMapFixture.offsetX), end.y - (2.5 + RadioMapFixture.offsetY))
        XCTAssertTrue(error < 1.5, "걸어간 자리에서 \(String(format: "%.2f", error)) m 떨어진 좌표가 나왔다")
    }

    func testOutOfRangeSignalStrengthIsIgnored() {
        tracker.start()
        tracker.onPacket(anchorIndex: 0, atMs: now, rssi: 127, nowMs: now) // 세기 모름
        tracker.onPacket(anchorIndex: 0, atMs: now, rssi: 0, nowMs: now)
        tracker.onPacket(anchorIndex: -1, atMs: now, rssi: -50, nowMs: now) // 계산에 없는 기기
        tracker.onPacket(anchorIndex: 99, atMs: now, rssi: -50, nowMs: now)

        XCTAssertEqual(0, tracker.lastPacketMs)
    }
}
