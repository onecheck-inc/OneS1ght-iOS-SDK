//
//  BleCrashSafetyTests.swift
//  SDK 는 남의 앱 안에서 돈다 — 서버·스캔·센서가 이상한 값을 줘도 BLE 측위는 멈출 수 있지만 앱은 죽지 않는다(2026-12-21 사용자).
//  지어낸 이상값(칸 0개 · 기기 0대 · 아주 큰 칸 번호 · 세기 극단값 · 배열 길이 불일치 · 나침반 NaN · 터무니없는 칸 좌표 ·
//  숫자가 아니거나 끝과 끝을 오가는 센서 시각 · 짧은 회전 행렬 · 계산 안의 약속이 깨진 값)을 넣어 끝까지 도는지 본다.
//  값은 전부 지어낸 것이다.
//

import XCTest
@testable import OneS1ght

final class BleCrashSafetyTests: XCTestCase {

    private func outcome(_ res: ResRadioMap) -> BleRadioMap.Outcome {
        BleRadioMap.from(res, anchors: RadioMapFixture.anchors())
    }

    private func reason(_ res: ResRadioMap) -> String? {
        if case .unusable(let reason) = outcome(res) { return reason }
        return nil
    }

    /// 지도를 만들고 그 지도로 계산을 20초 돌려 본다 — 좌표가 나오든 안 나오든 끝까지 돌면 된다.
    private func runTracker(_ map: BleRadioMap) {
        let motion = FakeMotion()
        let tracker = BlePositionTracker(map: map, motion: motion)
        tracker.start()
        var now: Int64 = 10_000
        for n in 0..<200 {
            if n % 2 == 0 {
                for d in RadioMapFixture.devices {
                    tracker.onPacket(anchorIndex: map.anchorIndex(d.id), atMs: now, rssi: RadioMapFixture.rssiAt(d, 3.5, 2.5), nowMs: now)
                }
            }
            now += BlePositionTracker.tickMs
            _ = tracker.tick(nowMs: now)
        }
        tracker.stop()
    }

    private func cell(_ c: RadioMapCell, gridNo: Int? = nil, x1: Double? = nil, cx: Double? = nil) -> RadioMapCell {
        RadioMapCell(gridNo: gridNo ?? c.gridNo, gridX: c.gridX, gridY: c.gridY, x0: c.x0, x1: x1 ?? c.x1, y0: c.y0, y1: c.y1,
                     cx: cx ?? c.cx, cy: c.cy, status: c.status, scanCount: c.scanCount)
    }

    // MARK: - 개수가 0

    func testNoCells_isUnusable() {
        XCTAssertEqual(reason(RadioMapFixture.response(cells: [], devices: [])), "cells=0")
    }

    func testNoDevices_isUnusable() {
        let r = reason(RadioMapFixture.response(devices: []))
        XCTAssertNotNil(r)
        XCTAssertTrue(r?.hasPrefix("devices=0") ?? false, r ?? "")
    }

    // MARK: - 칸 번호

    /// 칸 번호가 정수 끝에 붙어 있어도 — 예전엔 칸 번호 × 10 이 넘쳐 앱이 멈췄다.
    func testHugeAndNegativeGridNumbers_buildAMap() throws {
        for base in [Int.max - 100, Int.min + 1] {
            let cells = RadioMapFixture.cells().map { cell($0, gridNo: base + $0.gridNo) }
            let res = RadioMapFixture.response(cells: cells)
            guard case .ready(let map) = outcome(res) else { return XCTFail("칸 번호만 바꾼 지도는 쓸 수 있어야 한다") }
            XCTAssertEqual(map.index.cellCount, RadioMapFixture.cells().count - 1)
            runTracker(map)
        }
    }

    /// 기기 수집값이 없는 칸 번호·이상한 회차를 가리켜도 그 줄만 버린다.
    func testDeviceRowsPointingAtUnknownCellsOrRounds_areDropped() throws {
        let devices = RadioMapFixture.devices.map { d -> RadioMapDevice in
            let base = RadioMapFixture.device(d)
            return RadioMapDevice(anchorId: base.anchorId, mac: base.mac,
                                  gridNo: base.gridNo + [Int.max, Int.min, -1, 0],
                                  round: base.round + [1, 9, Int.min, Int.max],
                                  rssi: base.rssi + [-60, -60, -60, -60],
                                  rssiMin: base.rssiMin + [nil, nil, nil, nil], rssiMax: base.rssiMax + [nil, nil, nil, nil],
                                  hitCount: base.hitCount + [10, 10, 10, 10])
        }
        guard case .ready(let map) = outcome(RadioMapFixture.response(devices: devices)) else { return XCTFail("쓸 수 있어야 한다") }
        runTracker(map)
    }

