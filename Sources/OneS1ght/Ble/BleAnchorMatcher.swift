//
//  BleAnchorMatcher.swift
//  스캔으로 들은 광고가 「등록된 고정 BLE 기기 중 어느 것인가」를 가린다 — Android `BleAnchorMatcher.kt` 와 같다.
//
//  등록 정보는 MAC(필수 — 콘솔이 보안을 위해 반드시 받는다)과 디바이스 이름(별칭) 둘이다(콘솔 `/positioning/ble-anchors`).
//  맞추는 순서:
//    ① 스캔이 준 기기 주소 = 등록 MAC
//    ② 광고 안(제조사 데이터·서비스 데이터)에 등록 MAC 이 들어 있다 — 주소를 바꿔 가며 광고하는 기기가
//       진짜 MAC 을 데이터에 싣는 경우. 바이트 순서는 기기마다 달라 앞·뒤 두 방향을 다 본다
//    ③ (iOS 만) 광고에 실린 이름 = 디바이스 이름(띄어쓰기·대소문자 무시) — [matchByName]
//
//  ①·② 는 Android·iOS 공통 규칙이다 — iOS 는 스캔에서 기기 주소를 주지 않아 ① 을 쓸 수 없다(address 는 nil).
//  Android 는 ①·② 만 쓴다(MAC 으로만 맞춘다). MAC 을 읽을 수 없는 등록 기기는 어느 규칙으로도 맞추지 않는다.
//  상태가 없고 CoreBluetooth 를 쓰지 않는다(맥 테스트로 그대로 돈다).
//

import Foundation

/// 스캔으로 들은 광고 한 건 — 맞추는 데 쓰는 것만 담는다.
struct BleAdvert {
    /// 스캔이 준 기기 주소(`AA:BB:CC:DD:EE:FF`). 모르면 nil(iOS 는 늘 nil).
    let address: String?
    /// 광고에 실린 이름(디바이스 이름과 맞춰 본다). 없으면 nil.
    let name: String?
    /// 광고에 실린 제조사 데이터·서비스 데이터 덩어리들.
    let dataBlocks: [Data]
    /// 수신 세기(dBm).
    let rssi: Int
    /// 수신 시각 — 단조 시계 ms(`BleClock`). 콜백이 늦게 와도 실제로 받은 때다.
    let atMs: Int64
    /// 폰이 그 기기에 붙인 식별자(iOS `CBPeripheral.identifier` — 폰마다 다르다). 같은 디바이스 이름을 서로 다른 기기가
    /// 광고하는지 가리는 데 쓴다(BleFloorProvider ② 이름 겹침). 모르면 nil(Android · 테스트).
    var peripheralId: UUID? = nil
}

/// - Parameters:
///   - floors: 등록 목록. 결과의 층 번호·기기 번호는 이 목록의 순서다.
///   - matchByName: 광고에 실린 이름을 디바이스 이름과 맞춰 볼지 — [matchByNameDefault].
final class BleAnchorMatcher {

    /// ③ 이름 맞추기를 쓰는가 — **iOS 만 켠다.**
    ///
    /// iPhone 은 스캔 MAC 을 주지 않아, 광고에 MAC 이 없는 기기(AN500)는 디바이스 이름으로 맞추고 흉내 막기(①②③)로 지킨다 —
    /// ① 층은 그 층 기기 둘 이상(마스터가 있으면 마스터 포함)이 함께 들려야 정한다(BleFloorDetector) · ② 같은 이름을 그 이름으로
    /// 등록된 기기 수(층을 걸쳐 센 수)보다 많은 기기가 함께 광고하면 그 이름의 등록 기기를 세션 동안 버린다(E3011) · ③ 전파지도와
    /// 계속 어긋나는 기기는 좌표 계산에서 뺀다(E3011).
    /// 이름은 누구나 같은 이름으로 광고할 수 있어 MAC 보다 약하다 — 그래서 광고 데이터에서 MAC 을 찾으면 늘 그쪽이 먼저고
    /// (②가 ③보다 앞), MAC 을 읽을 수 없는 등록 기기는 이름으로도 맞추지 않는다. Android 는 스캔 주소를 받으므로 이 규칙이
    /// 없다(MAC 으로만 맞춘다).
    static let matchByNameDefault = true

