//
//  BleFloorProviderSpoofTests.swift
//  iOS 만의 흉내 막기 — iPhone 은 스캔 MAC 을 주지 않아, 광고에 MAC 이 없는 기기(AN500)는 디바이스 이름으로 맞추고
//  셋으로 지킨다: ① 층은 기기 둘 이상(마스터 포함)이 함께 들려야 정한다 · ② 같은 이름을 등록된 수(층을 걸쳐 센 수)보다 많은
//  기기가 함께 광고하면 그 이름의 등록 기기를 세션 동안 버린다(E3011) · ③ 전파지도와 계속 어긋나는 기기는 좌표 계산에서 뺀다(E3011).
//  provider 는 운영 iOS 값(matchByName 켬)으로 돈다. 값은 전부 지어낸 것이다.
//

import XCTest
@testable import OneS1ght

// MARK: - ① 층은 여럿이 함께 들려야 · ② 이름 겹침

@MainActor
final class BleFloorProviderSpoofTests: XCTestCase {

    private var ticker: ManualBleTicker!
    private var scanner: FakeBleScanner!
    private var recorder: BleRecorder!
    private var logs: [String] = []

    private let phoneSeesA = UUID()
    private let phoneSeesB = UUID()
    private let phoneSeesM = UUID()
    private let spoofer = UUID()

