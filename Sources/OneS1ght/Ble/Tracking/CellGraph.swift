//
//  CellGraph.swift
//  칸끼리 어디로 갈 수 있는지. 지도를 받을 때 한 번만 만든다 — Android `CellGraph.kt` 와 같다.
//
//  두 칸 사이를 막힌 칸(벽 · 기둥)이 가로막으면 「못 감」이다. 확률은 갈 수 있는 칸으로만 옮긴다.
//  칸이 기준(0.91m)보다 크면 반경을 칸 크기에 맞춰 늘린다.
//
//  · 칸 쌍은 [farRadiusM] 안에서만 본다. 예전엔 층 전체 쌍(칸 수의 제곱)을 막힌 칸 전부와 맞대어 봐서
//    2,000칸 층에서 13초, 3,500칸 층에서 51초가 걸렸다(메인 스레드 — 앱 응답 없음).
//  · 가까운 칸·막힌 칸은 [bucketM] 칸짜리 바구니로 찾는다 — 쌍마다 막힌 칸 전부를 훑지 않는다.
//

import Foundation

final class CellGraph {
    let n: Int

    /// 칸 중심 좌표(m).
    let cx: [Double]
    let cy: [Double]

    let gridScale: Double

    /// 서 있을 때 확률이 번지는 반경.
    let neighborRadiusM: Double

    /// 걸음으로 옮길 때 먼저 보는 반경. 걸음이 이보다 크면 [farRadiusM] 안을 본다.
    let nearRadiusM: Double

    /// 걸음이 [nearRadiusM] 를 넘을 때 보는 반경. 이 밖의 칸은 한 번의 걸음으로 닿지 않는다(무게 0).
    let farRadiusM: Double

    /// 위치를 고를 때 한 덩어리로 묶는 반경.
    let estimateRadiusM: Double

    /// 칸마다: 갈 수 있고 [neighborRadiusM] 안인 칸(자기 제외).
    let neighbors: [[Int]]

    /// 칸마다: 갈 수 있고 [nearRadiusM] 안인 칸(자기 포함).
    let near: [[Int]]

    /// 칸마다: 갈 수 있고 [farRadiusM] 안인 칸(자기 포함).
    let farPassable: [[Int]]

    /// 칸마다: [estimateRadiusM] 안인 칸(벽과 무관, 자기 포함).
    let withinEstimateRadius: [[Int]]

    init(_ index: RadioMapIndex) {
        let n = index.cellCount
        self.n = n
        let cx = index.cells.map(\.cx)
        let cy = index.cells.map(\.cy)
        self.cx = cx
        self.cy = cy
        gridScale = KMath.max(1.0, index.gridSizeM / GridHmmConstants.baseGridSizeM)
        neighborRadiusM = GridHmmConstants.neighborRadiusM * gridScale
        nearRadiusM = GridHmmConstants.nearRadiusM * gridScale
        farRadiusM = GridHmmConstants.farRadiusM * gridScale
        estimateRadiusM = GridHmmConstants.estimateRadiusM * gridScale

        let cells = Buckets(count: n, x: { cx[$0] }, y: { cy[$0] })
        let walls = WallIndex(index.blockedCells)
        let linkRadius = KMath.max(farRadiusM, KMath.max(nearRadiusM, neighborRadiusM))
        let queryRadius = KMath.max(linkRadius, estimateRadiusM)
        let farR = farRadiusM
        let nearR = nearRadiusM
        let neighborR = neighborRadiusM
        let estimateR = estimateRadiusM

        var nb = [[Int]](repeating: [], count: n)
        var nr = [[Int]](repeating: [], count: n)
        var far = [[Int]](repeating: [], count: n)
        var est = [[Int]](repeating: [], count: n)
        for i in 0..<n {
            nr[i].append(i)
            far[i].append(i)
            cells.forEachWithin(cx[i], cy[i], queryRadius) { j in
                let d = hypot(cx[j] - cx[i], cy[j] - cy[i])
                if d <= estimateR { est[i].append(j) }
                // 쌍은 한 번만 본다(i < j) — 막힘 판정은 방향과 무관하다.
                if j > i && d <= linkRadius && walls.segmentClear(cx[i], cy[i], cx[j], cy[j]) {
                    if d <= farR { far[i].append(j); far[j].append(i) }
                    if d <= nearR { nr[i].append(j); nr[j].append(i) }
                    if d <= neighborR { nb[i].append(j); nb[j].append(i) }
                }
            }
        }
        // 칸 번호 순으로 둔다 — 확률을 더하는 순서가 예전(0 until n 으로 거른 목록)과 같다.
        neighbors = nb.map { $0.sorted() }
        near = nr.map { $0.sorted() }
        farPassable = far.map { $0.sorted() }
        withinEstimateRadius = est.map { $0.sorted() }
    }

