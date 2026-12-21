//
//  BleFloorProviderTests.swift
//  스캔 → 등록 기기 가림 → 층 고름 → `didDetectFloor` 까지, 그리고 전파지도가 있는 층에서는 `didUpdate` 까지
//  한 줄로 본다. Android `BleFloorProviderTest` 와 같은 경우를 같은 숫자로 본다(iOS 가 사양 — 두 플랫폼이 같게).
//  스캐너·움직임·서버는 가짜, 시계·되풀이는 손으로 돌린다. 값은 전부 지어낸 것이다.
//  Android 와 같은 규칙(MAC 으로만 · 흉내 막기 없음 — matchByName: false)으로 돈다. iOS 만의 이름 맞추기·흉내 막기는
//  testNameOnlyAdvertsDecideTheFloor 와 BleFloorProviderSpoofTests 가 본다.
//

import XCTest
@testable import OneS1ght

// MARK: - 가짜들

/// 손으로 돌리는 시계 + 되풀이. `advance(_:)` 가 그 사이 돌 차례가 된 일을 시각 순서대로 부른다.
@MainActor
final class ManualBleTicker: BleTicker {
    private final class Entry: BleTickHandle {
        let interval: Int64
        var due: Int64
        let action: @MainActor () -> Void
        var cancelled = false
        init(interval: Int64, due: Int64, action: @escaping @MainActor () -> Void) {
            self.interval = interval; self.due = due; self.action = action
        }
        func cancel() { cancelled = true }
    }

    private(set) var now: Int64 = 0
    private var entries: [Entry] = []
    private var sleepers: [(due: Int64, cont: CheckedContinuation<Void, Never>)] = []

    /// 손으로 돌리는 시계로 `ms` 만큼 잔다 — `advance` 가 그 시각을 지나면 깬다.
    func sleep(_ ms: Int64) async {
        await withCheckedContinuation { c in sleepers.append((now + ms, c)) }
    }

    func every(_ ms: Int64, _ action: @escaping @MainActor () -> Void) -> BleTickHandle {
        let e = Entry(interval: ms, due: now + ms, action: action)
        entries.append(e)
        return e
    }

    func advance(_ ms: Int64) {
        let target = now + ms
        while true {
            entries.removeAll { $0.cancelled }
            guard let next = entries.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) else { break }
            now = next.due
            next.due += next.interval
            next.action()
        }
        now = target
        let due = sleepers.filter { $0.due <= target }
        sleepers.removeAll { $0.due <= target }
        due.forEach { $0.cont.resume() }
    }
}

@MainActor
final class FakeBleScanner: BleScanner {
    var result: BleScanStart = .ok
    private(set) var onAdvert: ((BleAdvert) -> Void)?
    private(set) var onFailed: ((BleScanFailure) -> Void)?
    private(set) var starts = 0
    private(set) var stops = 0
    let clock: () -> Int64

    init(clock: @escaping () -> Int64) { self.clock = clock }

    func start(onAdvert: @escaping (BleAdvert) -> Void, onFailed: @escaping (BleScanFailure) -> Void) -> BleScanStart {
        starts += 1
        if result == .ok {
            self.onAdvert = onAdvert
            self.onFailed = onFailed
        }
        return result
    }

    func stop() {
        stops += 1
        onAdvert = nil
        onFailed = nil
    }

    /// 주소로 들린 광고(Android 스캔과 같은 모양 — 맞추기 규칙은 두 플랫폼 공통).
    func hear(_ address: String, rssi: Int = -40) {
        onAdvert?(BleAdvert(address: address, name: nil, dataBlocks: [], rssi: rssi, atMs: clock()))
    }

    /// 이름으로만 들린 광고(iPhone 처럼 주소가 없다).
    func hear(name: String, rssi: Int = -40, peripheral: UUID? = nil) {
        onAdvert?(BleAdvert(address: nil, name: name, dataBlocks: [], rssi: rssi, atMs: clock(), peripheralId: peripheral))
    }

    /// 광고 한 건을 그대로 들려 준다.
    func hearAdvert(_ adv: BleAdvert) { onAdvert?(adv) }

    func fail(_ failure: BleScanFailure) { onFailed?(failure) }
}