    private let floor3 = BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
        BleAnchor(id: 1, name: "AN500:03:01", mac: "02:00:00:00:03:01"),
        BleAnchor(id: 2, name: "AN500:03:02", mac: "02:00:00:00:03:02")])

    override func setUp() async throws {
        ticker = ManualBleTicker()
        let t = ticker!
        scanner = FakeBleScanner(clock: { t.now })
        recorder = BleRecorder()
        logs = []
    }

    private func provider(_ list: [BleAnchorFloor]) -> BleFloorProvider {
        let t = ticker!
        let p = BleFloorProvider(anchors: { list }, scanner: scanner, ticker: t, nowMs: { t.now })
        XCTAssertTrue(p.matchByName, "iOS 운영 값")
        p.delegate = recorder
        p.logSink = { [weak self] _, line in self?.logs.append(line) }
        return p
    }

    /// 0.5초씩 흘리며 그때마다 (디바이스 이름, 광고한 기기) 들을 들려 준다.
    private func hearFor(_ ms: Int64, _ adverts: [(String, UUID)], rssi: Int = -50) {
        var left = ms
        while left > 0 {
            for (name, id) in adverts { scanner.hear(name: name, rssi: rssi, peripheral: id) }
            ticker.advance(500)
            left -= 500
        }
    }

    private var unverified: [String] { recorder.reports.filter { $0.0 == .bleDeviceUnverified }.map(\.1) }

    /// ① 흉내 낸 이름 하나만으로는 층을 못 정한다 — 그 층 기기 둘이 함께 들려야 정한다.
    func testSingleDeviceOfAFloorAlone_cannotDecideIt() {
        let p = provider([floor3])
        p.start()
        hearFor(5_000, [("AN500:03:01", phoneSeesA)])
        XCTAssertTrue(recorder.floors.isEmpty, "기기 하나(흉내일 수 있다)로는 정하지 않는다")

        hearFor(1_000, [("AN500:03:01", phoneSeesA), ("AN500:03:02", phoneSeesB)])
        XCTAssertEqual(recorder.floors, ["3"])
    }

    /// ① 마스터가 있는 층은 들린 것 중에 마스터가 있어야 정한다.
    func testFloorWithAMaster_needsTheMasterAmongTheHeardDevices() {
        let withMaster = BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [
            BleAnchor(id: 1, name: "M", mac: "02:00:00:00:03:01", isMaster: true),
            BleAnchor(id: 2, name: "B", mac: "02:00:00:00:03:02"),
            BleAnchor(id: 3, name: "C", mac: "02:00:00:00:03:03")])
        let p = provider([withMaster])
        p.start()
        hearFor(5_000, [("B", phoneSeesA), ("C", phoneSeesB)])
        XCTAssertTrue(recorder.floors.isEmpty, "마스터가 안 들리면 정하지 않는다")

        hearFor(1_000, [("M", phoneSeesM), ("B", phoneSeesA)])
        XCTAssertEqual(recorder.floors, ["3"])
    }

    /// 기기가 하나뿐인 층은 그 하나로 정한다(min(2, 기기 수)).
    func testFloorWithOneDevice_isDecidedByIt() {
        let p = provider([BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [BleAnchor(id: 9, name: "Z", mac: "02:00:00:00:04:01")])])
        p.start()
        hearFor(1_000, [("Z", phoneSeesA)])
        XCTAssertEqual(recorder.floors, ["4"])
    }

    /// ② 같은 디바이스 이름을 다른 기기가 함께 광고한다 — 그 등록 기기는 세션 동안 버리고(층에도 안 쓴다) E3011 을 한 번 남긴다.
    func testSecondPeripheralWithTheSameName_ignoresTheDevice_andReportsOnce() {
        let p = provider([floor3])
        p.start()
        hearFor(1_000, [("AN500:03:01", phoneSeesA), ("AN500:03:02", phoneSeesB)])
        XCTAssertEqual(recorder.floors, ["3"])

        hearFor(2_000, [("AN500:03:01", phoneSeesA), ("AN500:03:01", spoofer), ("AN500:03:02", phoneSeesB)])
        XCTAssertEqual(unverified, ["name=AN500:03:01 ids=2"])
        XCTAssertEqual(logs.filter { $0.contains("AN500:03:01") && $0.contains("2") }.count, 1, "WARN 한 줄")

        // 버린 기기만 들린다 — 층의 기기가 안 들리는 것과 같아 20초 뒤 층을 잃는다.
        hearFor(21_000, [("AN500:03:01", phoneSeesA), ("AN500:03:01", spoofer)])
        XCTAssertEqual(recorder.floors, ["3", nil])
        XCTAssertEqual(unverified.count, 1, "한 번만 남긴다")
        XCTAssertTrue(p.isRunning)

        // 다시 켜면(새 세션) 다시 쓴다.
        p.stop()
        p.start()
        hearFor(1_000, [("AN500:03:01", phoneSeesA), ("AN500:03:02", phoneSeesB)])
        XCTAssertEqual(recorder.floors, ["3", nil, "3"])
    }

    /// 주소를 바꿔 가며 광고하는 기기 — 식별자가 바뀌어도 옛 것이 조용해진 뒤라면 겹침이 아니다.
    func testIdentifierThatChangesOverTime_isNotAConflict() {
        let p = provider([floor3])
        p.start()
        hearFor(2_000, [("AN500:03:01", phoneSeesA), ("AN500:03:02", phoneSeesB)])
        hearFor(11_000, [("AN500:03:02", phoneSeesB)])               // A 의 옛 식별자는 조용해졌다
        hearFor(2_000, [("AN500:03:01", UUID()), ("AN500:03:02", phoneSeesB)])

        XCTAssertTrue(unverified.isEmpty)
        XCTAssertEqual(recorder.floors, ["3"])
    }

    /// MAC 으로 맞춘 광고(광고 안 MAC)는 이름 겹침을 세지 않는다 — MAC 이 먼저다.
    func testMacMatchedAdverts_doNotCountTowardsANameConflict() {
        let p = provider([floor3])
        p.start()
        let macOfA = Data([0x02, 0x00, 0x00, 0x00, 0x03, 0x01])
        for _ in 0..<4 {
            scanner.hear(name: "AN500:03:01", peripheral: phoneSeesA)
            scanner.hearAdvert(BleAdvert(address: nil, name: "AN500:03:01", dataBlocks: [macOfA], rssi: -50, atMs: ticker.now,
                                         peripheralId: spoofer))
            ticker.advance(500)
        }
        XCTAssertTrue(unverified.isEmpty)
    }

    // ② 같은 이름이 다른 층에 정당하게 있다(리뷰 ③ — 콘솔은 같은 층 안에서만 이름 겹침을 막는다).

    private let sameNameOnTwoFloors = [
        BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [BleAnchor(id: 1, name: "Entrance", mac: "02:00:00:00:03:01"),
                                                                 BleAnchor(id: 2, name: "AN500:03:02", mac: "02:00:00:00:03:02")]),
        BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [BleAnchor(id: 3, name: "Entrance", mac: "02:00:00:00:04:01"),
                                                                 BleAnchor(id: 4, name: "AN500:04:02", mac: "02:00:00:00:04:02")]),
    ]

    /// 두 층에 같은 이름이 한 대씩 — 폰이 그 이름을 두 기기에서 함께 들어도 겹침이 아니다. 셋째가 나오면 겹침이다.
    func testSameNameOnTwoFloors_twoPeripheralsAreNotAConflict_aThirdIs() {
        let p = provider(sameNameOnTwoFloors)
        p.start()
        let entrance3 = UUID(), entrance4 = UUID()
        hearFor(3_000, [("Entrance", entrance3), ("Entrance", entrance4), ("AN500:03:02", phoneSeesB)])
        XCTAssertTrue(unverified.isEmpty, "등록된 수(2)만큼은 겹침이 아니다")
        XCTAssertEqual(recorder.floors, ["3"], "이름 맞추기는 그대로 — 두 층 모두에 들린 것으로 치고 3층 기기 둘이 함께 들린다")

        hearFor(1_000, [("Entrance", entrance3), ("Entrance", entrance4), ("Entrance", spoofer), ("AN500:03:02", phoneSeesB)])
        XCTAssertEqual(unverified, ["name=Entrance ids=3"], "등록된 수보다 많으면 겹침 — 한 번 남긴다")

        // 그 이름의 등록 기기는 두 층 모두 버린다 — 그 이름만 들리면 층의 기기가 안 들리는 것과 같아 20초 뒤 잃는다.
        hearFor(21_000, [("Entrance", entrance3), ("Entrance", entrance4)])
        XCTAssertEqual(recorder.floors, ["3", nil])
        XCTAssertEqual(unverified.count, 1)
    }

    /// MAC 이 없어 맞추지 않는 등록 기기도 그 이름으로 광고는 한다 — 등록된 수에 센다.
    func testSameNameRegisteredWithoutMac_countsTowardsTheRegisteredNumber() {
        let list = [
            BleAnchorFloor(buildingId: "b-1", floorId: "3", anchors: [BleAnchor(id: 1, name: "Entrance", mac: "02:00:00:00:03:01"),
                                                                     BleAnchor(id: 2, name: "AN500:03:02", mac: "02:00:00:00:03:02")]),
            BleAnchorFloor(buildingId: "b-1", floorId: "4", anchors: [BleAnchor(id: 3, name: "Entrance"),
                                                                     BleAnchor(id: 4, name: "AN500:04:02", mac: "02:00:00:00:04:02")]),
        ]
        let p = provider(list)
        p.start()
        hearFor(3_000, [("Entrance", phoneSeesA), ("Entrance", spoofer), ("AN500:03:02", phoneSeesB)])
        XCTAssertTrue(unverified.isEmpty)
        XCTAssertEqual(recorder.floors, ["3"])
    }
}