    // MARK: - 세기 극단값

    func testExtremeSignalValues_doNotCrash() {
        let devices = RadioMapFixture.devices.map { d -> RadioMapDevice in
            let base = RadioMapFixture.device(d)
            let n = base.rssi.count
            return RadioMapDevice(anchorId: base.anchorId, mac: base.mac, gridNo: base.gridNo, round: base.round,
                                  rssi: (0..<n).map { i in [Int.min, Int.max, -120, -1, 0, base.rssi[i]][i % 6] },
                                  rssiMin: (0..<n).map { i in i % 3 == 0 ? Int.min : (i % 3 == 1 ? Int.max : nil) },
                                  rssiMax: (0..<n).map { i in i % 3 == 0 ? Int.max : (i % 3 == 1 ? Int.min : nil) },
                                  hitCount: (0..<n).map { i in [Int.max, Int.min, 0, 4, 10][i % 5] })
        }
        if case .ready(let map) = outcome(RadioMapFixture.response(devices: devices)) { runTracker(map) }
    }

    /// 스캔이 극단 세기를 줘도 계산기는 그 광고를 버린다.
    func testExtremeScanSignalValues_areIgnoredByTheTracker() {
        let map = RadioMapFixture.map()
        let tracker = BlePositionTracker(map: map, motion: FakeMotion())
        tracker.start()
        for rssi in [Int.min, Int.max, 0, 127, -121] {
            tracker.onPacket(anchorIndex: 0, atMs: 10_000, rssi: rssi, nowMs: 10_000)
            tracker.onPacket(anchorIndex: Int.max, atMs: 10_000, rssi: -60, nowMs: 10_000)
            tracker.onPacket(anchorIndex: Int.min, atMs: 10_000, rssi: -60, nowMs: 10_000)
        }
        XCTAssertNil(tracker.tick(nowMs: 10_100))
        XCTAssertEqual(tracker.lastPacketMs, 0, "범위 밖 세기·번호는 받지 않는다")
    }

    // MARK: - 배열 길이 불일치

    func testDeviceArraysOfDifferentLengths_useTheShortest() {
        let devices = RadioMapFixture.devices.map { d -> RadioMapDevice in
            let base = RadioMapFixture.device(d)
            return RadioMapDevice(anchorId: base.anchorId, mac: base.mac,
                                  gridNo: base.gridNo + [1, 2, 3], round: Array(base.round.dropLast(5)), rssi: base.rssi,
                                  rssiMin: Array(base.rssiMin.prefix(3)), rssiMax: [], hitCount: base.hitCount + [10])
        }
        if case .ready(let map) = outcome(RadioMapFixture.response(devices: devices)) { runTracker(map) }
    }

    // MARK: - 나침반 · 칸 크기 · 칸 좌표

    /// 나침반 값이 숫자가 아니어도 지도는 쓰고, 계산기는 나침반 없이 돈다.
    func testCompassNaN_mapIsUsable_andTrackingRuns() throws {
        let res = RadioMapFixture.response(compassDeg: .nan)
        guard case .ready(let map) = outcome(res) else { return XCTFail("쓸 수 있어야 한다") }
        XCTAssertTrue(map.compassDeg?.isNaN ?? false)
        runTracker(map)
    }

    func testGridSizeThatIsNotANumberOrAbsurd_isUnusable() {
        for size in [Double.nan, .infinity, -1, 0, 1_000] {
            XCTAssertEqual(reason(RadioMapFixture.response(gridSizeM: size)), "grid size", "\(size)")
        }
    }

    /// 칸 좌표가 숫자가 아니거나 터무니없으면 그 층은 층만 알린다 — 벽 판정이 칸 넓이만큼 메모리를 쓰다 앱이 죽지 않게.
    func testAbsurdCellGeometry_isUnusable() throws {
        let base = RadioMapFixture.cells()
        let blockedIndex = try XCTUnwrap(base.firstIndex { $0.status == "BLOCKED" })
        let cases: [(Int, Double?, Double?)] = [
            (blockedIndex, 1e9, nil),         // 막힌 칸 한 변이 1,000,000 km
            (0, .infinity, nil),
            (0, nil, .nan),
            (0, nil, 50_000),                 // 중심이 50 km 밖
        ]
        // 수집값은 멀쩡한 칸으로 만든다(테스트 도구의 세기 계산은 NaN 을 못 다룬다) — 칸 좌표만 망가뜨린다.
        let devices = RadioMapFixture.devices.map { RadioMapFixture.device($0, cells: base) }
        for (i, x1, cx) in cases {
            var cells = base
            cells[i] = cell(cells[i], x1: x1, cx: cx)
            XCTAssertEqual(reason(RadioMapFixture.response(cells: cells, devices: devices)), "cell bounds",
                           "\(i) \(String(describing: x1)) \(String(describing: cx))")
        }
    }

