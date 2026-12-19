//
//  BleAnchorMatcherTests.swift
//  스캔한 광고를 등록 기기와 맞추는 규칙 — 주소 → 광고 안의 MAC → (iOS 만) 디바이스 이름 순서.
//  주소·광고 안 MAC 은 Android `BleAnchorMatcherTest.kt` 와 같다. Android 는 이름으로 맞추지 않는다(matchByName 꺼짐과 같다).
//  값은 전부 지어낸 것이다(02:00:00:… 은 로컬 관리 주소).
//

import XCTest
@testable import OneS1ght

final class BleAnchorMatcherTests: XCTestCase {

    private let floors = [
        BleAnchorFloor(
            buildingId: "b-1",
            floorId: "1",
            anchors: [
                BleAnchor(id: 1, name: "Anchor A", mac: "02:00:00:00:00:A1"),
                BleAnchor(id: 2, name: "Display One", mac: "02:00:00:00:00:A2"),
                BleAnchor(id: 3, name: "Shared Name", mac: "02:00:00:00:00:A3"),
                BleAnchor(id: 6, name: "No Mac", mac: nil), // MAC 없는 등록 기기 — 맞추지 않는다
            ]
        ),
        BleAnchorFloor(
            buildingId: "b-1",
            floorId: "2",
            anchors: [
                BleAnchor(id: 4, name: "Shared Name", mac: "02:00:00:00:00:B1"),
                BleAnchor(id: 5, name: "", mac: "02:00:00:00:00:B2"), // 디바이스 이름이 없는 기기
            ]
        ),
    ]
    private lazy var matcher = BleAnchorMatcher(floors: floors)

    private func advert(address: String? = nil, name: String? = nil, blocks: [Data] = []) -> BleAdvert {
        BleAdvert(address: address, name: name, dataBlocks: blocks, rssi: -50, atMs: 0)
    }

    private func bytes(_ v: UInt8...) -> Data { Data(v) }

    private func pairs(_ hits: [BleAnchorMatcher.Hit]) -> [[Int]] { hits.map { [$0.floor, $0.anchor] } }

    func testMatchesScannedAddress_anyCaseAndSeparator() {
        XCTAssertEqual([[0, 0]], pairs(matcher.match(advert(address: "02:00:00:00:00:A1"))))
        XCTAssertEqual([[0, 1]], pairs(matcher.match(advert(address: "02-00-00-00-00-a2"))))
    }

    /// 스캔 주소가 등록 MAC 과 달라도(주소를 못 받는 쪽 포함) 광고 데이터에 MAC 이 실려 있으면 맞춘다.
    func testMatchesMacInsideAdvertData_forwardAndReversed() {
        let forward = bytes(0x01, 0x02, 0x02, 0x00, 0x00, 0x00, 0x00, 0xA2, 0x09)
        let reversed = bytes(0x7F, 0xA2, 0x00, 0x00, 0x00, 0x00, 0x02)
        XCTAssertEqual([[0, 1]], pairs(matcher.match(advert(address: "02:00:00:00:00:FF", blocks: [forward]))))
        XCTAssertEqual([[0, 1]], pairs(matcher.match(advert(blocks: [reversed]))))
    }

    func testMatchesName_ignoringSpacesAndCase() {
        XCTAssertEqual([[0, 0]], pairs(matcher.match(advert(name: "anchor  a"))))
        XCTAssertEqual([[0, 0]], pairs(matcher.match(advert(name: "ANCHORA"))))
    }

    /// 같은 이름이 두 층에 있으면 두 층 모두에 들린 것으로 친다 — 이름만으로는 층을 못 가른다.
    func testSameNameOnTwoFloors_hitsBoth() {
        XCTAssertEqual([[0, 2], [1, 0]], pairs(matcher.match(advert(name: "Shared Name"))))
    }

    /// 광고 데이터 안의 MAC 이 이름보다 먼저다 — 다른 기기의 디바이스 이름을 달고 광고해도 MAC 쪽 기기로 맞춘다.
    func testMacInsideAdvertDataWinsOverAConflictingName() {
        let a2 = bytes(0x02, 0x00, 0x00, 0x00, 0x00, 0xA2)
        XCTAssertEqual([[0, 1]], pairs(matcher.match(advert(name: "Anchor A", blocks: [a2]))))
    }

    /// MAC 을 읽을 수 없는 등록 기기는 이름이 맞아도 맞추지 않는다.
    func testAnchorWithoutMac_isNotMatchedEvenByName() {
        XCTAssertTrue(matcher.match(advert(name: "No Mac")).isEmpty)
    }

    /// 이름 맞추기를 끄면(Android 와 같은 규칙) 이름만으로는 아무것도 맞지 않는다 — MAC 은 그대로 맞춘다.
    func testMatchByNameOff_nameAloneMatchesNothing() {
        let macOnly = BleAnchorMatcher(floors: floors, matchByName: false)
        XCTAssertTrue(macOnly.match(advert(name: "Anchor A")).isEmpty)
        XCTAssertTrue(macOnly.match(advert(name: "Shared Name")).isEmpty)
        XCTAssertEqual([[0, 0]], pairs(macOnly.match(advert(address: "02:00:00:00:00:A1", name: "Display One"))))
        XCTAssertEqual([[0, 1]], pairs(macOnly.match(advert(blocks: [bytes(0x02, 0x00, 0x00, 0x00, 0x00, 0xA2)]))))
    }

    func testAddressWinsOverName() {
        XCTAssertEqual([[0, 0]], pairs(matcher.match(advert(address: "02:00:00:00:00:A1", name: "Display One"))))
    }

    func testUnregisteredAdvert_matchesNothing() {
        XCTAssertTrue(matcher.match(advert(address: "02:00:00:00:00:EE", name: "Someone Else")).isEmpty)
        XCTAssertTrue(matcher.match(advert(blocks: [bytes(0x02, 0x00, 0x00)])).isEmpty) // 6바이트 미만
        XCTAssertTrue(matcher.match(advert(name: "  ")).isEmpty, "이름 없는 광고가 디바이스 이름 없는 등록 기기와 맞으면 안 된다")
        XCTAssertTrue(matcher.match(advert()).isEmpty)
    }

    func testParseMac_rejectsOtherShapes() {
        XCTAssertEqual(0x0200_0000_00A1, BleAnchorMatcher.parseMac("02:00:00:00:00:a1"))
        XCTAssertEqual(0x0200_0000_00A1, BleAnchorMatcher.parseMac("0200000000A1"))
        XCTAssertNil(BleAnchorMatcher.parseMac(nil))
        XCTAssertNil(BleAnchorMatcher.parseMac(""))
        XCTAssertNil(BleAnchorMatcher.parseMac("02:00:00:00:00"))
        XCTAssertNil(BleAnchorMatcher.parseMac("02:00:00:00:00:A1:FF"))
        XCTAssertNil(BleAnchorMatcher.parseMac("02:00:00:00:00:ZZ"))
    }
}
