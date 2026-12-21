//
//  BleDTOs.swift
//  UWB 를 못 쓰는 폰의 BLE 측위가 콘솔에서 받는 두 응답(Android `Dtos.kt` 의 BLE 부분과 같은 모양).
//
//  · GET /positioning/ble-anchors — 이 키의 고객사가 등록한 고정 BLE 기기를 건물·층으로 묶은 목록(초기화 때 한 번).
//  · GET /positioning/buildings/{buildingId}/floor/{floorId}/radio-map — 한 층의 전파지도(층을 잡은 뒤 한 번).
//  · 없는 칸·null 은 기본값으로 읽는다(Android `coerceInputValues` 와 같다) — 지도가 없는 층은 값이 null 로 온다.
//  · 좌표는 GeoSpace 층 로컬 미터다 — 원점 도면 왼쪽 아래, y 위로(좌표 콜백·서버 좌표와 같은 기준).
//

import Foundation

/// GET /positioning/ble-anchors 응답.
struct ResBleAnchors: Decodable, Equatable {
    let floors: [BleAnchorFloor]

    init(floors: [BleAnchorFloor] = []) { self.floors = floors }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        floors = (try? c.decodeIfPresent(LossyArray<BleAnchorFloor>.self, forKey: .floors))?.elements ?? []
    }

    private enum CodingKeys: String, CodingKey { case floors }
}

/// 한 층에 등록된 고정 BLE 기기들. 건물·층 ID 는 공간 조회(`floors(buildingId:)`)가 주는 값과 같다.
struct BleAnchorFloor: Decodable, Equatable {
    let buildingId: String
    let floorId: String
    let anchors: [BleAnchor]

    init(buildingId: String, floorId: String, anchors: [BleAnchor]) {
        self.buildingId = buildingId
        self.floorId = floorId
        self.anchors = anchors
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        buildingId = (try? c.decodeIfPresent(String.self, forKey: .buildingId)) ?? ""
        floorId = (try? c.decodeIfPresent(FlexibleID.self, forKey: .floorId))?.value ?? ""
        anchors = (try? c.decodeIfPresent(LossyArray<BleAnchor>.self, forKey: .anchors))?.elements ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case buildingId = "building_id", floorId = "floor_id", anchors
    }
}

/// 등록된 고정 BLE 기기 하나. 스캔 결과와는 `mac` 으로 맞춘다 — iPhone 은 스캔에서 기기 주소를 주지 않아 광고 안에 든
/// MAC 으로 맞추고, 광고에 MAC 이 없는 기기(AN500)는 광고에 실린 이름을 `name`(디바이스 이름)과 맞춘다(BleAnchorMatcher).
struct BleAnchor: Decodable, Equatable {
    let id: Int64
    /// 디바이스 이름 — 콘솔에서 붙인 별칭.
    let name: String
    /// 콘솔은 반드시 받는다(보안). 옛 데이터라 없거나 읽을 수 없으면 이 기기는 맞추지 않는다.
    let mac: String?
    let x: Double?
    let y: Double?
    let z: Double?
    /// 그 층의 마스터 기기(층마다 한 대). 마스터가 들리면 그 층으로 바로 정한다. 없으면(옛 서버) false.
    let isMaster: Bool

    init(id: Int64, name: String, mac: String? = nil, x: Double? = nil, y: Double? = nil, z: Double? = nil,
         isMaster: Bool = false) {
        self.id = id; self.name = name; self.mac = mac; self.x = x; self.y = y; self.z = z; self.isMaster = isMaster
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(Int64.self, forKey: .id)) ?? 0
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        mac = try? c.decodeIfPresent(String.self, forKey: .mac)
        x = try? c.decodeIfPresent(Double.self, forKey: .x)
        y = try? c.decodeIfPresent(Double.self, forKey: .y)
        z = try? c.decodeIfPresent(Double.self, forKey: .z)
        isMaster = (try? c.decodeIfPresent(Bool.self, forKey: .isMaster)) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, mac, x, y, z, isMaster = "is_master"
    }
}

/// 한 층의 BLE 전파지도. 지도가 없는 층은 `hasMap` 이 false 이고 나머지가 비어 온다.
/// 칸 좌표는 수집한 그대로다(방 모서리가 0,0, y 위로). GeoSpace 층 로컬 미터 = 칸 좌표 + (`offsetX`, `offsetY`).
struct ResRadioMap: Decodable, Equatable {
    let buildingId: String
    let floorId: String
    let hasMap: Bool
    let version: Int
    /// 일부 칸만 수집한 지도인가 — 아직 다루지 않는다.
    let sparse: Bool
    /// 칸 한 변(m).
    let gridSizeM: Double?
    /// 도면 위쪽(+y)을 볼 때의 나침반 값(도). 모르면 nil — 걸으면서 찾는다.
    let mapNorthCompassDeg: Double?
    let offsetX: Double
    let offsetY: Double
    let cells: [RadioMapCell]
    let devices: [RadioMapDevice]