    // MARK: - 센서 시각

    func testSensorTimeThatIsNotANumber_doesNotCrash() {
        XCTAssertEqual(BleClock.ms(fromUptime: .nan), 0)
        XCTAssertEqual(BleClock.ms(fromUptime: .infinity), 0)
        XCTAssertEqual(BleClock.ms(fromUptime: -.infinity), 0)
        // Int64 끝값이 아니라 ±2^53 으로 접는다 — 다음 시각과의 차가 넘치지 않게(아래 testExtremeSensorTimes).
        XCTAssertEqual(BleClock.ms(fromUptime: 1e300), BleClock.limitMs)
        XCTAssertEqual(BleClock.ms(fromUptime: -1e300), -BleClock.limitMs)
        XCTAssertEqual(BleClock.ms(fromUptime: 1e17), BleClock.limitMs)
        XCTAssertEqual(BleClock.ms(fromUptime: 9e12), 9_000_000_000_000_000)
        XCTAssertEqual(BleClock.ms(fromUptime: 12.3456), 12_346)
    }

    /// 센서 시각이 아주 크거나(1e300 초) 아주 작거나(−1e300 초) 거꾸로 가도 걸음 추적은 돈다 — 예전엔 그런 시각을 Int64 끝값으로
    /// 접어, 다음 시각과의 차(ms)를 셀 때(회전 각속도 · 걸음 간격) 정수가 넘쳐 앱이 멈췄다.
    func testExtremeSensorTimes_doNotCrashMotionTracking() {
        let weird: [TimeInterval] = [-1e300, 1e300, .nan, -.infinity, 0, -1, 1e17, -1e17, 9.3e15, -9.3e15]
        let t = CoreMotionPdrTracker(clock: { 1_000 }, sensorsForTesting: (game: true, mag: true))
        t.start(compassOffsetDeg: 30, sparseFastEntry: false)
        for (k, s) in WalkTrace.samples().enumerated() {
            // 걷는 기록의 시각을 군데군데 터무니없는 값으로 바꾼다.
            let tMs = k % 7 == 3 ? BleClock.ms(fromUptime: weird[(k / 7) % weird.count]) : s.tMs
            t.onGameRotation(tMs: tMs, r: s.r)
            t.onMagRotation(tMs: tMs, r: s.r, accuracyDeg: .nan)
            t.onAccelerometer(tMs: tMs, ax: s.ax, ay: s.ay, az: s.az)
        }
        _ = t.drainSteps()
        _ = t.isMoving(nowMs: 10_000)

        // 걸음 판정기에 끝과 끝을 번갈아 넣는다 — 방향 각 · 회전 행렬 · 가속도.
        let det = StepDetector()
        let r = MotionPoses.androidR(headingDeg: 10, pitchDeg: 30)
        for s in weird + weird.reversed() + weird {
            let tMs = BleClock.ms(fromUptime: s)
            det.onYaw(tMs: tMs, yawDeg: s.isFinite ? s.truncatingRemainder(dividingBy: 360) : 10)
            det.onRotation(tMs: tMs, r: r)
            _ = det.onAccel(tMs: tMs, ax: 0, ay: 0, az: 9.8, r: nil, mapHeadingDeg: 0, rawGyroDeg: 0)
        }
        _ = det.isMoving(nowMs: 10_000)
    }

    /// 회전 행렬이 9칸보다 짧게 와도 그 샘플만 버린다 — 예전엔 9칸을 읽다 앱이 멈췄다.
    func testShortRotationMatrix_isIgnored() {
        let t = CoreMotionPdrTracker(clock: { 1_000 }, sensorsForTesting: (game: true, mag: true))
        t.start(compassOffsetDeg: 30, sparseFastEntry: false)
        t.onGameRotation(tMs: 1_000, r: [1, 0, 0])
        t.onMagRotation(tMs: 1_000, r: [], accuracyDeg: .nan)
        t.onAccelerometer(tMs: 1_020, ax: 0, ay: 0, az: 9.8)
        XCTAssertFalse(t.hasHeading, "버린 샘플로 방향을 정하지 않는다")
        t.onGameRotation(tMs: 1_040, r: MotionPoses.androidR(headingDeg: 10, pitchDeg: 30))
        XCTAssertEqual(t.gyroHeadingDeg, 10, accuracy: 1e-3)
    }

    // MARK: - 계산 안의 약속(다른 파일이 지키는 것)이 깨져도

