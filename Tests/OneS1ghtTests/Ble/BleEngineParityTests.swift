//
//  BleEngineParityTests.swift
//  iOS 좌표 계산이 Android 엔진과 같은 수를 내는지 본다.
//
//  기대값(`AndroidGolden`)은 Android 엔진(onesight-android `ble/`, 커밋 007f571)을 JVM 에서 그대로 돌려 뽑은 것이다 —
//  같은 지도·같은 세기·같은 걸음을 넣고, 0.1초마다 나온 좌표의 합과 열 번째마다의 좌표를 적었다.
//  · 작은 방: Android BlePositionTrackerTest 의 두 장면(서 있기·걷기) + 튀는 세기·걸음 없는 흔들림.
//  · 큰 방: 벽·기둥, 칸 1.2 m(반경이 늘어난다), 기기 21대(그중 TV 이름 하나·바로 옆에 붙은 쌍 하나), 등록 안 된 수집 기기,
//    빈 주소, 같은 기기의 두 번째 주소 — 걷기(나침반 값 있음)와 걸으면서 방향 찾기(나침반 값 없음, 센서가 37° 돌아감).
//  · Java HashMap 이 기기 번호를 도는 순서.
//  sin·cos·exp·log10 은 JVM 과 Apple libm 이 끝자리 하나쯤 다를 수 있어 좌표는 1e-9 m 안에서 같으면 같다고 본다.
//

import XCTest
@testable import OneS1ght

final class BleEngineParityTests: XCTestCase {

    // MARK: - 장면 도구 (Android 골든 뽑기 코드와 줄마다 같다)

    struct Trace {
        let ticks: Int
        let nils: Int
        let sumX: Double
        let sumY: Double
        let samples: [(Double, Double)?]
    }

    struct AnchorRow {
        let mac: String
        let name: String
        let weight: Double
        let isTv: Bool
        let coverageCells: Int
        let meanRssi: Double
        let floorRssi: Double
    }

    struct CorrelationRow {
        let nameA: String
        let nameB: String
        let r: Double
        let downWeighted: Bool
    }

    struct GraphDigest: Equatable {
        let count: Int64
        let hash: Int64
    }

    struct MotionOutcome {
        let offset: Double
        let lockedOffset: Double
        let corrections: Int
        let trajectoryConfirms: Int
        let confirmed: Bool
    }

    /// 같은 씨앗이면 Android 와 같은 잡음(-3~3 dB)을 낸다.
    final class Lcg {
        private var s: UInt64
        init(_ seed: UInt64) { s = seed }
        func next() -> Int {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return Int((s >> 33) % 7) - 3
        }
    }

    final class Rec {
        var tick = 0
        var nils = 0
        var sumX = 0.0
        var sumY = 0.0
        var samples: [(Double, Double)?] = []
        func add(_ f: BlePositionTracker.Fix?) {
            if let f {
                sumX += f.x
                sumY += f.y
            } else {
                nils += 1
            }
            if tick % 10 == 9 { samples.append(f.map { ($0.x, $0.y) }) }
            tick += 1
        }
    }

    final class Run {
        let map: BleRadioMap
        let tracker: BlePositionTracker
        let rec = Rec()
        var now: Int64 = 10_000
        var tickNo = 0
        init(map: BleRadioMap, motion: MotionSource) {
            self.map = map
            tracker = BlePositionTracker(map: map, motion: motion)
        }
        func tick() {
            now += BlePositionTracker.tickMs
            rec.add(tracker.tick(nowMs: now))
            tickNo += 1
        }
    }

    enum Big {
        static let cols = 20
        static let rows = 12
        static let g = 1.2
        static let ox = 2.0
        static let oy = -1.0

        static func blocked(_ gx: Int, _ gy: Int) -> Bool { (gx == 10 && gy <= 8) || (gx == 4 && gy == 6) }

        struct Dev {
            let id: Int64
            let mac: String
            let x: Double
            let y: Double
        }

        // ⚠️ 한 식으로 쓰면 CI(macos-26) 컴파일러가 타입을 제때 못 정한다("unable to type-check … in reasonable time").
        //    값 계산 순서(왼쪽부터 더하기)는 그대로 — JVM 골든 값과 같은 비트가 나와야 한다.
        static let devs: [Dev] = {
            var out: [Dev] = []
            for k in 0..<20 {
                let col: Double = Double((k * 7) % cols)
                let row: Double = Double((k * 5) % rows)
                let x: Double = ox + col * g + 0.3
                let y: Double = oy + row * g + 0.2
                let mac: String = "02:00:00:00:01:" + String(format: "%02X", k)
                out.append(Dev(id: 100 + Int64(k), mac: mac, x: x, y: y))
            }
            let lastX: Double = ox + 0.3 + 0.1
            let lastY: Double = oy + 0.2
            out.append(Dev(id: 120, mac: "02:00:00:00:01:14", x: lastX, y: lastY))
            return out
        }()

        static func model(_ d: Dev, _ x: Double, _ y: Double, _ headingDeg: Double) -> Double {
            let dist = hypot(x - d.x, y - d.y).kCoerceAtLeast(0.5)
            let b = KMath.toDegrees(atan2(d.x - x, d.y - y))
            return -40.0 - 25.0 * log10(dist) + 3.0 * cos(KMath.toRadians(b - headingDeg))
        }