@MainActor
final class BleRecorder: PositioningProviderDelegate {
    var floors: [String?] = []
    var reports: [(SdkErrorCode, String)] = []
    var stops: [Bool] = []
    var fixes: [Coordinates] = []
    var fixFloors = Set<String>()
    var fixTimes = Set<Date>()

    func provider(_ p: PositioningProvider, didUpdate coordinates: Coordinates, floorId: String, at capturedAt: Date) {
        fixes.append(coordinates)
        fixFloors.insert(floorId)
        fixTimes.insert(capturedAt)
    }

    func provider(_ p: PositioningProvider, didDetectZone zoneId: String, status: ZoneEventStatus, floorId: String,
                  at occurredAt: Date) {}

    func provider(_ p: PositioningProvider, didDetectFloor floorId: String?) { floors.append(floorId) }

    func provider(_ p: PositioningProvider, didReport code: SdkErrorCode, context: String) { reports.append((code, context)) }

    func provider(_ p: PositioningProvider, didStopUnexpectedly retryable: Bool, context: String) { stops.append(retryable) }
}

// MARK: - 층 판정

@MainActor
final class BleFloorProviderFloorTests: XCTestCase {

    private var ticker: ManualBleTicker!
    private var scanner: FakeBleScanner!
    private var recorder: BleRecorder!
    private var logs: [String] = []