// MARK: - ②·③ 좌표 계산 (전파지도가 있는 층)

@MainActor
final class BleFloorProviderSpoofPositionTests: XCTestCase {

    private var ticker: ManualBleTicker!
    private var scanner: FakeBleScanner!
    private var recorder: BleRecorder!
    private var fetches = 0
    private var motions: [FakeMotion] = []
    /// 기기마다 같은 이름을 광고하는 폰이 본 기기 식별자.
    private var ids: [Int64: UUID] = [:]

    override func setUp() async throws {
        ticker = ManualBleTicker()
        let t = ticker!
        scanner = FakeBleScanner(clock: { t.now })
        recorder = BleRecorder()
        fetches = 0; motions = []
        ids = Dictionary(uniqueKeysWithValues: RadioMapFixture.devices.map { ($0.id, UUID()) })
    }

    private func provider() -> BleFloorProvider {
        let t = ticker!
        let p = BleFloorProvider(
            anchors: { [RadioMapFixture.floor()] },
            scanner: scanner, ticker: t, nowMs: { t.now },
            radioMap: { [weak self] _, _ in self?.fetches += 1; return RadioMapFixture.response() },
            motion: { [weak self] in let m = FakeMotion(); self?.motions.append(m); return m },
            compute: { work in work() },
            sleep: { ms in await t.sleep(ms) })
        p.delegate = recorder
        return p
    }

    private func settle() async { for _ in 0..<8 { await Task.yield() } }