        static func cells() -> [RadioMapCell] {
            (0..<rows).flatMap { gy in
                (0..<cols).map { gx in
                    let gridNo = gy * cols + gx + 1
                    let x0 = ox + Double(gx) * g
                    let y0 = oy + Double(gy) * g
                    let b = blocked(gx, gy)
                    return RadioMapCell(gridNo: gridNo, gridX: gx, gridY: gy, x0: x0, x1: x0 + g, y0: y0, y1: y0 + g,
                                        cx: x0 + g / 2, cy: y0 + g / 2, status: b ? "BLOCKED" : "DONE", scanCount: b ? 0 : 4)
                }
            }
        }

        static func device(_ d: Dev, _ k: Int, limit: Int = Int.max, mac: String? = nil, anchorId: Int64? = nil) -> RadioMapDevice {
            var gridNo: [Int] = []
            var round: [Int] = []
            var rssi: [Int] = []
            var mn: [Int?] = []
            var mx: [Int?] = []
            var hit: [Int] = []
            for c in cells() {
                if c.status == "BLOCKED" { continue }
                for r in 1...4 {
                    if gridNo.count >= limit { break }
                    let v = RadioMapFixture.kotlinRoundToInt(model(d, c.cx, c.cy, Double(r - 1) * 90.0))
                    gridNo.append(c.gridNo)
                    round.append(r)
                    rssi.append(v)
                    let nul = (c.gridNo + r + k) % 7 == 0
                    mn.append(nul ? nil : v - 3)
                    mx.append(nul ? nil : v + 1 + c.gridNo % 3)
                    hit.append(6 + (c.gridNo + k) % 5)
                }
            }
            return RadioMapDevice(anchorId: anchorId ?? d.id, mac: mac ?? d.mac, gridNo: gridNo, round: round, rssi: rssi,
                                  rssiMin: mn, rssiMax: mx, hitCount: hit)
        }

        static func response(_ compass: Double?, deviceLimit: Int = Int.max) -> ResRadioMap {
            let shadow = device(devs[2], 2, limit: 40, mac: "02:00:00:00:01:F2")
            let real = devs.prefix(deviceLimit).enumerated().map { k, d in device(d, k) }
            let stranger = device(Dev(id: 999, mac: "02:00:00:00:09:99", x: 10.0, y: 5.0), 21)
            let blank = device(devs[1], 1, limit: 8, mac: "  ")
            let devices = deviceLimit == Int.max ? [shadow] + real + [stranger, blank] : real
            return ResRadioMap(buildingId: "b", floorId: "9", hasMap: true, version: 1, sparse: false, gridSizeM: g,
                               mapNorthCompassDeg: compass, offsetX: 3.0, offsetY: -2.0, cells: cells(), devices: devices)
        }

        static func anchors() -> [BleAnchor] {
            devs.enumerated().map { k, d in BleAnchor(id: d.id, name: k == 3 ? "Lobby [TV] 3" : "Big \(d.id)", mac: d.mac) }
        }

        static func map(_ compass: Double?) -> BleRadioMap {
            guard case .ready(let map) = BleRadioMap.from(response(compass), anchors: anchors()) else {
                fatalError("big map must be usable")
            }
            return map
        }
    }

    /// 센서 방향이 도면보다 [gyroMinusMap] 만큼 돌아간 폰 — 나침반 값 없이 걸으면서 방향을 찾는다.
    final class OffsetMotion: MotionSource {
        private let gyroMinusMap: Double
        var offset = 0.0
        var moving = false
        var lockedOffset = Double.nan
        var corrections = 0
        var trajectoryConfirms = 0
        var hasHeading = true
        var gyroHeadingDeg = 0.0
        var mapHeadingDeg: Double { RadioMapIndex.norm360(gyroHeadingDeg + offset) }
        var headingConfirmed = false
        var lastStepMs: Int64 = 0
        var pdrX = 0.0
        var pdrY = 0.0
        private var pending: [StepEvent] = []

        init(gyroMinusMap: Double) { self.gyroMinusMap = gyroMinusMap }

        func step(atMs: Int64, lengthM: Double, trueHeadingDeg: Double) {
            moving = true
            gyroHeadingDeg = RadioMapIndex.norm360(trueHeadingDeg + gyroMinusMap)
            lastStepMs = atMs
            let mh = mapHeadingDeg
            pdrX += lengthM * sin(KMath.toRadians(mh))
            pdrY += lengthM * cos(KMath.toRadians(mh))
            pending.append(StepEvent(timeMs: atMs, lengthM: lengthM, mapHeadingDeg: mh, rawGyroDeg: gyroHeadingDeg))
        }

        func start(compassOffsetDeg: Double?, sparseFastEntry: Bool) {}
        func stop() {}
        func drainSteps() -> [StepEvent] {
            defer { pending.removeAll() }
            return pending
        }
        func isMoving(nowMs: Int64) -> Bool { moving }
        func applyHeadingCorrection(_ deg: Double) {
            offset += deg
            corrections += 1
        }
        func confirmHeadingAuto(newOffsetDeg: Double) {
            offset = newOffsetDeg
            headingConfirmed = true
            lockedOffset = newOffsetDeg
        }
        func confirmHeadingByTrajectory() {
            headingConfirmed = true
            trajectoryConfirms += 1
        }
    }

