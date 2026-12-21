//
//  BleRadioMap.swift
//  서버가 준 한 층의 전파지도(칸 + 등록 기기의 수집값)를 좌표 계산이 쓰는 모양으로 바꾼다 — Android `BleRadioMap.kt` 와 같다.
//
//  · 서버는 등록 기기 것만 걸러서 준다. 가중치 같은 계산값은 오지 않는다 — 여기서 만든다([RadioMapIndex.build]).
//  · 칸 좌표는 수집한 그대로다(방 모서리가 0,0). 도면 좌표로 옮기는 값([offsetX]·[offsetY])은 따로 들고 있다가
//    좌표를 내보낼 때 더한다.
//  · 일부 칸만 수집한 지도(sparse)는 아직 다루지 않는다 — 그런 층은 좌표 없이 층만 알린다.
//  · ⚠️ 칸 수에 따라 오래 걸린다(거리 감쇠 맞추기가 기기 × 칸²) — 메인 스레드 밖에서 만든다.
//

import Foundation

final class BleRadioMap {
    let index: RadioMapIndex
    /// 도면 좌표 = 칸 좌표 + 이 값.
    let offsetX: Double
    let offsetY: Double
    /// 도면 위쪽을 볼 때의 나침반 값(도). 모르면 nil.
    let compassDeg: Double?
    private let indexByAnchorId: [Int64: Int]

    private init(index: RadioMapIndex, offsetX: Double, offsetY: Double, compassDeg: Double?, indexByAnchorId: [Int64: Int]) {
        self.index = index
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.compassDeg = compassDeg
        self.indexByAnchorId = indexByAnchorId
    }

    /// 계산에 들어간 등록 기기 수.
    var deviceCount: Int { indexByAnchorId.count }

    /// 등록 기기 번호([BleAnchor.id]) → 계산 안의 기기 번호. 계산에서 빠진 기기는 -1.
    func anchorIndex(_ anchorId: Int64) -> Int { indexByAnchorId[anchorId] ?? -1 }

    /// 만든 결과 — 쓸 수 있는 지도이거나, 못 쓰는 사유.
    enum Outcome {
        case ready(BleRadioMap)

        /// - Parameter reason: 로그에 실을 짧은 사유.
        case unusable(reason: String)
    }

    /// 수집한 칸이 이보다 적은 지도로는 계산하지 않는다.
    static let minCells = 10

    private static let statusBlocked = "BLOCKED"
    private static let minGridSizeM = 0.1
    /// 칸 한 변이 이보다 큰 지도는 쓰지 않는다 — 반경이 칸 크기에 비례해 커져(CellGraph) 칸 찾기가 끝없이 돈다. 수집 칸은 1 m 안팎이다.
    private static let maxGridSizeM = 10.0
    /// 칸 좌표(m)가 이 밖이면 서버 값이 잘못된 것이다 — 쓰지 않는다.
    private static let maxCoordM = 10_000.0
    /// 칸(막힌 칸 포함) 한 변이 이보다 길면 잘못된 값이다 — 벽 판정이 칸 넓이만큼 바구니를 만들다 메모리를 다 쓴다(CellGraph).
    private static let maxCellSideM = 100.0