    private let twoFloors = [
        BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [BleAnchor(id: 1, name: "A", mac: "02:00:00:00:03:01"),
                                                                 BleAnchor(id: 2, name: "B", mac: "02:00:00:00:03:02")]),
        BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [BleAnchor(id: 3, name: "C", mac: "02:00:00:00:04:01")]),
    ]

    override func setUp() async throws {
        ticker = ManualBleTicker()
        let t = ticker!
        scanner = FakeBleScanner(clock: { t.now })
        recorder = BleRecorder()
        logs = []
    }

    private func provider(_ anchors: [BleAnchorFloor]? = nil, matchByName: Bool = false) -> BleFloorProvider {
        let list = anchors ?? twoFloors
        let t = ticker!
        let p = BleFloorProvider(anchors: { list }, scanner: scanner, matchByName: matchByName, ticker: t, nowMs: { t.now })
        p.delegate = recorder
        p.logSink = { [weak self] _, line in self?.logs.append(line) }
        return p
    }

    /// 0.5초씩 흘리며 그때마다 `address` 가 들리게 한다.
    private func hearFor(_ ms: Int64, _ address: String?, rssi: Int = -40) {
        var left = ms
        while left > 0 {
            if let address { scanner.hear(address, rssi: rssi) }
            ticker.advance(500)
            left -= 500
        }
    }

    func testReportsTheFloorWhoseDevicesAreHeard() {
        let p = provider()
        p.start()
        XCTAssertTrue(p.isRunning)
        XCTAssertEqual(scanner.starts, 1)

        hearFor(1_000, "02:00:00:00:03:01")

        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertEqual(p.detectedFloor?.floorId, "3")
        XCTAssertTrue(recorder.fixes.isEmpty, "전파지도를 받을 길이 없으면 층까지만 찾는다")
        XCTAssertTrue(recorder.reports.isEmpty)
        XCTAssertEqual(logs.count, 2, "시작 한 줄 + 층 한 줄")
    }

    func testUnregisteredDevicesNeverDecideAFloor_andE3007IsReportedOnce() {
        let p = provider()
        p.start()

        hearFor(19_500, "02:00:00:00:99:99")
        XCTAssertTrue(recorder.reports.isEmpty)
        hearFor(20_000, "02:00:00:00:99:99")

        XCTAssertTrue(recorder.floors.isEmpty)
        XCTAssertEqual(recorder.reports.map(\.0), [.floorNotDetected])
        XCTAssertTrue(recorder.reports[0].1.contains("heard=0"))
        XCTAssertTrue(p.isRunning, "못 찾아도 스캔은 이어 간다")
    }

    func testMovingToAnotherFloorReportsTheNewOne() {
        let p = provider()
        p.start()
        hearFor(1_000, "02:00:00:00:03:01")
        hearFor(5_000, "02:00:00:00:04:01")

        XCTAssertEqual(recorder.floors, ["3", "4"])
    }

    func testSilenceFor20sLosesTheFloor() {
        let p = provider()
        p.start()
        hearFor(1_000, "02:00:00:00:03:01")
        hearFor(21_000, nil)

        XCTAssertEqual(recorder.floors, ["3", nil])
        XCTAssertNil(p.detectedFloor)
    }

    func testStopReleasesTheScannerAndClearsTheFloor() {
        let p = provider()
        p.start()
        hearFor(1_000, "02:00:00:00:03:01")
        p.stop()

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(scanner.stops, 1)
        XCTAssertEqual(recorder.floors, ["3", nil])

        hearFor(3_000, "02:00:00:00:03:01")   // 멈춘 뒤에는 아무것도 올리지 않는다
        XCTAssertEqual(recorder.floors.count, 2)

        p.start()                              // 다시 켜면 처음부터 다시 찾는다
        hearFor(1_000, "02:00:00:00:04:01")
        XCTAssertEqual(recorder.floors, ["3", nil, "4"])
    }

    func testStartFailuresMapToExistingCodes_withoutRetry() {
        for (result, code) in [(BleScanStart.bluetoothOff, SdkErrorCode.bluetoothOff),
                               (.permissionDenied, .permissionDenied),
                               (.unsupported, .deviceNotSupported)] {
            recorder.reports.removeAll()
            recorder.stops.removeAll()
            scanner.result = result
            let p = provider()
            p.start()

            XCTAssertFalse(p.isRunning)
            XCTAssertEqual(recorder.reports.map(\.0), [code])
            XCTAssertEqual(recorder.stops, [false], "사람이 풀어야 하는 실패 — 다시 켜 보지 않는다")
        }
    }

    /// 앱 Info.plist 에 Bluetooth 사용 설명이 없으면 스캔을 걸지 않고(걸면 iOS 가 앱을 끝낸다) 권한 오류(E2003)로 멈춘다.
    func testBluetoothUsageDescriptionMissing_stopsWithPermissionError_withoutRetry() {
        scanner.result = .usageDescriptionMissing
        let p = provider()
        p.start()

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(recorder.reports.map(\.0), [.permissionDenied])
        XCTAssertTrue(recorder.reports.first?.1.contains("reason=info_plist_missing") ?? false, "\(recorder.reports)")
        XCTAssertEqual(recorder.stops, [false], "앱이 고쳐야 한다 — 다시 켜 보지 않는다")
    }

    /// Bluetooth 사용 설명 확인 — 문구가 있어야(빈 칸·공백만은 없음) 있다고 본다.
    func testBluetoothUsageDeclared_readsInfoPlist() throws {
        XCTAssertFalse(BleBluetoothUsage.declared(in: Bundle(for: FakeBleScanner.self)), "테스트 번들엔 문구가 없다")
        for (text, expect) in [("주변 기기 확인", true), ("   ", false)] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ble-usage-\(UUID().uuidString).bundle")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let plist: [String: Any] = ["CFBundleIdentifier": "test.ble.usage.\(UUID().uuidString)", BleBluetoothUsage.key: text]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: dir.appendingPathComponent("Info.plist"))
            let bundle = try XCTUnwrap(Bundle(path: dir.path))
            XCTAssertEqual(BleBluetoothUsage.declared(in: bundle), expect, text)
        }
    }

    func testNoRegisteredDevices_stopsWithoutScanning() {
        let p = provider([BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: []),
                          BleAnchorFloor(buildingId: "", floorId: "4", anchors: [BleAnchor(id: 1, name: "A")])])
        p.start()

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(scanner.starts, 0)
        XCTAssertEqual(recorder.reports.map(\.0), [.floorNotDetected])
        XCTAssertEqual(recorder.stops, [false])
    }

    func testScanFailureWhileRunning_isReportedAsRetryable() {
        let p = provider()
        p.start()
        hearFor(1_000, "02:00:00:00:03:01")
        scanner.fail(.other(code: 2))

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(recorder.floors, ["3", nil])
        XCTAssertEqual(recorder.stops, [true])
    }

    /// iPhone 만의 경우 — 상태를 모른 채 시작했다가(첫 실행) 나중에 Bluetooth 꺼짐이 정해졌다. 처음 못 건 것과 같다.
    func testBluetoothTurnsOutOffAfterStart_isNotRetried() {
        let p = provider()
        p.start()
        scanner.fail(.stopped(.bluetoothOff))

        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(recorder.reports.map(\.0), [.bluetoothOff])
        XCTAssertEqual(recorder.stops, [false])
    }

    func testUnknownSignalStrengthIsIgnored() {
        let p = provider()
        p.start()
        hearFor(3_000, "02:00:00:00:03:01", rssi: 127)

        XCTAssertTrue(recorder.floors.isEmpty)
    }

    /// iPhone 은 주소가 없다 — 광고 안에 MAC 이 없으면 디바이스 이름으로 맞춘다(띄어쓰기·대소문자 무시).
    func testNameOnlyAdvertsDecideTheFloor() {
        let p = provider([BleAnchorFloor(buildingId: "b-1", floorId: "14",
                                         anchors: [BleAnchor(id: 1, name: "AN500:03:64", mac: "02:00:00:00:14:01")])],
                         matchByName: true)
        p.start()
        for _ in 0..<2 {
            scanner.hear(name: "an500:03:64")
            ticker.advance(500)
        }
        XCTAssertEqual(recorder.floors, ["14"])
    }

    /// 마스터(2026-12-19) — 기기가 많은 층으로 쏠리지 않고 마스터가 센 층을 고른다.
    func testMasterDecidesTheFloorOverAFloorWithMoreDevices() {
        let mine = BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
            BleAnchor(id: 1, name: "M3", mac: "02:00:00:00:03:01", isMaster: true),
            BleAnchor(id: 2, name: "B", mac: "02:00:00:00:03:02")])
        let upstairs = BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: (0..<8).map { i in
            BleAnchor(id: Int64(10 + i), name: "U\(i)", mac: String(format: "02:00:00:00:04:%02X", i), isMaster: i == 0)
        })
        let p = provider([mine, upstairs])
        p.start()
        for _ in 0..<4 {
            scanner.hear("02:00:00:00:03:01", rssi: -62)
            scanner.hear("02:00:00:00:03:02", rssi: -62)
            for i in 0..<8 { scanner.hear(String(format: "02:00:00:00:04:%02X", i), rssi: -85) }
            ticker.advance(500)
        }
        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertTrue(logs.contains { $0.contains("(master)") })
    }

    /// 스캔 감시는 층을 못 잡은 동안에도 돈다(리뷰 ②) — 등록 기기가 한 번도 안 들리면 10초 뒤 스캔을 다시 건다.
    func testScanWatchdog_runsWhileNoFloorIsDetected() {
        let p = provider()
        p.start()
        hearFor(9_500, "02:00:00:00:99:99")
        XCTAssertEqual(scanner.starts, 1)
        hearFor(1_000, "02:00:00:00:99:99")
        XCTAssertEqual(scanner.starts, 2)
        XCTAssertTrue(p.isRunning)
    }

    /// 마스터가 일부 층에만 있다(리뷰 ④) — 마스터 없는 1층에 서 있는데 위층 마스터가 바닥 너머 -80 dBm 으로 들려도 1층이다.
    func testFloorWithoutAMaster_isNotLostToAFaintMasterUpstairs() {
        let ground = BleAnchorFloor(buildingId: "b-1", floorId: "1", anchors: (0..<8).map { i in
            BleAnchor(id: Int64(20 + i), name: "G\(i)", mac: String(format: "02:00:00:00:01:%02X", i))
        })
        let upstairs = BleAnchorFloor(buildingId: "b-1", floorId: "2", anchors: [
            BleAnchor(id: 30, name: "M2", mac: "02:00:00:00:02:01", isMaster: true),
            BleAnchor(id: 31, name: "B2", mac: "02:00:00:00:02:02")])
        let p = provider([ground, upstairs])
        p.start()
        for _ in 0..<4 {
            for i in 0..<8 { scanner.hear(String(format: "02:00:00:00:01:%02X", i), rssi: -60) }
            scanner.hear("02:00:00:00:02:01", rssi: -80)
            ticker.advance(500)
        }
        XCTAssertEqual(recorder.floors, ["1"])
        XCTAssertFalse(logs.contains { $0.contains("(master)") })
    }
}