    private func hearBig(_ run: Run, _ x: Double, _ y: Double, _ heading: Double, _ rng: Lcg) {
        for (k, d) in Big.devs.enumerated() {
            if hypot(x - d.x, y - d.y) > 12.0 { continue }
            let v = RadioMapFixture.kotlinRoundToInt(Big.model(d, x, y, heading)) + rng.next()
            run.tracker.onPacket(anchorIndex: run.map.anchorIndex(d.id), atMs: run.now - Int64(k % 3) * 30, rssi: v, nowMs: run.now)
        }
    }

    /// 큰 방 길 — 서 있기 · 북 · 동(벽 틈) · 남 · 서 있기. step 은 (시각, 길이, 참 방향).
    private func walkBig(_ run: Run, _ rng: Lcg, step: (Int64, Double, Double) -> Void, stop: () -> Void) {
        var x = 5.0
        var y = 2.0
        var heading = 0.0
        for _ in 0..<80 {
            if run.tickNo % 2 == 0 { hearBig(run, x, y, heading, rng) }
            run.tick()
        }
        let waypoints: [(Double, Double)] = [(5.0, 11.6), (23.0, 11.6), (23.0, 2.0)]
        for (tx, ty) in waypoints {
            let sx = x
            let sy = y
            let len = hypot(tx - sx, ty - sy)
            let nSteps = KMath.toInt(ceil(len / 0.65))
            let stepLen = len / Double(nSteps)
            heading = RadioMapIndex.norm360(KMath.toDegrees(atan2(tx - sx, ty - sy)))
            for s in 1...nSteps {
                for t in 0..<5 {
                    if t == 0 {
                        x = sx + (tx - sx) * Double(s) / Double(nSteps)
                        y = sy + (ty - sy) * Double(s) / Double(nSteps)
                        step(run.now, stepLen, heading)
                    }
                    if run.tickNo % 2 == 0 { hearBig(run, x, y, heading, rng) }
                    run.tick()
                }
            }
        }
        stop()
        for _ in 0..<60 {
            if run.tickNo % 2 == 0 { hearBig(run, x, y, heading, rng) }
            run.tick()
        }
    }

    // MARK: - 비교

    private static let coordTol = 1e-9

    private func assertTrace(_ rec: Rec, _ want: Trace, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(rec.tick, want.ticks, "tick 수", file: file, line: line)
        XCTAssertEqual(rec.nils, want.nils, "좌표 없는 tick 수", file: file, line: line)
        XCTAssertEqual(rec.sumX, want.sumX, accuracy: Self.coordTol * Double(want.ticks), "x 합", file: file, line: line)
        XCTAssertEqual(rec.sumY, want.sumY, accuracy: Self.coordTol * Double(want.ticks), "y 합", file: file, line: line)
        XCTAssertEqual(rec.samples.count, want.samples.count, "표본 수", file: file, line: line)
        for (i, (got, exp)) in zip(rec.samples, want.samples).enumerated() {
            switch (got, exp) {
            case (nil, nil):
                continue
            case let (g?, e?):
                XCTAssertEqual(g.0, e.0, accuracy: Self.coordTol, "표본 \(i) x(tick \(i * 10 + 9))", file: file, line: line)
                XCTAssertEqual(g.1, e.1, accuracy: Self.coordTol, "표본 \(i) y(tick \(i * 10 + 9))", file: file, line: line)
            default:
                XCTFail("표본 \(i): iOS \(String(describing: got)) · Android \(String(describing: exp))", file: file, line: line)
            }
        }
    }

    // MARK: - 작은 방

    func testSmallRoom_standingStill_matchesAndroid() {
        let map = RadioMapFixture.map()
        let run = Run(map: map, motion: FakeMotion())
        run.tracker.start()
        func hearAt(_ x: Double, _ y: Double) {
            for d in RadioMapFixture.devices {
                run.tracker.onPacket(anchorIndex: map.anchorIndex(d.id), atMs: run.now, rssi: RadioMapFixture.rssiAt(d, x, y), nowMs: run.now)
            }
        }
        var tickNo = 0
        let until = run.now + 20_000
        while run.now < until {
            if tickNo % 2 == 0 { hearAt(6.5, 1.5) }
            run.tick()
            tickNo += 1
        }
        assertTrace(run.rec, AndroidGolden.smallStand)
    }

    func testSmallRoom_walking_matchesAndroid() {
        let map = RadioMapFixture.map()
        let motion = FakeMotion()
        let run = Run(map: map, motion: motion)
        run.tracker.start()
        func hearAt(_ x: Double, _ y: Double) {
            for d in RadioMapFixture.devices {
                run.tracker.onPacket(anchorIndex: map.anchorIndex(d.id), atMs: run.now, rssi: RadioMapFixture.rssiAt(d, x, y), nowMs: run.now)
            }
        }
        func standAt(_ x: Double, _ y: Double, _ ms: Int64) {
            var tickNo = 0
            let until = run.now + ms
            while run.now < until {
                if tickNo % 2 == 0 { hearAt(x, y) }
                run.tick()
                tickNo += 1
            }
        }
        standAt(1.5, 2.5, 15_000)
        var x = 1.5
        var tickNo = 0
        while x < 6.5 {
            if tickNo % 5 == 0 {
                x += 0.6
                motion.step(atMs: run.now, lengthM: 0.6, headingDeg: 90.0)
            }
            if tickNo % 2 == 0 { hearAt(x, 2.5) }
            run.tick()
            tickNo += 1
        }
        motion.moving = false
        standAt(x, 2.5, 10_000)
        assertTrace(run.rec, AndroidGolden.smallWalk)
    }