    /// 알아본 기기 — [floor] 번째 층의 [anchor] 번째 기기. [byName] = ③ 디바이스 이름으로 맞췄다(MAC 이 아니라).
    struct Hit: Equatable {
        let floor: Int
        let anchor: Int
        var byName = false
    }

    private var byMac: [Int64: Hit] = [:]

    /// 광고 안에서 찾을 값 — 등록 MAC 과 그 바이트를 뒤집은 것.
    private var byMacInData: [Int64: Hit] = [:]

    /// 같은 디바이스 이름이 여러 층에 등록될 수 있다 — 그러면 그 층들 모두에 들린 것으로 친다. [matchByName] 이 꺼져 있으면 비어 있다.
    private var byName: [String: [Hit]] = [:]

    init(floors: [BleAnchorFloor], matchByName: Bool = BleAnchorMatcher.matchByNameDefault) {
        for (f, floor) in floors.enumerated() {
            for (a, anchor) in floor.anchors.enumerated() {
                // MAC 을 읽을 수 없는 등록 기기는 맞추지 않는다 — 이름으로도(이름만으로는 누구 것인지 가릴 수 없다).
                guard let mac = BleAnchorMatcher.parseMac(anchor.mac) else { continue }
                let hit = Hit(floor: f, anchor: a)
                if byMac[mac] == nil { byMac[mac] = hit }
                if byMacInData[mac] == nil { byMacInData[mac] = hit }
                let rev = BleAnchorMatcher.reversed(mac)
                if byMacInData[rev] == nil { byMacInData[rev] = hit }
                guard matchByName else { continue }
                let key = BleAnchorMatcher.nameKey(anchor.name)
                if !key.isEmpty { byName[key, default: []].append(Hit(floor: f, anchor: a, byName: true)) }
            }
        }
    }

    /// 이 광고가 등록 기기의 것이면 그 기기(들), 아니면 빈 목록.
    func match(_ adv: BleAdvert) -> [Hit] {
        if let address = BleAnchorMatcher.parseMac(adv.address), let hit = byMac[address] { return [hit] }
        if !byMacInData.isEmpty {
            for block in adv.dataBlocks {
                if let hit = findMac(block) { return [hit] }
            }
        }
        guard let name = adv.name else { return [] }
        return byName[BleAnchorMatcher.nameKey(name)] ?? []
    }

    /// 덩어리 안의 연속 6바이트가 등록 MAC(앞 방향 또는 뒤집힌 것)이면 그 기기.
    private func findMac(_ block: Data) -> Hit? {
        if block.count < BleAnchorMatcher.macBytes { return nil }
        var window: Int64 = 0
        for (i, byte) in block.enumerated() {
            window = ((window << 8) | Int64(byte)) & BleAnchorMatcher.macMask
            if i >= BleAnchorMatcher.macBytes - 1, let hit = byMacInData[window] { return hit }
        }
        return nil
    }

    private static let macBytes = 6
    private static let macMask: Int64 = 0xFFFF_FFFF_FFFF

    /// `AA:BB:CC:DD:EE:FF`(대소문자·구분자 `:` `-` 무관) → 48비트 값. 모양이 다르면 nil.
    static func parseMac(_ text: String?) -> Int64? {
        guard let text else { return nil }
        var value: Int64 = 0
        var digits = 0
        for c in text.utf16 {
            if c == 0x3A || c == 0x2D { continue }   // ':' '-'
            let d = KChar.digit16(c)
            if d < 0 { return nil }
            value = (value << 4) | Int64(d)
            digits += 1
            if digits > macBytes * 2 { return nil }
        }
        return digits == macBytes * 2 ? value : nil
    }

    private static func reversed(_ mac: Int64) -> Int64 {
        var out: Int64 = 0
        var rest = UInt64(bitPattern: mac)
        for _ in 0..<macBytes {
            out = (out << 8) | Int64(rest & 0xFF)
            rest >>= 8
        }
        return out
    }

    /// 이름 비교용 — 띄어쓰기를 빼고 소문자로(Kotlin `isWhitespace` · `lowercaseChar` 와 같은 규칙).
    static func nameKey(_ name: String) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(name.utf16.count)
        for c in name.utf16 where !KChar.isWhitespace(c) { units.append(KChar.lowercase(c)) }
        return String(decoding: units, as: UTF16.self)
    }
}