    /// 한 번의 관측에 같은 기기가 여러 번 들어와도(기기 수보다 많이) 칸 점수·방향 찾기가 자리 밖을 쓰지 않는다 —
    /// 예전엔 기기 수만큼 만든 자리에 그 수를 넘겨 써 앱이 멈췄다. (지금은 BlePositionTracker 가 기기마다 한 번만 담는다.)
    func testObservationWithMoreEntriesThanAnchors_doesNotCrash() {
        let index = RadioMapFixture.map().index
        let engine = GridHmmEngine(index: index)
        let lock = HeadingAutoLock(engine: engine)
        let obs = Observation(ble: Array(repeating: (anchor: 0, dbm: -60.0), count: index.anchorCount + 3)
            + [(anchor: 1, dbm: -70.0), (anchor: 1, dbm: -70.0)])
        for confirmed in [false, true] {
            let est = engine.tick(dispX: 0, dispY: 0, motion: .walking, headingDeg: 0, headingConfirmed: confirmed, obs: obs)
            XCTAssertTrue(est.x.isFinite)
        }
        _ = lock.tick(rawDx: 0.6, rawDy: 0, stepLenThisTick: 0.6, rawGyroDeg: 0, isStationary: false, obs: obs,
                      settings: engine.settings)
    }

    /// 고른 칸 번호가 지도 밖이면 다듬기는 그 칸을 읽지 않고 숫자가 아닌 좌표를 낸다(provider 가 그 층의 좌표만 끈다) —
    /// 예전엔 「번호가 표 밖이면」 갈래에서 그 칸을 읽어 앱이 멈췄다.
    func testStabilizerWithPeakOutsideTheMap_returnsNonFinite() {
        let index = RadioMapFixture.map().index
        let belief = [Double](repeating: 1.0 / Double(index.cellCount), count: index.cellCount)
        for peak in [-1, index.cellCount, Int.max, Int.min] {
            let stabilizer = PositionStabilizer(index: index)
            let est = Estimate(x: 1, y: 1, rawX: 1, rawY: 1, peakIndex: peak, gridNo: 0, gridX: 0, gridY: 0,
                               confidence: 0.5, bleUsed: 3, initialized: true)
            let out = stabilizer.apply(est, belief: belief, motion: .walking)
            XCTAssertFalse(out.x.isFinite, "\(peak)")
            XCTAssertFalse(out.y.isFinite, "\(peak)")
        }
    }

    /// 같은 신호원 묶음 표가 기기 수와 다르게 와도 튐 막기는 기기마다 한 묶음으로 본다 — 예전엔 표 밖을 읽어 앱이 멈췄다.
    func testCoexGuardWithShortDeviceGroups_doesNotCrash() {
        var out: [(Int, Int64, Int)] = []
        let guardFilter = BleCoexGuard(anchorCount: 3, deviceOf: [0]) { out.append(($0, $1, $2)) }
        var now: Int64 = 10_000
        for _ in 0..<3 {
            for ai in 0..<3 { guardFilter.onPacket(ai, now, -80) }
            now += 100
        }
        // 기기 0·1 이 함께 튄다 — 여럿이 튐(주변 스캔 잡음)인지 볼 때 두 기기의 묶음을 견준다.
        guardFilter.onPacket(0, now, -40)
        guardFilter.onPacket(1, now, -40)
        XCTAssertEqual(guardFilter.externalBursts, 1)
        XCTAssertEqual(out.count, 9)
    }
}

// MARK: - provider (스캔이 준 이상값)

@MainActor
final class BleProviderCrashSafetyTests: XCTestCase {

    /// 스캔 세기 극단값 · 빈 이름 · 이상한 광고 데이터가 와도 층 판정은 그대로 돈다.
    func testExtremeAdverts_doNotCrashTheProvider() {
        let ticker = ManualBleTicker()
        let scanner = FakeBleScanner(clock: { ticker.now })
        let floors = [BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
            BleAnchor(id: 1, name: "A", mac: "02:00:00:00:03:01"), BleAnchor(id: 2, name: "", mac: "02:00:00:00:03:02")])]
        let p = BleFloorProvider(anchors: { floors }, scanner: scanner, ticker: ticker, nowMs: { ticker.now })
        let recorder = BleRecorder()
        p.delegate = recorder
        p.start()
        for _ in 0..<10 {
            for rssi in [Int.min, Int.max, 0, -127] { scanner.hear("02:00:00:00:03:01", rssi: rssi) }
            scanner.hear(name: "", rssi: -50, peripheral: UUID())
            scanner.hear(name: "A", rssi: Int.min, peripheral: UUID())
            scanner.hearAdvert(BleAdvert(address: "zz", name: nil, dataBlocks: [Data(), Data([0x01]), Data(repeating: 0xFF, count: 64)],
                                         rssi: -50, atMs: ticker.now))
            ticker.advance(500)
        }
        XCTAssertTrue(p.isRunning)
    }
}