// MARK: - 좌표 (전파지도가 있는 층)

@MainActor
final class BleFloorProviderPositionTests: XCTestCase {

    private static let wallClockBase: TimeInterval = 1_700_000_000

    private var ticker: ManualBleTicker!
    private var scanner: FakeBleScanner!
    private var recorder: BleRecorder!
    private var logs: [String] = []
    private var fetches: [String] = []
    private var motions: [FakeMotion] = []
    private var mapAnswer: () throws -> ResRadioMap? = { RadioMapFixture.response() }
    /// provider 가 anchors() 로 읽는 목록 — 3층에는 전파지도가 있고(RadioMapFixture) 4층에는 기기만 있다.
    private var anchorList: [BleAnchorFloor] = []

    override func setUp() async throws {
        ticker = ManualBleTicker()
        let t = ticker!
        scanner = FakeBleScanner(clock: { t.now })
        recorder = BleRecorder()
        logs = []; fetches = []; motions = []
        mapAnswer = { RadioMapFixture.response() }
        anchorList = [RadioMapFixture.floor(),
                      BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [BleAnchor(id: 3, name: "C", mac: "02:00:00:00:04:01")])]
    }

    private func provider() -> BleFloorProvider {
        let t = ticker!
        let p = BleFloorProvider(
            anchors: { [unowned self] in self.anchorList },
            scanner: scanner, matchByName: false, ticker: t, nowMs: { t.now },
            radioMap: { [weak self] b, f in
                self?.fetches.append("\(b)/\(f)")
                return try self?.mapAnswer()
            },
            motion: { [weak self] in let m = FakeMotion(); self?.motions.append(m); return m },
            wallClock: { Date(timeIntervalSince1970: Self.wallClockBase + Double(t.now) / 1000) },
            compute: { work in work() },
            sleep: { ms in await t.sleep(ms) })
        p.delegate = recorder
        p.logSink = { [weak self] _, line in self?.logs.append(line) }
        return p
    }

    /// 메인에 걸린 일(전파지도 받기·계산기 차리기)이 돌 틈을 준다.
    private func settle() async { for _ in 0..<8 { await Task.yield() } }

    /// 0.1초씩 흘리며 0.2초마다 칸 좌표 (x, y) 자리의 세기를 네 기기에서 들려 준다.
    private func standAt(_ x: Double, _ y: Double, _ ms: Int64) async {
        var left = ms, n = 0
        while left > 0 {
            if n % 2 == 0 {
                for d in RadioMapFixture.devices { scanner.hear(d.mac, rssi: RadioMapFixture.rssiAt(d, x, y)) }
            }
            ticker.advance(100)
            await settle()
            left -= 100; n += 1
        }
    }

    private func silence(_ ms: Int64) async {
        var left = ms
        while left > 0 { ticker.advance(500); await settle(); left -= 500 }
    }

    private func hearFor(_ ms: Int64, _ address: String) async {
        var left = ms
        while left > 0 { scanner.hear(address); ticker.advance(500); await settle(); left -= 500 }
    }

    private var radioMapReports: [String] { recorder.reports.filter { $0.0 == .radioMapUnavailable }.map(\.1) }

    func testFloorWithARadioMap_emitsFloorPlanCoordinates() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 25_000)

        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertEqual(fetches, ["b-1/3"], "전파지도는 층을 잡은 뒤 한 번만 받는다")
        XCTAssertTrue(p.isPositioning)
        XCTAssertEqual(motions.count, 1)
        XCTAssertEqual(motions.first?.starts, 1)
        XCTAssertEqual(motions.first?.compassOffsetDeg ?? .nan, 90.0, accuracy: 1e-9, "도면 위쪽의 나침반 값을 넘긴다")

        let last = try! XCTUnwrap(recorder.fixes.last)
        let error = hypot(last.x - (6.5 + RadioMapFixture.offsetX), last.y - (1.5 + RadioMapFixture.offsetY))
        XCTAssertLessThan(error, 1.0, "들려 준 자리에서 \(error) m 떨어진 좌표가 나왔다")
        XCTAssertEqual(last.z, 0)
        XCTAssertEqual(recorder.fixFloors, ["3"], "좌표에는 잡은 층이 붙는다")
        XCTAssertTrue(recorder.fixTimes.allSatisfy { $0.timeIntervalSince1970 > Self.wallClockBase }, "좌표 시각은 벽시계다")
        XCTAssertEqual(scanner.starts, 1, "들리는 동안에는 스캔을 다시 걸지 않는다")
        XCTAssertTrue(recorder.reports.isEmpty)
    }

    func testFloorWithoutARadioMap_reportsTheFloorOnly() async {
        mapAnswer = { ResRadioMap(buildingId: "b-1", floorId: "3", hasMap: false) }
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 30_000)

        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertTrue(recorder.fixes.isEmpty)
        XCTAssertFalse(p.isPositioning)
        XCTAssertTrue(motions.isEmpty)
        XCTAssertEqual(fetches.count, 1, "없다고 답한 층은 다시 묻지 않는다")
        XCTAssertEqual(logs.filter { $0.contains("no map") }.count, 1, "사유를 한 줄 남긴다")
        XCTAssertEqual(radioMapReports, ["floor=3 reason=no map"], "코드로도 한 번 남긴다")
        XCTAssertTrue(p.isRunning && recorder.stops.isEmpty, "세션은 닫지 않는다 — 층은 계속 알린다")
    }

    func testFloorWithoutARadioMap_isReportedOnce_evenWhenTheFloorIsFoundAgain() async {
        mapAnswer = { ResRadioMap(buildingId: "b-1", floorId: "3", hasMap: false) }
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 5_000)
        await silence(21_000)              // 층을 잃는다
        await standAt(6.5, 1.5, 5_000)     // 다시 잡는다

        XCTAssertEqual(recorder.floors, ["3", nil, "3"])
        XCTAssertEqual(recorder.reports.map(\.0), [.radioMapUnavailable], "같은 층을 다시 잡아도 또 남기지 않는다")
        XCTAssertEqual(fetches.count, 1)
        XCTAssertTrue(p.isRunning)
    }

    func testUnusableRadioMap_isReportedWithItsReason() async {
        mapAnswer = { RadioMapFixture.response(sparse: true) }
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 5_000)

        XCTAssertEqual(radioMapReports, ["floor=3 reason=sparse map"])
        XCTAssertTrue(recorder.fixes.isEmpty)
        XCTAssertEqual(recorder.floors, ["3"])
    }

    func testNonFiniteCoordinates_areNeverEmitted() async {
        let r = RadioMapFixture.response()
        mapAnswer = {   // 계산 결과가 숫자가 아니게 만든다
            ResRadioMap(buildingId: r.buildingId, floorId: r.floorId, hasMap: true, version: r.version, sparse: false,
                        gridSizeM: r.gridSizeM, mapNorthCompassDeg: r.mapNorthCompassDeg, offsetX: .nan, offsetY: r.offsetY,
                        cells: r.cells, devices: r.devices)
        }
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)

        XCTAssertTrue(recorder.fixes.isEmpty, "숫자가 아닌 좌표는 한 건도 나가지 않는다")
        XCTAssertFalse(p.isPositioning)
        XCTAssertTrue(p.isRunning, "층은 계속 알린다")
        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertEqual(radioMapReports, ["floor=3 reason=calc non-finite"])
    }

    func testNonFiniteStepFromTheSensor_doesNotStopOrCorruptTheCoordinates() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        let before = recorder.fixes.count

        motions.first?.step(atMs: ticker.now, lengthM: .nan, headingDeg: 270)   // 센서가 숫자가 아닌 걸음을 줬다
        await standAt(6.5, 1.5, 3_000)

        XCTAssertTrue(p.isPositioning && recorder.fixes.count > before, "계산은 계속 돈다")
        XCTAssertTrue(recorder.fixes.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        XCTAssertTrue(recorder.reports.isEmpty)
    }

    func testNoSession_reportsTheFloorOnly() async {
        mapAnswer = { nil }
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 5_000)

        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertTrue(recorder.fixes.isEmpty)
        XCTAssertFalse(p.isPositioning)
    }

    func testLosingTheFloor_stopsPositioning_andFindingItAgainReusesTheMap() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        XCTAssertFalse(recorder.fixes.isEmpty)

        await silence(21_000)
        XCTAssertEqual(recorder.floors, ["3", nil])
        XCTAssertFalse(p.isPositioning)
        XCTAssertEqual(motions.first?.stops, 1)
        XCTAssertEqual(scanner.starts, 2, "한동안 안 들리면 스캔을 한 번 다시 건다")
        let before = recorder.fixes.count
        await silence(3_000)
        XCTAssertEqual(recorder.fixes.count, before, "층을 잃은 뒤에는 좌표를 내지 않는다")

        await standAt(6.5, 1.5, 10_000)
        XCTAssertEqual(recorder.floors, ["3", nil, "3"])
        XCTAssertGreaterThan(recorder.fixes.count, before)
        XCTAssertEqual(fetches.count, 1, "받아 둔 전파지도를 다시 쓴다")
        XCTAssertEqual(motions.count, 2, "계산은 새로 시작한다")
    }

    func testFloorWithoutMapAfterOneWithMap_stopsPositioning() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 5_000)
        XCTAssertTrue(p.isPositioning)

        mapAnswer = { ResRadioMap(hasMap: false) }
        await hearFor(5_000, "02:00:00:00:04:01")

        XCTAssertEqual(recorder.floors, ["3", "4"])
        XCTAssertFalse(p.isPositioning, "전파지도가 없는 층으로 옮기면 좌표를 멈춘다")
        XCTAssertEqual(fetches, ["b-1/3", "b-1/4"])
        XCTAssertEqual(recorder.fixFloors, ["3"])
    }

    func testMapFetchFailure_isRetriedWhileTheFloorIsHeld() async {
        var calls = 0
        mapAnswer = {
            calls += 1
            if calls == 1 { throw ApiError.network(URLError(.notConnectedToInternet)) }
            return RadioMapFixture.response()
        }
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 5_000)
        XCTAssertEqual(fetches.count, 1)
        XCTAssertTrue(recorder.fixes.isEmpty)

        await standAt(6.5, 1.5, 15_000)
        XCTAssertEqual(fetches.count, 2, "잠시 뒤 한 번 더 받는다")
        XCTAssertTrue(p.isPositioning)
        XCTAssertFalse(recorder.fixes.isEmpty)
    }

    func testMapNotFound_isNotRetried() async {
        mapAnswer = { throw ApiError.notFound(detail: "Not Found") }
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 30_000)

        XCTAssertEqual(fetches.count, 1, "이 경로가 없는 옛 서버 — 다시 물어도 같다")
        XCTAssertTrue(recorder.fixes.isEmpty)
        XCTAssertEqual(recorder.floors, ["3"])
        XCTAssertEqual(logs.filter { $0.contains("NotFound") }.count, 1)
    }

    func testPause_keepsComputingButEmitsNothing() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        let before = recorder.fixes.count
        XCTAssertGreaterThan(before, 0)

        p.pause()
        await standAt(6.5, 1.5, 3_000)
        XCTAssertEqual(recorder.fixes.count, before)
        XCTAssertTrue(p.isPositioning, "계산은 계속 돈다")

        p.resume()
        await standAt(6.5, 1.5, 1_000)
        XCTAssertGreaterThan(recorder.fixes.count, before)
    }

    /// 멈췄다 다시 켜면(백그라운드에 다녀오면) 받아 둔 전파지도를 그대로 쓴다 — 다시 받지 않는다(리뷰 ⑥).
    /// 층은 멈출 때 잃었다고 알린다 — iOS UWB provider 가 멈출 때(hubStopped) 층 nil 을 알리는 것과 같다.
    func testStop_endsPositioning_andStartingAgainReusesTheFetchedMap() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        p.stop()

        XCTAssertFalse(p.isPositioning)
        XCTAssertEqual(motions.first?.stops, 1)
        XCTAssertEqual(recorder.floors, ["3", nil])
        let before = recorder.fixes.count
        await standAt(6.5, 1.5, 3_000)
        XCTAssertEqual(recorder.fixes.count, before)

        p.start()
        await standAt(6.5, 1.5, 10_000)
        XCTAssertEqual(recorder.floors, ["3", nil, "3"])
        XCTAssertEqual(fetches.count, 1, "받아 둔 전파지도를 다시 쓴다")
        XCTAssertEqual(motions.count, 2, "계산은 새로 시작한다")
        XCTAssertGreaterThan(recorder.fixes.count, before)
    }

    /// 앱이 begin() 으로 직접 켤 때는 받아 둔 전파지도를 버리고 새로 받는다 — 측위를 끈 동안 콘솔에서 바뀐 맞춤 위치·정북을
    /// 놓치지 않게(그 사이 ble.changed 는 버려진다). 돌고 있을 때 부르면 아무것도 버리지 않는다. Android 와 같은 장면.
    func testForgetRadioMaps_onExplicitBegin_fetchesAgain() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        p.forgetRadioMaps() // 도는 중 — 버리지 않는다
        p.stop()
        p.forgetRadioMaps() // begin() 이 부르는 자리
        p.start()
        await standAt(6.5, 1.5, 10_000)
        XCTAssertEqual(fetches.count, 2, "직접 켜면 전파지도를 다시 받는다")
        XCTAssertTrue(p.isPositioning)
    }

    /// 멈춘 사이 그 층의 등록 기기가 바뀌었으면 그 층의 지도는 버리고 다시 받는다(지도는 그 층의 기기로 차린 것이다).
    func testStop_devicesOfTheFloorChangedMeanwhile_fetchesTheMapAgain() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        p.stop()

        var changed = RadioMapFixture.anchors()
        changed.append(BleAnchor(id: 99, name: "New", mac: "02:00:00:00:00:B9"))
        anchorList[0] = BleAnchorFloor(buildingId: RadioMapFixture.building, floorId: RadioMapFixture.floorId, anchors: changed)
        p.start()
        await standAt(6.5, 1.5, 10_000)

        XCTAssertEqual(fetches, ["b-1/3", "b-1/3"])
        XCTAssertTrue(p.isPositioning)
    }

    /// 다른 층의 기기만 바뀌었으면 잡은 층의 지도는 그대로 쓴다.
    func testStop_otherFloorChangedMeanwhile_keepsTheMap() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        p.stop()

        anchorList[1] = BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [BleAnchor(id: 3, name: "C", mac: "02:00:00:00:04:01"),
                                                                                 BleAnchor(id: 5, name: "E", mac: "02:00:00:00:04:02")])
        p.start()
        await standAt(6.5, 1.5, 10_000)

        XCTAssertEqual(fetches, ["b-1/3"])
        XCTAssertTrue(p.isPositioning)
    }

    /// 스캔 감시는 좌표 계산과 상관없이 돈다(리뷰 ②) — 전파지도가 없는 층(계산이 안 돈다)에서도 등록 기기가 5초 넘게 안 들리면
    /// 스캔을 다시 건다.
    func testScanWatchdog_runsOnAFloorWithoutARadioMap() async {
        mapAnswer = { ResRadioMap(buildingId: "b-1", floorId: "3", hasMap: false) }
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        XCTAssertFalse(p.isPositioning)
        XCTAssertEqual(scanner.starts, 1)

        await silence(6_000)
        XCTAssertEqual(scanner.starts, 2, "멈춘 스캔을 다시 건다")
        XCTAssertTrue(p.isRunning)
    }

    /// 계산이 도는 층에서도 한 번만 다시 건다 — 감시는 한 곳(evaluate)에만 있다.
    func testScanWatchdog_restartsOnceWhilePositioning() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        XCTAssertTrue(p.isPositioning)

        await silence(6_000)
        XCTAssertEqual(scanner.starts, 2)
    }

    func testScanThatCannotBeRestarted_stopsLikeAFailedStart() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)

        scanner.result = .bluetoothOff   // 그 사이 Bluetooth 가 꺼졌다
        await silence(6_000)

        XCTAssertFalse(p.isRunning)
        XCTAssertFalse(p.isPositioning)
        XCTAssertEqual(recorder.reports.map(\.0), [.bluetoothOff])
        XCTAssertEqual(recorder.stops, [false])
        XCTAssertEqual(recorder.floors, ["3", nil])
    }
}