    /// 선분을 이 간격(m)으로 찍어 보며 막힌 칸 안에 들어가는지 본다.
    private static let segmentStepM = 0.05

    /// 막힌 칸 가장자리를 이만큼(m) 줄여 본다 — 벽에 스치는 선은 통과로 친다.
    private static let blockShrinkM = 0.02

    /// 바구니 한 변(m). 칸(약 1 m) 몇 개가 들어가는 크기.
    private static let bucketM = 2.0

    /// Kotlin `floor(v / BUCKET_M).toInt()` — 32비트 정수.
    private static func cell(_ v: Double) -> Int { KMath.toInt(floor(v / bucketM)) }

    private static func key(_ bx: Int, _ by: Int) -> Int64 {
        (Int64(Int32(truncatingIfNeeded: bx)) << 32) | (Int64(Int32(truncatingIfNeeded: by)) & 0xFFFF_FFFF)
    }

    /// 점(칸 중심)을 [bucketM] 바구니에 나눠 둔다 — 반경 안의 점만 빠르게 훑는다.
    private struct Buckets {
        private var map: [Int64: [Int]] = [:]

        init(count: Int, x: (Int) -> Double, y: (Int) -> Double) {
            for i in 0..<count { map[CellGraph.key(CellGraph.cell(x(i)), CellGraph.cell(y(i))), default: []].append(i) }
        }

        func forEachWithin(_ px: Double, _ py: Double, _ r: Double, _ action: (Int) -> Void) {
            for bx in KMath.closedRange(CellGraph.cell(px - r), CellGraph.cell(px + r)) {
                for by in KMath.closedRange(CellGraph.cell(py - r), CellGraph.cell(py + r)) {
                    guard let list = map[CellGraph.key(bx, by)] else { continue }
                    for q in list { action(q) }
                }
            }
        }
    }

    /// 막힌 칸을 겹치는 바구니마다 넣어 둔다 — 선분이 지나는 바구니의 막힌 칸만 본다.
    private final class WallIndex {
        private let blocked: [MapCell]
        private var map: [Int64: [Int]] = [:]
        private var seen: [Int]
        private var stamp = 0

        init(_ blocked: [MapCell]) {
            self.blocked = blocked
            seen = [Int](repeating: 0, count: blocked.count)
            for (k, b) in blocked.enumerated() {
                for bx in KMath.closedRange(CellGraph.cell(b.x0), CellGraph.cell(b.x1)) {
                    for by in KMath.closedRange(CellGraph.cell(b.y0), CellGraph.cell(b.y1)) {
                        map[CellGraph.key(bx, by), default: []].append(k)
                    }
                }
            }
        }

        /// 예전 판정과 같다 — 선분을 [segmentStepM] 간격으로 찍어 막힌 칸(가장자리 [blockShrinkM] 줄임) 안에 들어가는지.
        func segmentClear(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Bool {
            if blocked.isEmpty { return true }
            let shrink = CellGraph.blockShrinkM
            let minX = KMath.min(x0, x1)
            let maxX = KMath.max(x0, x1)
            let minY = KMath.min(y0, y1)
            let maxY = KMath.max(y0, y1)
            stamp += 1
            if stamp == Int(Int32.max) {
                for i in seen.indices { seen[i] = 0 }
                stamp = 1
            }
            var candidates: [MapCell] = []
            candidates.reserveCapacity(4)
            for bx in KMath.closedRange(CellGraph.cell(minX), CellGraph.cell(maxX)) {
                for by in KMath.closedRange(CellGraph.cell(minY), CellGraph.cell(maxY)) {
                    guard let list = map[CellGraph.key(bx, by)] else { continue }
                    for k in list {
                        if seen[k] == stamp { continue }
                        seen[k] = stamp
                        let b = blocked[k]
                        if b.x1 - shrink >= minX && b.x0 + shrink <= maxX &&
                            b.y1 - shrink >= minY && b.y0 + shrink <= maxY {
                            candidates.append(b)
                        }
                    }
                }
            }
            if candidates.isEmpty { return true }
            let len = hypot(x1 - x0, y1 - y0)
            let steps = Swift.max(1, KMath.toInt(ceil(len / CellGraph.segmentStepM)))
            for s in 0...steps {
                let t = Double(s) / Double(steps)
                let x = x0 + (x1 - x0) * t
                let y = y0 + (y1 - y0) * t
                for b in candidates {
                    if x > b.x0 + shrink && x < b.x1 - shrink && y > b.y0 + shrink && y < b.y1 - shrink {
                        return false
                    }
                }
            }
            return true
        }
    }
}