    /// 튀는 세기(혼자 튐·둘이 함께 튐·한 번 튐) · 걸음 없는 흔들림 · 늦게 온 수신 시각.
    func testSmallRoom_spikesAndShaking_matchAndroid() {
        let map = RadioMapFixture.map()
        let motion = FakeMotion()
        let run = Run(map: map, motion: motion)
        run.tracker.start()
        let rng = Lcg(42)
        for tick in 0..<300 {
            motion.moving = (150..<250).contains(tick)
            if tick % 2 == 0 {
                for (k, d) in RadioMapFixture.devices.enumerated() {
                    var v = RadioMapFixture.rssiAt(d, 3.5, 2.5) + rng.next()
                    if k == 1 && (40...70).contains(tick) { v = -40 }
                    if (k == 0 || k == 2) && (120...124).contains(tick) { v = -38 }
                    if k == 3 && tick == 200 { v = -30 }
                    run.tracker.onPacket(anchorIndex: map.anchorIndex(d.id), atMs: run.now - Int64(k % 2) * 40, rssi: v, nowMs: run.now)
                }
            }
            run.tick()
        }
        assertTrace(run.rec, AndroidGolden.smallCoex)
    }

    // MARK: - 큰 방

    func testBigRoom_radioMapTables_matchAndroid() {
        let big = Big.map(90.0)
        let ix = big.index
        XCTAssertEqual(big.deviceCount, AndroidGolden.bigDeviceCount)
        XCTAssertEqual((Big.devs.map(\.id) + [999, 555]).map { big.anchorIndex($0) }, AndroidGolden.bigAnchorIndexes)

        XCTAssertEqual(ix.anchors.count, AndroidGolden.bigAnchors.count)
        for (a, w) in zip(ix.anchors, AndroidGolden.bigAnchors) {
            XCTAssertEqual(a.mac, w.mac)
            XCTAssertEqual(a.name, w.name)
            XCTAssertEqual(a.weight, w.weight)
            XCTAssertEqual(a.isTv, w.isTv)
            XCTAssertEqual(a.coverageCells, w.coverageCells)
            XCTAssertEqual(a.meanRssi, w.meanRssi, accuracy: 1e-9)
            XCTAssertEqual(a.floorRssi, w.floorRssi, accuracy: 1e-9)
        }
        XCTAssertEqual(ix.correlations.count, AndroidGolden.bigCorrelations.count)
        for (c, w) in zip(ix.correlations, AndroidGolden.bigCorrelations) {
            XCTAssertEqual(c.nameA, w.nameA)
            XCTAssertEqual(c.nameB, w.nameB)
            XCTAssertEqual(c.r, w.r, accuracy: 1e-12)
            XCTAssertEqual(c.downWeighted, w.downWeighted)
        }
        XCTAssertEqual(ix.mapNorthMedianDeg, AndroidGolden.bigMapNorth, accuracy: 1e-9)
        XCTAssertEqual(ix.rowsUsed, AndroidGolden.bigRowsUsed)

        func fsum(_ a: [Float]) -> Double { a.reduce(0.0) { $0 + Double($1) } }
        XCTAssertEqual(fsum(ix.omniFilled), AndroidGolden.bigOmniSum, accuracy: 1e-6)
        for (got, want) in zip(ix.roundFilled.map(fsum), AndroidGolden.bigRoundSums) { XCTAssertEqual(got, want, accuracy: 1e-6) }
        XCTAssertEqual(fsum(ix.omniPathLossFilled), AndroidGolden.bigOmniPathLossSum, accuracy: 1e-6)
        for (got, want) in zip(ix.roundPathLossFilled.map(fsum), AndroidGolden.bigRoundPathLossSums) {
            XCTAssertEqual(got, want, accuracy: 1e-6)
        }
        var rawNaN = 0
        var rawSum = 0.0
        for rd in ix.byRoundRaw { for v in rd { if v.isNaN { rawNaN += 1 } else { rawSum += Double(v) } } }
        XCTAssertEqual(rawNaN, AndroidGolden.bigRawNaN)
        XCTAssertEqual(rawSum, AndroidGolden.bigRawSum, accuracy: 1e-6)
        XCTAssertEqual(ix.strongCells.reduce(0) { $0 + $1.filter { $0 }.count }, AndroidGolden.bigStrongCount)
        XCTAssertEqual(BleCoexGuard.deviceGroups(ix), AndroidGolden.bigDeviceGroups)

        let graph = CellGraph(ix)
        func digest(_ t: [[Int]]) -> GraphDigest {
            var count: Int64 = 0
            var h: Int64 = 0
            for (i, row) in t.enumerated() {
                for j in row {
                    count += 1
                    h = h &* 31 &+ Int64(i) * 1000 &+ Int64(j)
                }
            }
            return GraphDigest(count: count, hash: h)
        }
        XCTAssertEqual(digest(graph.neighbors), AndroidGolden.bigNeighbors)
        XCTAssertEqual(digest(graph.near), AndroidGolden.bigNear)
        XCTAssertEqual(digest(graph.farPassable), AndroidGolden.bigFar)
        XCTAssertEqual(digest(graph.withinEstimateRadius), AndroidGolden.bigWithin)

        guard case .unusable(let reason) = BleRadioMap.from(Big.response(90.0, deviceLimit: 2), anchors: Big.anchors()) else {
            return XCTFail("기기 2대 지도는 못 써야 한다")
        }
        XCTAssertEqual(reason, AndroidGolden.bigTwoDevicesReason)
    }

