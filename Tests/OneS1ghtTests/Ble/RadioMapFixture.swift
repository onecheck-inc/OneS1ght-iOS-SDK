//
//  RadioMapFixture.swift
//  BLE 좌표 계산 테스트용 지어낸 방과 가짜 움직임 — Android `RadioMapFixture.kt`(+ FakeMotion) 와 같다.
//

import Foundation
@testable import OneS1ght

/// 테스트용 전파지도 — 가로 8칸 × 세로 5칸(1 m 칸) 방의 네 모서리에 기기를 하나씩 둔 것으로 지어냈다.
/// 세기는 거리로만 정했다(멀수록 약하다). 값은 전부 지어낸 것이다.
enum RadioMapFixture {

    static let building = "b-1"
    static let floorId = "3"
    static let cols = 8
    static let rows = 5
    static let offsetX = 0.5
    static let offsetY = 0.4

    /// 들어갈 수 없는 칸 하나(왼쪽 위 모서리).
    static let blockedGridNo = (rows - 1) * cols + 1

    struct Device {
        let id: Int64
        let mac: String
        let x: Double
        let y: Double
    }

    static let devices = [
        Device(id: 11, mac: "02:00:00:00:00:A1", x: 0.0, y: 0.0),
        Device(id: 12, mac: "02:00:00:00:00:A2", x: Double(cols), y: 0.0),
        Device(id: 13, mac: "02:00:00:00:00:A3", x: 0.0, y: Double(rows)),
        Device(id: 14, mac: "02:00:00:00:00:A4", x: Double(cols), y: Double(rows)),
    ]

    /// 칸 좌표 ([x], [y]) 에서 [device] 가 들리는 세기.
    static func rssiAt(_ device: Device, _ x: Double, _ y: Double) -> Int {
        let d = hypot(x - device.x, y - device.y).kCoerceAtLeast(0.5)
        return kotlinRoundToInt(-45.0 - 22.0 * log10(d))
    }

    /// Kotlin `Double.roundToInt()`(= `Math.round`) — 반은 +∞ 쪽으로 올린다(-45.5 → -45).
    static func kotlinRoundToInt(_ v: Double) -> Int {
        let f = Foundation.floor(v)
        return Int(v - f >= 0.5 ? f + 1 : f)
    }

    static func anchors() -> [BleAnchor] { devices.map { BleAnchor(id: $0.id, name: "Anchor \($0.id)", mac: $0.mac) } }

    static func floor() -> BleAnchorFloor { BleAnchorFloor(buildingId: building, floorId: floorId, anchors: anchors()) }

    static func cells() -> [RadioMapCell] {
        (0..<rows).flatMap { gy in
            (0..<cols).map { gx in
                let gridNo = gy * cols + gx + 1
                let blocked = gridNo == blockedGridNo
                return RadioMapCell(
                    gridNo: gridNo, gridX: gx, gridY: gy,
                    x0: Double(gx), x1: Double(gx) + 1.0, y0: Double(gy), y1: Double(gy) + 1.0,
                    cx: Double(gx) + 0.5, cy: Double(gy) + 0.5,
                    status: blocked ? "BLOCKED" : "DONE",
                    scanCount: blocked ? 0 : 4
                )
            }
        }
    }

    static func device(_ d: Device, cells: [RadioMapCell] = cells()) -> RadioMapDevice {
        var gridNo: [Int] = []
        var round: [Int] = []
        var rssi: [Int] = []
        for c in cells {
            if c.status == "BLOCKED" { continue }
            for r in 1...4 {
                gridNo.append(c.gridNo)
                round.append(r)
                rssi.append(rssiAt(d, c.cx, c.cy))
            }
        }
        return RadioMapDevice(
            anchorId: d.id, mac: d.mac, gridNo: gridNo, round: round, rssi: rssi,
            rssiMin: rssi.map { $0 - 2 }, rssiMax: rssi.map { $0 + 2 }, hitCount: rssi.map { _ in 10 }
        )
    }

    static func response(
        cells: [RadioMapCell] = cells(),
        devices: [RadioMapDevice]? = nil,
        compassDeg: Double? = 90.0,
        sparse: Bool = false,
        gridSizeM: Double? = 1.0
    ) -> ResRadioMap {
        ResRadioMap(
            buildingId: building, floorId: floorId, hasMap: true, version: 1, sparse: sparse,
            gridSizeM: gridSizeM, mapNorthCompassDeg: compassDeg, offsetX: offsetX, offsetY: offsetY,
            cells: cells, devices: devices ?? self.devices.map { device($0, cells: cells) }
        )
    }

    static func map() -> BleRadioMap {
        guard case .ready(let map) = BleRadioMap.from(response(), anchors: anchors()) else {
            fatalError("fixture map must be usable")
        }
        return map
    }
}

/// 가짜 움직임 — 테스트가 걸음과 방향을 직접 넣는다. 방향은 처음부터 맞춰진 것으로 둔다.
///
/// Android 의 `failOnStart`·`failOnDrain`(예외 흉내)은 없다 — Swift `MotionSource` 는 던지지 않는다.
final class FakeMotion: MotionSource {
    var starts = 0
    var stops = 0
    var compassOffsetDeg: Double?
    var moving = false

    var hasHeading = true
    var gyroHeadingDeg = 0.0
    var mapHeadingDeg = 0.0
    var headingConfirmed = true
    var lastStepMs: Int64 = 0
    var pdrX = 0.0
    var pdrY = 0.0

    private var pending: [StepEvent] = []

    /// [headingDeg](0 = 도면 위쪽, 90 = 오른쪽) 로 한 걸음.
    func step(atMs: Int64, lengthM: Double, headingDeg: Double) {
        moving = true
        mapHeadingDeg = headingDeg
        gyroHeadingDeg = headingDeg
        lastStepMs = atMs
        pdrX += lengthM * sin(KMath.toRadians(headingDeg))
        pdrY += lengthM * cos(KMath.toRadians(headingDeg))
        pending.append(StepEvent(timeMs: atMs, lengthM: lengthM, mapHeadingDeg: headingDeg, rawGyroDeg: headingDeg))
    }

    func start(compassOffsetDeg: Double?, sparseFastEntry: Bool) {
        starts += 1
        self.compassOffsetDeg = compassOffsetDeg
    }

    func stop() {
        stops += 1
    }

    func drainSteps() -> [StepEvent] {
        defer { pending.removeAll() }
        return pending
    }

    func isMoving(nowMs: Int64) -> Bool { moving }

    func applyHeadingCorrection(_ deg: Double) {}

    func confirmHeadingAuto(newOffsetDeg: Double) {
        headingConfirmed = true
    }

    func confirmHeadingByTrajectory() {
        headingConfirmed = true
    }
}
