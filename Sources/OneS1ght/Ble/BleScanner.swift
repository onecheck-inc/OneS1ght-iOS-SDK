//
//  BleScanner.swift
//  주변 BLE 광고를 듣는다 — Android `BleScanner.kt` 와 같은 계약, iPhone 은 CoreBluetooth 로 채운다.
//
//  · 받는 것: 광고 하나마다 이름·제조사 데이터·서비스 데이터·세기. iPhone 은 기기 주소(MAC)를 주지 않는다 —
//    등록 기기와는 광고 안에 든 MAC → 디바이스 이름 순으로 맞춘다(BleAnchorMatcher).
//  · iBeacon 광고는 CoreBluetooth 가 걸러서 주지 않는다(Apple 정책). 앵커는 이름이 실린 일반 광고로 맞춘다
//    (2026-12-18 실측: iPhone 12 에서 AN500 이름·TV 광고 안 MAC 으로 5대 다 맞음).
//  · 앞 화면 전용이다. 같은 기기의 광고를 매번 받으려고 AllowDuplicates 를 켠다(배경에서는 iOS 가 무시한다).
//  · 콜백은 메인 큐로 온다(provider 가 메인 한 스레드에서 상태를 만진다).
//

import Foundation

/// 스캔을 못 건 이유.
enum BleScanStart: Equatable {
    case ok
    case bluetoothOff
    case permissionDenied
    case unsupported
    /// 앱 Info.plist 에 `NSBluetoothAlwaysUsageDescription` 이 없다 — 스캔을 걸지 않았다(권한 오류와 같게 다룬다).
    case usageDescriptionMissing
}

/// 앱 Info.plist 의 Bluetooth 사용 설명. 이 문구 없이 CoreBluetooth 를 쓰면 iOS 가 **앱을 그 자리에서 끝낸다**(개인정보 접근 규칙) —
/// SDK 는 CoreBluetooth 를 건드리기 전에 이것부터 보고, 없으면 스캔을 걸지 않고 권한 오류(E2003)로 멈춘다. 앱은 죽지 않는다.
/// 연동 안내(Info.plist 키 표)가 이 키를 요구한다.
enum BleBluetoothUsage {
    static let key = "NSBluetoothAlwaysUsageDescription"

    static func declared(in bundle: Bundle = .main) -> Bool {
        guard let text = bundle.object(forInfoDictionaryKey: key) as? String else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 스캔이 도중에 멈춘 이유.
enum BleScanFailure: Equatable {
    /// Bluetooth 가 꺼졌다 · 권한이 회수됐다 · 기기가 BLE 를 못 한다 — 사람이 풀어야 한다.
    case stopped(BleScanStart)
    /// 그 밖의 실패 — 다시 켜 볼 만하다.
    case other(code: Int)
}

@MainActor
protocol BleScanner: AnyObject {
    /// 스캔을 건다. 이미 걸려 있으면 다시 건다. 결과는 메인에서 `onAdvert` 로, 도중 실패는 `onFailed` 로 온다.
    /// Bluetooth 상태를 아직 모르면(앱 첫 실행 직후) `.ok` 를 돌려주고 상태가 정해지면 스캔하거나 `onFailed` 로 알린다.
    func start(onAdvert: @escaping (BleAdvert) -> Void, onFailed: @escaping (BleScanFailure) -> Void) -> BleScanStart
    func stop()
}

#if canImport(CoreBluetooth) && os(iOS)
import CoreBluetooth

/// CoreBluetooth 스캐너. 한 번 만들어 재사용한다(만들 때 Bluetooth 권한 창이 뜰 수 있다 — 앱이 이미 받았으면 안 뜬다).
@MainActor
final class CoreBluetoothBleScanner: NSObject, BleScanner {

    private var central: CBCentralManager?
    private var onAdvert: ((BleAdvert) -> Void)?
    private var onFailed: ((BleScanFailure) -> Void)?
    /// 스캔을 원하는가 — 상태가 poweredOn 이 되는 순간 걸기 위해 둔다.
    private var wanted = false
    /// Bluetooth 사용 설명을 찾을 Info.plist — 앱 번들.
    var infoBundle: Bundle = .main

    func start(onAdvert: @escaping (BleAdvert) -> Void, onFailed: @escaping (BleScanFailure) -> Void) -> BleScanStart {
        stop()
        // ⚠️ CoreBluetooth(CBManager·CBCentralManager)를 건드리기 전에 본다 — 문구가 없으면 iOS 가 앱을 끝낸다.
        guard BleBluetoothUsage.declared(in: infoBundle) else { return .usageDescriptionMissing }
        // 권한 — 이미 거부됐으면 창을 띄우지 않고 끝낸다(설정에서 풀 일).
        switch CBManager.authorization {
        case .denied, .restricted: return .permissionDenied
        default: break
        }
        self.onAdvert = onAdvert
        self.onFailed = onFailed
        wanted = true
        let c = central ?? CBCentralManager(delegate: self, queue: .main,
                                            options: [CBCentralManagerOptionShowPowerAlertKey: false])
        central = c
        switch c.state {
        case .poweredOn: scan(c); return .ok
        case .poweredOff: clear(); return .bluetoothOff
        case .unauthorized: clear(); return .permissionDenied
        case .unsupported: clear(); return .unsupported
        default: return .ok   // unknown · resetting — 상태가 정해지면 centralManagerDidUpdateState 가 잇는다
        }
    }

    func stop() {
        wanted = false
        if let c = central, c.state == .poweredOn, c.isScanning { c.stopScan() }
        onAdvert = nil
        onFailed = nil
    }

    private func clear() {
        wanted = false
        onAdvert = nil
        onFailed = nil
    }

    private func scan(_ c: CBCentralManager) {
        c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }
}

extension CoreBluetoothBleScanner: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            guard wanted else { return }
            let failure: BleScanStart?
            switch state {
            case .poweredOn: scan(central); failure = nil
            case .poweredOff: failure = .bluetoothOff
            case .unauthorized: failure = .permissionDenied
            case .unsupported: failure = .unsupported
            default: failure = nil   // resetting · unknown — 다시 바뀌길 기다린다
            }
            if let failure {
                let cb = onFailed
                clear()
                cb?(.stopped(failure))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        var blocks: [Data] = []
        // 제조사 데이터는 앞 2바이트가 회사 번호다(Android 는 떼고 준다) — 맞추기는 6바이트 창을 밀어 보므로 그대로 둔다.
        if let m = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data { blocks.append(m) }
        if let sd = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            blocks.append(contentsOf: sd.values)
        }
        let adv = BleAdvert(address: nil, name: name, dataBlocks: blocks, rssi: RSSI.intValue, atMs: BleClock.nowMs(),
                            peripheralId: peripheral.identifier)
        MainActor.assumeIsolated {
            guard wanted else { return }
            onAdvert?(adv)
        }
    }
}
#endif