    /// 0.1초씩 흘리며 0.2초마다 칸 좌표 (x, y) 자리의 세기를 네 기기에서 디바이스 이름으로 들려 준다(iPhone 처럼 주소 없음).
    /// `extra` 는 같은 때 함께 들릴 광고(흉내), `offsetDb` 는 기기마다 더할 세기.
    private func standAt(_ x: Double, _ y: Double, _ ms: Int64, offsetDb: [Int64: Int] = [:],
                         extra: [(String, Int, UUID)] = []) async {
        var left = ms, n = 0
        while left > 0 {
            if n % 2 == 0 {
                for d in RadioMapFixture.devices {
                    scanner.hear(name: "Anchor \(d.id)", rssi: RadioMapFixture.rssiAt(d, x, y) + (offsetDb[d.id] ?? 0),
                                 peripheral: ids[d.id])
                }
                for (name, rssi, id) in extra { scanner.hear(name: name, rssi: rssi, peripheral: id) }
            }
            ticker.advance(100)
            await settle()
            left -= 100; n += 1
        }
    }

    private func distanceOfLastFix(from x: Double, _ y: Double) -> Double {
        guard let last = recorder.fixes.last else { return .infinity }
        return hypot(last.x - (x + RadioMapFixture.offsetX), last.y - (y + RadioMapFixture.offsetY))
    }

    private var unverified: [String] { recorder.reports.filter { $0.0 == .bleDeviceUnverified }.map(\.1) }

    func testHonestDevices_areNeverExcluded() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 20_000)

        XCTAssertTrue(p.isPositioning)
        XCTAssertLessThan(distanceOfLastFix(from: 6.5, 1.5), 1.0)
        XCTAssertTrue(unverified.isEmpty)
    }

    /// ③ 한 기기가 지도보다 25 dB 세게 계속 들린다(옮겨졌거나 흉내) — 3초가 지나야 빼고, 빼면 E3011 을 한 번 남긴다.
    /// 자리는 들려 준 곳 가까이 그대로다.
    func testPersistentOutlier_isExcludedAfter3s_andThePositionStaysPut() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        XCTAssertLessThan(distanceOfLastFix(from: 6.5, 1.5), 1.0)

        await standAt(6.5, 1.5, 2_000, offsetDb: [11: 25])
        XCTAssertTrue(unverified.isEmpty, "3초가 안 됐다")

        await standAt(6.5, 1.5, 6_000, offsetDb: [11: 25])
        XCTAssertEqual(unverified, ["name=Anchor 11 reason=outlier"])
        await standAt(6.5, 1.5, 5_000, offsetDb: [11: 25])

        XCTAssertEqual(unverified.count, 1, "한 번만 남긴다")
        XCTAssertTrue(p.isPositioning)
        XCTAssertLessThan(distanceOfLastFix(from: 6.5, 1.5), 1.0)
        XCTAssertEqual(recorder.floors, ["3"])
    }

    /// ③ 뺀 기기는 계산을 새로 차려도(콘솔 변경) 그 세션 동안 빠져 있고, 다시 남기지 않는다.
    func testOutlier_staysExcludedAcrossARestart() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)
        await standAt(6.5, 1.5, 8_000, offsetDb: [11: 25])
        XCTAssertEqual(unverified.count, 1)

        p.reloadAnchors(radioMaps: .refetch)
        await standAt(6.5, 1.5, 10_000, offsetDb: [11: 25])

        XCTAssertEqual(fetches, 2)
        XCTAssertEqual(motions.count, 2)
        XCTAssertEqual(unverified.count, 1)
        XCTAssertLessThan(distanceOfLastFix(from: 6.5, 1.5), 1.0)
    }

    /// ② 계산 중인 층의 기기 이름을 다른 기기가 세게 흉내 낸다 — 그 기기를 버리고(계산에서도 뺀다) 자리는 그대로다.
    func testNameConflictOnTheTrackedFloor_excludesTheDeviceFromPositioning() async {
        let p = provider()
        p.start()
        await standAt(6.5, 1.5, 10_000)

        let spoofer = UUID()
        await standAt(6.5, 1.5, 10_000, extra: [("Anchor 11", -35, spoofer)])

        XCTAssertEqual(unverified, ["name=Anchor 11 ids=2"])
        XCTAssertTrue(p.isPositioning)
        XCTAssertLessThan(distanceOfLastFix(from: 6.5, 1.5), 1.0)
        XCTAssertEqual(scanner.starts, 1, "남은 기기로 계산이 계속 신호를 받는다")
    }
}