    init(buildingId: String = "", floorId: String = "", hasMap: Bool = false, version: Int = 0, sparse: Bool = false,
         gridSizeM: Double? = nil, mapNorthCompassDeg: Double? = nil, offsetX: Double = 0, offsetY: Double = 0,
         cells: [RadioMapCell] = [], devices: [RadioMapDevice] = []) {
        self.buildingId = buildingId; self.floorId = floorId; self.hasMap = hasMap; self.version = version
        self.sparse = sparse; self.gridSizeM = gridSizeM; self.mapNorthCompassDeg = mapNorthCompassDeg
        self.offsetX = offsetX; self.offsetY = offsetY; self.cells = cells; self.devices = devices
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        buildingId = (try? c.decodeIfPresent(String.self, forKey: .buildingId)) ?? ""
        floorId = (try? c.decodeIfPresent(FlexibleID.self, forKey: .floorId))?.value ?? ""
        hasMap = (try? c.decodeIfPresent(Bool.self, forKey: .hasMap)) ?? false
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 0
        sparse = (try? c.decodeIfPresent(Bool.self, forKey: .sparse)) ?? false
        gridSizeM = try? c.decodeIfPresent(Double.self, forKey: .gridSizeM)
        mapNorthCompassDeg = try? c.decodeIfPresent(Double.self, forKey: .mapNorthCompassDeg)
        offsetX = (try? c.decodeIfPresent(Double.self, forKey: .offsetX)) ?? 0
        offsetY = (try? c.decodeIfPresent(Double.self, forKey: .offsetY)) ?? 0
        cells = (try? c.decodeIfPresent(LossyArray<RadioMapCell>.self, forKey: .cells))?.elements ?? []
        devices = (try? c.decodeIfPresent(LossyArray<RadioMapDevice>.self, forKey: .devices))?.elements ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case buildingId = "building_id", floorId = "floor_id", hasMap = "has_map", version, sparse
        case gridSizeM = "grid_size_m", mapNorthCompassDeg = "map_north_compass_deg"
        case offsetX = "offset_x", offsetY = "offset_y", cells, devices
    }
}

/// 전파지도의 칸 하나. `status` 가 `BLOCKED` 면 들어갈 수 없는 칸이다.
struct RadioMapCell: Decodable, Equatable {
    let gridNo: Int
    let gridX: Int
    let gridY: Int
    let x0: Double
    let x1: Double
    let y0: Double
    let y1: Double
    let cx: Double
    let cy: Double
    let status: String
    let scanCount: Int

    init(gridNo: Int, gridX: Int, gridY: Int, x0: Double, x1: Double, y0: Double, y1: Double,
         cx: Double, cy: Double, status: String, scanCount: Int) {
        self.gridNo = gridNo; self.gridX = gridX; self.gridY = gridY
        self.x0 = x0; self.x1 = x1; self.y0 = y0; self.y1 = y1; self.cx = cx; self.cy = cy
        self.status = status; self.scanCount = scanCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? 0 }
        func i(_ k: CodingKeys) -> Int { (try? c.decodeIfPresent(Int.self, forKey: k)) ?? 0 }
        gridNo = i(.gridNo); gridX = i(.gridX); gridY = i(.gridY)
        x0 = d(.x0); x1 = d(.x1); y0 = d(.y0); y1 = d(.y1); cx = d(.cx); cy = d(.cy)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
        scanCount = i(.scanCount)
    }

    private enum CodingKeys: String, CodingKey {
        case gridNo = "grid_no", gridX = "grid_x", gridY = "grid_y", x0, x1, y0, y1, cx, cy, status
        case scanCount = "scan_count"
    }
}

/// 등록 기기 하나의 수집값. 같은 자리끼리 한 줄이다 — `gridNo[i]` 칸에서 `round[i]` 방향(1~4)으로 잰 값이
/// `rssi[i]`·`rssiMin[i]`·`rssiMax[i]`·`hitCount[i]`.
struct RadioMapDevice: Decodable, Equatable {
    /// 등록 기기 번호 — `BleAnchor.id` 와 같다.
    let anchorId: Int64
    /// 수집할 때 들린 주소.
    let mac: String
    let gridNo: [Int]
    let round: [Int]
    let rssi: [Int]
    /// 최소·최대는 없는 줄이 있다(nil).
    let rssiMin: [Int?]
    let rssiMax: [Int?]
    let hitCount: [Int]

    init(anchorId: Int64, mac: String, gridNo: [Int], round: [Int], rssi: [Int],
         rssiMin: [Int?], rssiMax: [Int?], hitCount: [Int]) {
        self.anchorId = anchorId; self.mac = mac; self.gridNo = gridNo; self.round = round; self.rssi = rssi
        self.rssiMin = rssiMin; self.rssiMax = rssiMax; self.hitCount = hitCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        anchorId = (try? c.decodeIfPresent(Int64.self, forKey: .anchorId)) ?? 0
        mac = (try? c.decodeIfPresent(String.self, forKey: .mac)) ?? ""
        gridNo = (try? c.decodeIfPresent([Int].self, forKey: .gridNo)) ?? []
        round = (try? c.decodeIfPresent([Int].self, forKey: .round)) ?? []
        rssi = (try? c.decodeIfPresent([Int].self, forKey: .rssi)) ?? []
        rssiMin = (try? c.decodeIfPresent([Int?].self, forKey: .rssiMin)) ?? []
        rssiMax = (try? c.decodeIfPresent([Int?].self, forKey: .rssiMax)) ?? []
        hitCount = (try? c.decodeIfPresent([Int].self, forKey: .hitCount)) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case anchorId = "anchor_id", mac, gridNo = "grid_no", round, rssi
        case rssiMin = "rssi_min", rssiMax = "rssi_max", hitCount = "hit_count"
    }
}