    func testBigRoom_walkingWithCompass_matchesAndroid() {
        let map = Big.map(90.0)
        let motion = FakeMotion()
        let run = Run(map: map, motion: motion)
        run.tracker.start()
        walkBig(run, Lcg(7), step: { t, len, h in motion.step(atMs: t, lengthM: len, headingDeg: h) }, stop: { motion.moving = false })
        assertTrace(run.rec, AndroidGolden.bigWalk)
    }

    func testBigRoom_findingHeadingWhileWalking_matchesAndroid() {
        let map = Big.map(nil)
        let motion = OffsetMotion(gyroMinusMap: 37.0)
        let run = Run(map: map, motion: motion)
        run.tracker.start()
        walkBig(run, Lcg(11), step: { t, len, h in motion.step(atMs: t, lengthM: len, trueHeadingDeg: h) }, stop: { motion.moving = false })
        assertTrace(run.rec, AndroidGolden.bigAutoLock)
        let want = AndroidGolden.bigAutoLockMotion
        XCTAssertEqual(motion.offset, want.offset, accuracy: 1e-9)
        XCTAssertEqual(motion.lockedOffset, want.lockedOffset, accuracy: 1e-9)
        XCTAssertEqual(motion.corrections, want.corrections)
        XCTAssertEqual(motion.trajectoryConfirms, want.trajectoryConfirms)
        XCTAssertEqual(motion.headingConfirmed, want.confirmed)
    }

    // MARK: - Java HashMap 도는 순서

    func testJavaHashMapOrder_matchesJvm() {
        for (keys, want) in AndroidGolden.hashOrders {
            XCTAssertEqual(JavaHashMapOrder.iterationOrder(intKeysInsertedInOrder: keys), want, "\(keys)")
        }
    }
}

/// Android 엔진을 JVM 에서 돌려 뽑은 값 — 손으로 고치지 않는다.
private enum AndroidGolden {
    typealias Trace = BleEngineParityTests.Trace
    typealias AnchorRow = BleEngineParityTests.AnchorRow
    typealias CorrelationRow = BleEngineParityTests.CorrelationRow
    typealias GraphDigest = BleEngineParityTests.GraphDigest
    typealias MotionOutcome = BleEngineParityTests.MotionOutcome