    /// - Parameter anchors: 이 층에 등록된 기기 — 이름을 여기서 가져온다(수집값에는 기기 번호와 주소만 온다).
    static func from(_ res: ResRadioMap, anchors: [BleAnchor]) -> Outcome {
        if !res.hasMap { return .unusable(reason: "no map") }
        if res.sparse { return .unusable(reason: "sparse map") }
        guard let gridSizeM = res.gridSizeM, gridSizeM > minGridSizeM, gridSizeM <= maxGridSizeM else {
            return .unusable(reason: "grid size")
        }

        var collected: [MapCell] = []
        var blocked: [MapCell] = []
        var uncollected = 0
        for c in res.cells {
            // 터무니없는 칸 좌표(숫자 아님·너무 멀다·너무 크다)는 앱을 멈추게 할 수 있다 — 그 층은 층만 알린다.
            guard isSane(c) else { return .unusable(reason: "cell bounds") }
            let cell = MapCell(index: 0, gridNo: c.gridNo, gridX: c.gridX, gridY: c.gridY,
                               x0: c.x0, x1: c.x1, y0: c.y0, y1: c.y1, cx: c.cx, cy: c.cy)
            if c.status == statusBlocked {
                blocked.append(cell.with(index: -1))
            } else if c.scanCount > 0 {
                collected.append(cell)
            } else {
                uncollected += 1
            }
        }
        // 갈 수 있는데 수집하지 않은 칸이 있으면 빈 칸을 메우는 계산이 따로 필요하다 — 아직 없다.
        if uncollected > 0 { return .unusable(reason: "uncollected cells=\(uncollected)") }
        if collected.count < minCells { return .unusable(reason: "cells=\(collected.count)") }

        // 등록 기기 하나는 신호원 하나다 — 이름으로 맞춘 기기에 수집 주소가 여럿이면 수집값이 많은 쪽만 쓴다.
        // (Kotlin LinkedHashMap — 처음 넣은 순서를 지키고, 바꿔 넣어도 자리는 그대로다.)
        var anchorOrder: [Int64] = []
        var byAnchor: [Int64: RadioMapDevice] = [:]
        for d in res.devices {
            if KChar.isBlank(d.mac) { continue }
            if let kept = byAnchor[d.anchorId] {
                if d.rssi.count > kept.rssi.count { byAnchor[d.anchorId] = d }
            } else {
                anchorOrder.append(d.anchorId)
                byAnchor[d.anchorId] = d
            }
        }
        var names: [Int64: String] = [:]
        for a in anchors { names[a.id] = a.name }
        var rows: [RadioScanRow] = []
        rows.reserveCapacity(byAnchor.values.reduce(0) { $0 + $1.rssi.count })
        for anchorId in anchorOrder {
            guard let d = byAnchor[anchorId] else { continue }   // anchorOrder 는 byAnchor 의 키뿐이다 — 늘 있다
            let name = names[anchorId] ?? ""
            let count = Swift.min(d.gridNo.count, d.round.count, d.rssi.count, d.hitCount.count)
            for i in 0..<count {
                let rssi = d.rssi[i]
                rows.append(
                    RadioScanRow(
                        gridNo: d.gridNo[i],
                        scanRound: d.round[i],
                        imuAngle: 0.0,
                        mac: d.mac,
                        name: name,
                        rssi: rssi,
                        // 최소·최대가 없는 줄은 이미 다듬은 대표값이다 — 한 번 더 깎이지 않게 대표값을 그대로 넣는다.
                        rssiMin: (i < d.rssiMin.count ? d.rssiMin[i] : nil) ?? rssi,
                        rssiMax: (i < d.rssiMax.count ? d.rssiMax[i] : nil) ?? rssi,
                        hitCount: d.hitCount[i],
                        isValidAnchor: true
                    )
                )
            }
        }

        let index: RadioMapIndex
        do {
            index = try RadioMapIndex.build(
                validCells: collected,
                blockedCells: blocked,
                rows: rows,
                gridSizeM: gridSizeM,
                mapNorthOverrideDeg: res.mapNorthCompassDeg
            )
        } catch {
            // 층 전체에서 고르게 들린 기기가 모자라다.
            let message = (error as? RadioMapIndex.BuildError)?.message ?? "\(error)"
            return .unusable(reason: "devices=\(byAnchor.count) (\(message))")
        }

        var indexByAnchorId: [Int64: Int] = [:]
        for anchorId in anchorOrder {
            if let d = byAnchor[anchorId], let i = index.anchorIndexByMac[d.mac.uppercased()] { indexByAnchorId[anchorId] = i }
        }
        return .ready(BleRadioMap(index: index, offsetX: res.offsetX, offsetY: res.offsetY,
                                  compassDeg: res.mapNorthCompassDeg, indexByAnchorId: indexByAnchorId))
    }
    /// 칸 좌표가 쓸 만한가 — 모두 숫자이고 [maxCoordM] 안이며, 칸 한 변이 [maxCellSideM] 이하.
    private static func isSane(_ c: RadioMapCell) -> Bool {
        let values: [Double] = [c.x0, c.x1, c.y0, c.y1, c.cx, c.cy]
        for v in values where !(v.isFinite && abs(v) <= maxCoordM) { return false }
        return abs(c.x1 - c.x0) <= maxCellSideM && abs(c.y1 - c.y0) <= maxCellSideM
    }
}
