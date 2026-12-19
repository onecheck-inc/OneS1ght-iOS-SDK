//
//  GridHmmTypes.swift
//  좌표 계산([GridHmmEngine])에 들어가는 것과 나오는 것 — Android `GridHmmTypes.kt` 와 같다.
//
//  기기 번호는 전부 [RadioMapIndex.anchors] 의 순번이다. 좌표는 칸 좌표(m, 방 모서리 = 0,0)다 —
//  도면 좌표는 층의 offset 을 더한 값이다.
//

import Foundation

/// 폰의 움직임 상태.
enum MotionState {
    /// 가만히 있다.
    case stationary
    /// 걸음이 잡혔다.
    case walking
    /// 흔들리지만 걸음은 없다(손에 들고 돌아서는 중 등).
    case moving
}

/// 한 tick 동안 들린 것.
struct Observation {
    /// 기기별 지금 세기(dBm). 도는 순서가 계산 순서다(합의 끝자리가 여기에 달렸다) —
    /// Android 는 HashMap 이라 [JavaHashMapOrder] 순서로 담는다. 같은 기기는 한 번만 담는다.
    let ble: [(anchor: Int, dbm: Double)]

    /// 들린 적이 있는데 한동안 안 들리는 기기. 그 기기가 세게 들리던 칸일 가능성을 낮춘다.
    let missingStrongBle: [Int]

    /// 기기별 최근 세기의 흔들림(dB). 클수록 그 기기 값을 덜 믿는다.
    let bleSpread: [Int: Double]

    /// 희소 지도에서만 쓰는 값. 희소 지도는 받지 않으므로 늘 비어 있다.
    let missingUnseenTier1Ble: [Int]

    init(ble: [(anchor: Int, dbm: Double)], missingStrongBle: [Int] = [], bleSpread: [Int: Double] = [:],
         missingUnseenTier1Ble: [Int] = []) {
        self.ble = ble
        self.missingStrongBle = missingStrongBle
        self.bleSpread = bleSpread
        self.missingUnseenTier1Ble = missingUnseenTier1Ble
    }
}

/// 한 tick 의 결과.
struct Estimate: Equatable {
    /// 다듬은 좌표(m) — 화면 · 전송에 쓰는 값.
    var x: Double
    var y: Double

    /// 다듬기 전 좌표(m) — 확률이 몰린 곳 근처 상위 칸들의 가중 평균.
    var rawX: Double
    var rawY: Double

    /// 고른 칸(순번 · 칸 번호 · 열 · 행).
    var peakIndex: Int
    var gridNo: Int
    var gridX: Int
    var gridY: Int

    /// 고른 칸 둘레에 몰린 확률(0~1).
    var confidence: Double

    /// 이번 tick 에 반영한 기기 수. 0 이면 이번엔 신호를 반영하지 않았다.
    var bleUsed: Int

    /// 신호를 한 번이라도 반영했는가. false 면 좌표를 믿지 않는다.
    var initialized: Bool = true
}