    // ── 작은 방(RadioMapFixture) ──
    static let smallStand = Trace(ticks: 200, nils: 0, sumX: 1387.361401018133, sumY: 355.7507218300172, samples: [
        (6.846972191815344, 1.595863313679175), (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702),
        (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702),
        (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702),
        (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702),
        (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702),
        (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702),
        (6.944596228537592, 1.7945882218875702), (6.944596228537592, 1.7945882218875702),
    ])
    static let smallWalk = Trace(ticks: 291, nils: 0, sumX: 1160.448274292243, sumY: 837.909870841576, samples: [
        (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398),
        (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398),
        (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398),
        (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398),
        (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398), (1.9940747616209886, 2.899302334404398),
        (2.9794281602192623, 2.886439947372531), (4.097436810073263, 2.9664939811197755), (5.257352030402411, 2.7787743477574325),
        (6.323449915500572, 2.7695801143726397), (6.8853218283236854, 2.8654962128371633), (6.8853218283236854, 2.8654962128371633),
        (6.8853218283236854, 2.8654962128371633), (6.8853218283236854, 2.8654962128371633), (6.8853218283236854, 2.8654962128371633),
        (6.8853218283236854, 2.8654962128371633), (6.8853218283236854, 2.8654962128371633), (6.8853218283236854, 2.8654962128371633),
        (6.8853218283236854, 2.8654962128371633), (6.8853218283236854, 2.8654962128371633),
    ])
    static let smallCoex = Trace(ticks: 300, nils: 0, sumX: 1229.357829815707, sumY: 883.0883043163526, samples: [
        (4.4001097430608525, 3.1014450021943327), (4.4001097430608525, 3.1014450021943327), (4.4001097430608525, 3.1014450021943327),
        (4.4001097430608525, 3.1014450021943327), (4.4001097430608525, 3.1014450021943327), (4.4001097430608525, 3.1014450021943327),
        (4.4001097430608525, 3.1014450021943327), (4.388285209164578, 3.017960257167411), (4.268639088377095, 2.927490353461297),
        (4.106774234387056, 2.887083890653052), (4.106774234387056, 2.887083890653052), (4.106774234387056, 2.887083890653052),
        (4.106774234387056, 2.887083890653052), (4.106774234387056, 2.887083890653052), (4.106774234387056, 2.887083890653052),
        (4.374996812954707, 2.7035307468823837), (4.3724346367580385, 2.707460337515926), (4.309776031938353, 2.7668312645802335),
        (4.024945397063437, 2.922043516993257), (3.9750454336927494, 2.9237842610998586), (3.940902602273362, 2.863868230866762),
        (3.7128124766840886, 2.7288452846240867), (3.714232958496423, 2.7329766659312185), (3.7168992329126413, 2.783374228076783),
        (3.717425316106039, 3.021994945893965), (3.717425316106039, 3.021994945893965), (3.717425316106039, 3.021994945893965),
        (3.717425316106039, 3.021994945893965), (3.717425316106039, 3.021994945893965), (3.717425316106039, 3.021994945893965),
    ])
    // ── 큰 방(벽·기둥·기기 21대·칸 1.2 m) ──
    static let bigDeviceCount = 22
    static let bigAnchorIndexes: [Int] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, -1]
    static let bigAnchors: [AnchorRow] = [
        AnchorRow(mac: "02:00:00:00:01:00", name: "Big 100", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -67.65128334708835, floorRssi: -78.5),
        AnchorRow(mac: "02:00:00:00:01:01", name: "Big 101", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -61.076795859958814, floorRssi: -73.19999694824219),
        AnchorRow(mac: "02:00:00:00:01:02", name: "Big 102", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -62.89032199693763, floorRssi: -75.39285278320312),
        AnchorRow(mac: "02:00:00:00:01:03", name: "Lobby [TV] 3", weight: 1.0, isTv: true, coverageCells: 230, meanRssi: -65.0294899650242, floorRssi: -77.28571319580078),
        AnchorRow(mac: "02:00:00:00:01:04", name: "Big 104", weight: 1.0, isTv: false, coverageCells: 230, meanRssi: -61.202792142785114, floorRssi: -73.5),
        AnchorRow(mac: "02:00:00:00:01:05", name: "Big 105", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -63.939033242930535, floorRssi: -76.5),
        AnchorRow(mac: "02:00:00:00:01:06", name: "Big 106", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -63.56555887305218, floorRssi: -76.5),
        AnchorRow(mac: "02:00:00:00:01:07", name: "Big 107", weight: 1.0, isTv: false, coverageCells: 230, meanRssi: -63.04658105269722, floorRssi: -74.0),
        AnchorRow(mac: "02:00:00:00:01:08", name: "Big 108", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -62.72841984292735, floorRssi: -76.0),
        AnchorRow(mac: "02:00:00:00:01:09", name: "Big 109", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -63.545359470533285, floorRssi: -76.5),
        AnchorRow(mac: "02:00:00:00:01:0A", name: "Big 110", weight: 1.0, isTv: false, coverageCells: 230, meanRssi: -62.31707793526027, floorRssi: -73.0),
        AnchorRow(mac: "02:00:00:00:01:0B", name: "Big 111", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -63.224660674385404, floorRssi: -76.125),
        AnchorRow(mac: "02:00:00:00:01:0C", name: "Big 112", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -65.07675189142641, floorRssi: -76.66666412353516),
        AnchorRow(mac: "02:00:00:00:01:0D", name: "Big 113", weight: 1.0, isTv: false, coverageCells: 230, meanRssi: -61.00372385771378, floorRssi: -72.5),
        AnchorRow(mac: "02:00:00:00:01:0E", name: "Big 114", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -65.18571152065111, floorRssi: -77.5),
        AnchorRow(mac: "02:00:00:00:01:0F", name: "Big 115", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -62.36114629662555, floorRssi: -75.125),
        AnchorRow(mac: "02:00:00:00:01:10", name: "Big 116", weight: 1.0, isTv: false, coverageCells: 230, meanRssi: -61.313941209212594, floorRssi: -73.375),
        AnchorRow(mac: "02:00:00:00:01:11", name: "Big 117", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -66.51401118402896, floorRssi: -78.5),
        AnchorRow(mac: "02:00:00:00:01:12", name: "Big 118", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -61.27427119379458, floorRssi: -74.0),
        AnchorRow(mac: "02:00:00:00:01:13", name: "Big 119", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -63.43568042257558, floorRssi: -75.3125),
        AnchorRow(mac: "02:00:00:00:01:14", name: "Big 120", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -67.5766353275465, floorRssi: -78.5),
        AnchorRow(mac: "02:00:00:00:09:99", name: "N/A", weight: 0.5, isTv: false, coverageCells: 230, meanRssi: -61.22861910280974, floorRssi: -73.5999984741211),
    ]
    static let bigCorrelations: [CorrelationRow] = [
        CorrelationRow(nameA: "Big 100", nameB: "Big 120", r: 0.9997342210717567, downWeighted: true),
        CorrelationRow(nameA: "Big 101", nameB: "02:00:00:00:09:99", r: 0.9783062815407632, downWeighted: true),
        CorrelationRow(nameA: "Big 102", nameB: "Big 119", r: 0.9346835606437897, downWeighted: true),
        CorrelationRow(nameA: "Big 118", nameB: "02:00:00:00:09:99", r: 0.9327027224894402, downWeighted: true),
        CorrelationRow(nameA: "Big 101", nameB: "Big 118", r: 0.9104293404874622, downWeighted: true),
        CorrelationRow(nameA: "Big 100", nameB: "Lobby [TV] 3", r: 0.9040268118152114, downWeighted: false),
        CorrelationRow(nameA: "Lobby [TV] 3", nameB: "Big 120", r: 0.9029841177073511, downWeighted: false),
        CorrelationRow(nameA: "Big 112", nameB: "Big 115", r: 0.8516997199378287, downWeighted: true),
        CorrelationRow(nameA: "Big 112", nameB: "Big 120", r: 0.8339526660717063, downWeighted: true),
        CorrelationRow(nameA: "Big 100", nameB: "Big 112", r: 0.8322647900660941, downWeighted: true),
        CorrelationRow(nameA: "Big 115", nameB: "02:00:00:00:09:99", r: 0.8272787046339244, downWeighted: true),
        CorrelationRow(nameA: "Big 111", nameB: "Big 114", r: 0.8241095006203856, downWeighted: true),
        CorrelationRow(nameA: "Lobby [TV] 3", nameB: "Big 106", r: 0.8167401770790785, downWeighted: false),
        CorrelationRow(nameA: "Big 105", nameB: "Big 108", r: 0.7964833227778274, downWeighted: true),
        CorrelationRow(nameA: "Big 106", nameB: "Big 109", r: 0.7904498016162695, downWeighted: true),
        CorrelationRow(nameA: "Big 108", nameB: "Big 117", r: 0.789074132771875, downWeighted: true),
        CorrelationRow(nameA: "Big 102", nameB: "Big 116", r: 0.7781178885013107, downWeighted: false),
        CorrelationRow(nameA: "Big 105", nameB: "Big 117", r: 0.7779998633999426, downWeighted: false),
        CorrelationRow(nameA: "Big 108", nameB: "Big 111", r: 0.7758960731773248, downWeighted: false),
        CorrelationRow(nameA: "Big 116", nameB: "Big 119", r: 0.7739084274064715, downWeighted: false),
        CorrelationRow(nameA: "Lobby [TV] 3", nameB: "Big 112", r: 0.7596767046876737, downWeighted: false),
        CorrelationRow(nameA: "Big 101", nameB: "Big 115", r: 0.7553777817816099, downWeighted: false),
        CorrelationRow(nameA: "Lobby [TV] 3", nameB: "Big 115", r: 0.7391770811415381, downWeighted: false),
        CorrelationRow(nameA: "Big 104", nameB: "Big 107", r: 0.7372484835322137, downWeighted: false),
        CorrelationRow(nameA: "Big 115", nameB: "Big 120", r: 0.7241823240158637, downWeighted: false),
        CorrelationRow(nameA: "Big 100", nameB: "Big 115", r: 0.7231789027259156, downWeighted: false),
        CorrelationRow(nameA: "Big 115", nameB: "Big 118", r: 0.7230406974254716, downWeighted: false),
        CorrelationRow(nameA: "Big 102", nameB: "Big 114", r: 0.7226412331716688, downWeighted: false),
        CorrelationRow(nameA: "Big 104", nameB: "Big 118", r: 0.7069698123997734, downWeighted: false),
        CorrelationRow(nameA: "Big 110", nameB: "Big 113", r: 0.6902785772939409, downWeighted: false),
        CorrelationRow(nameA: "Big 100", nameB: "Big 106", r: 0.6789760472453769, downWeighted: false),
        CorrelationRow(nameA: "Big 106", nameB: "Big 120", r: 0.6757723228971574, downWeighted: false),
        CorrelationRow(nameA: "Big 106", nameB: "Big 118", r: 0.6688979246821404, downWeighted: false),
        CorrelationRow(nameA: "Big 106", nameB: "Big 115", r: 0.6571227633880812, downWeighted: false),
        CorrelationRow(nameA: "Big 102", nameB: "Big 111", r: 0.6519235032956825, downWeighted: false),
        CorrelationRow(nameA: "Big 101", nameB: "Big 104", r: 0.6478497386922277, downWeighted: false),
        CorrelationRow(nameA: "Big 113", nameB: "Big 116", r: 0.6433980740484524, downWeighted: false),
        CorrelationRow(nameA: "Big 109", nameB: "Big 118", r: 0.6320109417243621, downWeighted: false),
    ]
    static let bigMapNorth = 0.0
    static let bigRowsUsed = 20240
    static let bigOmniSum = -320893.209274292
    static let bigRoundSums: [Double] = [-321783.59025764465, -321900.42596435547, -319973.61642837524, -319915.20813560486]
    static let bigOmniPathLossSum = -320893.2092704773
    static let bigRoundPathLossSums: [Double] = [-321783.59017562866, -321900.42586898804, -319973.6164550781, -319915.2081794739]
    static let bigRawNaN = 0
    static let bigRawSum = -1283572.8407859802
    static let bigStrongCount = 173
    static let bigDeviceGroups: [Int] = [21, 21, 19, 3, 4, 17, 9, 7, 17, 9, 10, 14, 21, 13, 14, 21, 16, 17, 21, 19, 21, 21]
    static let bigNeighbors = GraphDigest(count: 1594, hash: -6906969006054145041)
    static let bigNear = GraphDigest(count: 7446, hash: -6205531295471963237)
    static let bigFar = GraphDigest(count: 26138, hash: -2374781039121226429)
    static let bigWithin = GraphDigest(count: 1824, hash: 4187983538223867988)
    static let bigTwoDevicesReason = "devices=2 (radio map needs 3+ fixed devices heard across the floor (got 2))"
    static let bigWalk = Trace(ticks: 430, nils: 0, sumX: 6869.561316471703, sumY: 2441.6302960534845, samples: [
        (7.288000654515609, 1.6554974817576595), (7.288000654515609, 1.6554974817576595), (7.288000654515609, 1.6554974817576595),
        (7.288000654515609, 1.6554974817576595), (7.288000654515609, 1.6554974817576595), (7.109057652501862, 1.5223954469323315),
        (7.031991341361107, 1.4656010461640867), (7.031991341361107, 1.4656010461640867), (7.081635378964849, 2.115670249803631),
        (7.204308848383878, 2.5332744037001973), (7.157120972263255, 3.7224739651252188), (7.293432366141733, 4.9094256806004),
        (7.624904802967467, 6.050882412993863), (7.571656879320341, 7.247597087554794), (7.654829115880207, 8.444666799044816),
        (8.084121698992341, 9.477041873121413), (9.1428160965805, 10.031690734423254), (10.334450454876242, 10.149307723902002),
        (11.528495178498131, 10.033261263484196), (12.725204140997265, 10.075560157057138), (13.924066499412314, 10.071068533397373),
        (15.123483468822121, 10.054757357656605), (16.321526677118328, 10.023432832151762), (17.52101429701239, 9.98886350079301),
        (18.720610397263485, 9.959863365908737), (19.92033572316547, 9.934369284374581), (21.119572958486074, 9.891621035337268),
        (22.31935715870854, 9.872895971569863), (23.519174451687398, 9.886231372024884), (24.68568593162917, 9.705244908076773),
        (25.614863257103625, 8.965369608436454), (26.116782151608273, 7.885251496908875), (26.26147687578492, 6.694352355775802),
        (26.3259277303881, 5.496086836863665), (26.353705706911295, 4.296475710063045), (26.346589593588156, 3.0965746807976835),
        (26.325760012255824, 1.896780697481295), (26.31591152247738, 1.4468885539649379), (26.31591152247738, 1.4468885539649379),
        (26.31591152247738, 1.4468885539649379), (26.31591152247738, 1.4468885539649379), (26.31591152247738, 1.4468885539649379),
        (26.31591152247738, 1.4468885539649379),
    ])
    static let bigAutoLock = Trace(ticks: 430, nils: 0, sumX: 6966.9519928060945, sumY: 2306.718292906034, samples: [
        (7.289990928803508, 1.6558560403766664), (7.289990928803508, 1.6558560403766664), (7.289990928803508, 1.6558560403766664),
        (7.289990928803508, 1.6558560403766664), (7.289990928803508, 1.6558560403766664), (7.289990928803508, 1.6558560403766664),
        (7.289990928803508, 1.6558560403766664), (7.289990928803508, 1.6558560403766664), (7.307330527371489, 1.686244076507688),
        (6.772736627435737, 2.6906418274187747), (6.850010926671654, 3.670134869682353), (7.534273331059676, 4.6208167779926335),
        (7.9836425624258975, 5.696958304807192), (8.212878106699414, 6.8714282766786), (8.31066051424943, 8.06693151329854),
        (8.53778590222527, 9.23015800590758), (9.6484426045702, 9.682503072256818), (10.840586975477677, 9.75456431492163),
        (12.033175245939862, 9.784834928696554), (13.228641382259418, 9.733279568971883), (14.423426455861803, 9.639287888317616),
        (15.609710967507322, 9.764022854561532), (16.807029365805278, 9.835002272685157), (18.006687513817848, 9.850300663608309),
        (19.206603492130778, 9.849378268851083), (20.40590944750115, 9.831162043669638), (21.599282925155126, 9.741139592884197),
        (22.795475037010622, 9.645618525026913), (23.981398814695318, 9.463865868042577), (25.146272008940866, 9.282493151958894),
        (25.902983654211276, 8.376942967743437), (26.3086143030799, 7.248247248961638), (26.361895031277218, 6.0504327622664835),
        (26.293528505144785, 4.853057501068877), (26.31910956716326, 3.6535321748552443), (26.303579292305372, 2.4536801083054955),
        (26.28549522524689, 1.2538316764032498), (26.278019226814006, 0.8038941127551875), (26.278019226814006, 0.8038941127551875),
        (26.278019226814006, 0.8038941127551875), (26.278019226814006, 0.8038941127551875), (26.278019226814006, 0.8038941127551875),
        (26.278019226814006, 0.8038941127551875),
    ])
    static let bigAutoLockMotion = MotionOutcome(offset: -29.068722172478033, lockedOffset: -29.068722172478033, corrections: 0, trajectoryConfirms: 0, confirmed: true)
    // ── java.util.HashMap<Int, *> 도는 순서 ──
    static let hashOrders: [([Int], [Int])] = [
        ([0, 3, 17, 18, 19], [0, 17, 18, 3, 19]),
        ([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
        ([19, 2, 35, 18, 1, 16, 0, 33, 50], [16, 0, 1, 33, 2, 18, 50, 19, 35]),
        ([0, 16, 32, 48, 64, 80, 96, 112, 128, 5, 21], [0, 32, 64, 96, 128, 5, 16, 48, 80, 112, 21]),
        ([38, 37, 35, 34, 32, 31, 29, 28, 26, 25, 23, 22, 20, 19, 17, 16, 14, 13, 11, 10, 8, 7, 5, 4, 2, 1], [1, 2, 4, 5, 7, 8, 10, 11, 13, 14, 16, 17, 19, 20, 22, 23, 25, 26, 28, 29, 31, 32, 34, 35, 37, 38]),
    ]
}
