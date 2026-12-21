//
//  RadioMapIndex.swift
//  전파지도를 좌표 계산이 읽는 표로 만든다 — Android `RadioMapIndex.kt` 와 같다.
//
//  측위에는 BLE 만 쓴다. Wi-Fi 는 넣지 않는다 — iOS 는 앱이 주변 Wi-Fi 를 스캔할 수 없고,
//  Android 는 앱의 Wi-Fi 스캔 횟수를 OS 가 제한해서 좌표 계산에 쓸 만큼 자주 받을 수 없다.
//
//  지도는 폰을 손에 들고 칸마다 네 방향(도면 위 · 오른쪽 · 아래 · 왼쪽)으로 수집한 것만 받는다.
//  서버가 그렇게 수집한 값만 보관한다.
//
//  · 표는 칸 × 기기 한 줄로 편 [Float] 이다(Android FloatArray) — 칸 c · 기기 a 의 값은 [c * anchorCount + a].
//  · Android 의 희소 지도 갈래(useSparsePipeline — 코드에 false 로 박혀 있다)는 옮기지 않았다. 나머지는 줄마다 같다.
//

import Foundation

struct MapCell: Equatable {
    var index: Int
    let gridNo: Int
    let gridX: Int
    let gridY: Int
    let x0: Double
    let x1: Double
    let y0: Double
    let y1: Double
    let cx: Double
    let cy: Double

    /// Kotlin `copy(index = …)`.
    func with(index: Int) -> MapCell {
        var c = self
        c.index = index
        return c
    }
}

struct RadioScanRow: Equatable {
    let gridNo: Int
    let scanRound: Int
    let imuAngle: Double
    let mac: String
    let name: String
    let rssi: Int
    let rssiMin: Int
    let rssiMax: Int
    let hitCount: Int
    let isValidAnchor: Bool
    var macType: String = ""
    var filterTag: String = ""
}

struct RadioAnchor: Equatable {
    let index: Int
    let mac: String
    let name: String

    let coverageCells: Int

    let meanRssi: Double

    let weight: Double
    let isTv: Bool

    let floorRssi: Double

    var isSparse: Bool = false
}

struct AnchorCorrelation: Equatable {
    let nameA: String
    let nameB: String
    let r: Double
    let downWeighted: Bool
}

final class RadioMapIndex {
    /// [build] 가 지도를 받지 않는 사유 — Android `IllegalArgumentException`(require) 자리.
    struct BuildError: Error, Equatable {
        let message: String
    }

    let cells: [MapCell]
    let blockedCells: [MapCell]
    let anchors: [RadioAnchor]

    let byRoundRaw: [[Float]]

    let omniFilled: [Float]

    let roundFilled: [[Float]]

    let omniPathLossFilled: [Float]

    let roundPathLossFilled: [[Float]]

    let mapNorthMedianDeg: Double

    let strongCells: [[Bool]]
    let correlations: [AnchorCorrelation]
    let rowsUsed: Int

    /// 칸 한 변(m). 층마다 서버가 준 값이다. 기본값을 두지 않는다 — 빠뜨리면 다른 층의 값으로 계산하게 된다.
    let gridSizeM: Double

    let collectedCellCount: Int

    let isInterpolatedCell: [Bool]

    let isSparseMap: Bool

    let mapNorthOverrideDeg: Double?

    var cellCount: Int { cells.count }
    var interpolatedCellCount: Int { Swift.max(cellCount - collectedCellCount, 0) }
    var anchorCount: Int { anchors.count }

    let anchorIndexByMac: [String: Int]
    private let cellIndexByGridNo: [Int: Int]

    private init(
        cells: [MapCell],
        blockedCells: [MapCell],
        anchors: [RadioAnchor],
        byRoundRaw: [[Float]],
        omniFilled: [Float],
        roundFilled: [[Float]],
        omniPathLossFilled: [Float],
        roundPathLossFilled: [[Float]],
        mapNorthMedianDeg: Double,
        strongCells: [[Bool]],
        correlations: [AnchorCorrelation],
        rowsUsed: Int,
        gridSizeM: Double,
        collectedCellCount: Int,
        isInterpolatedCell: [Bool],
        isSparseMap: Bool,
        mapNorthOverrideDeg: Double?
    ) {
        self.cells = cells
        self.blockedCells = blockedCells
        self.anchors = anchors
        self.byRoundRaw = byRoundRaw
        self.omniFilled = omniFilled
        self.roundFilled = roundFilled
        self.omniPathLossFilled = omniPathLossFilled
        self.roundPathLossFilled = roundPathLossFilled
        self.mapNorthMedianDeg = mapNorthMedianDeg
        self.strongCells = strongCells
        self.correlations = correlations
        self.rowsUsed = rowsUsed
        self.gridSizeM = gridSizeM
        self.collectedCellCount = collectedCellCount
        self.isInterpolatedCell = isInterpolatedCell
        self.isSparseMap = isSparseMap
        self.mapNorthOverrideDeg = mapNorthOverrideDeg
        var byMac: [String: Int] = [:]
        for a in anchors { byMac[a.mac] = a.index }
        anchorIndexByMac = byMac
        var byGrid: [Int: Int] = [:]
        for c in cells { byGrid[c.gridNo] = c.index }
        cellIndexByGridNo = byGrid
    }

    func cellIndexOfGridNo(_ gridNo: Int) -> Int { cellIndexByGridNo[gridNo] ?? -1 }

    func cellIndexAt(_ xM: Double, _ yM: Double) -> Int {
        for c in cells {
            if xM >= c.x0 && xM <= c.x1 && yM >= c.y0 && yM <= c.y1 { return c.index }
        }
        return -1
    }

    func blockedCellAt(_ xM: Double, _ yM: Double) -> MapCell? {
        blockedCells.first { xM >= $0.x0 && xM <= $0.x1 && yM >= $0.y0 && yM <= $0.y1 }
    }

    /// 칸 번호와 수집 회차(1~4) — 칸·회차별 방향을 모을 때의 키.
    private struct CellRound: Hashable {
        let gridNo: Int
        let round: Int
    }

    static let coverageRatio = 0.8
    static let minStrictAnchors = 3
    static let bleMinHits = 5
    static let strongRssiDbm = -48.0
    static let displayNameMarker = "[TV]"
    static let dupCorrelation = 0.78
    static let dupWeight = 0.5
    static let missingFloorMarginDb = 3.0

    static let sparseCoverageRatio = 0.6
    static let sparseMinMeanDbm = -75.0
    static let sparseSmoothRadiusM = 1.2
    static let sparseWeight = 0.5

    static let defaultPathLossBlend = 0.30
    static let pathLossHeightDiffM = 1.4
    static let pathLossMinR2 = 0.45
    static let pathLossMinN = 0.8
    static let pathLossMaxN = 3.5

    /// 기기 자리 맞추기(경로 손실 회귀)에서 기기마다 자리로 따져 볼 칸 수 — 그 기기가 세게 들린 칸부터.
    /// 예전엔 모든 칸을 자리로 놓고 칸마다 모든 칸으로 회귀해 칸 수의 제곱만큼 걸렸다(2,000칸이면 기기마다 400만 번).
    /// 칸이 이 수 이하인 지도는 예전처럼 모든 칸을 본다 — 결과가 비트까지 같다.
    static let anchorFitCandidates = 64

    static func cleanRssi(_ rssi: Int, _ hitCount: Int, _ rssiMax: Int, _ rssiMin: Int) -> Double {
        if hitCount >= 4 {
            return (Double(rssi) * Double(hitCount) - Double(rssiMax) - Double(rssiMin)) / (Double(hitCount) - 2.0)
        }
        return Double(rssi)
    }

    static func norm360(_ deg: Double) -> Double {
        (deg.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    static func norm180(_ deg: Double) -> Double {
        var d = norm360(deg)
        if d > 180.0 { d -= 360.0 }
        return d
    }

    static func circularMeanDeg(_ values: [Double]) -> Double {
        var s = 0.0
        var c = 0.0
        for v in values {
            let r = KMath.toRadians(v)
            s += sin(r)
            c += cos(r)
        }
        return norm360(KMath.toDegrees(atan2(s, c)))
    }

    static func circularMedianDeg(_ values: [Double]) -> Double {
        var best = Double.nan
        var bestCost = Double.greatestFiniteMagnitude
        for cand in values {
            var cost = 0.0
            for v in values { cost += abs(norm180(v - cand)) }
            if cost < bestCost {
                bestCost = cost
                best = cand
            }
        }
        return norm360(best)
    }

    /// Kotlin `List<Double>.average()` — 비면 NaN.
    private static func average(_ xs: [Double]) -> Double {
        var sum = 0.0
        for x in xs { sum += x }
        return xs.isEmpty ? .nan : sum / Double(xs.count)
    }

    private static func pearson(_ a: [Double], _ b: [Double]) -> Double {
        let n = a.count
        if n < 3 { return 0.0 }
        let ma = average(a)
        let mb = average(b)
        var num = 0.0
        var da = 0.0
        var db = 0.0
        for i in 0..<n {
            num += (a[i] - ma) * (b[i] - mb)
            da += (a[i] - ma) * (a[i] - ma)
            db += (b[i] - mb) * (b[i] - mb)
        }
        let den = sqrt(da * db)
        return den <= 0.0 ? 0.0 : num / den
    }

    /// 기기 [ai] 의 자리로 따져 볼 칸(칸 번호 오름차순).
    ///
    /// · 칸이 [anchorFitCandidates] 개 이하 — 모든 칸. 예전 규칙 그대로다.
    /// · 더 많으면 — 그 기기의 수집값(omniRaw)이 센 순서로 위 [anchorFitCandidates] 칸. 수집값이 없는 칸(NaN)은 빼고, 같은 값이면
    ///   칸 번호가 작은 것이 먼저다. 고른 칸은 **칸 번호 순서로 다시 놓는다** — 같은 R² 일 때 어느 칸을 고르는지(먼저 본 칸)가
    ///   예전 규칙(칸 번호 순서로 돌며 `>` 일 때만 바꾼다)과 같게.
    ///   표와 크기가 맞지 않으면(일어나지 않아야 한다) 빈 목록 — 그 기기의 자리 맞추기만 건너뛴다(앱을 멈추지 않는다).
    static func anchorFitCandidateCells(_ omniRaw: [Float], anchor ai: Int, anchorCount a: Int, cellCount n: Int) -> [Int] {
        let (need, overflow) = n.multipliedReportingOverflow(by: a)
        guard n >= 0, a > 0, ai >= 0, ai < a, !overflow, omniRaw.count >= need else { return [] }
        if n <= anchorFitCandidates { return Array(0..<n) }
        var heard: [Int] = []
        heard.reserveCapacity(n)
        for ci in 0..<n where !omniRaw[ci * a + ai].isNaN { heard.append(ci) }
        heard.sort { (x: Int, y: Int) -> Bool in
            let vx: Float = omniRaw[x * a + ai]
            let vy: Float = omniRaw[y * a + ai]
            if vx != vy { return vx > vy }
            return x < y
        }
        let top: [Int] = Array(heard.prefix(anchorFitCandidates))
        return top.sorted()
    }

    static func build(
        validCells: [MapCell],
        blockedCells: [MapCell],
        rows: [RadioScanRow],

        sparseBle: Bool = false,
        sparseWeight: Double = RadioMapIndex.sparseWeight,

        pathLossSmoothBlend: Double = RadioMapIndex.defaultPathLossBlend,

        emptyWalkableCells: [MapCell] = [],

        gridSizeM: Double,

        mapNorthOverrideDeg: Double? = nil
    ) throws -> RadioMapIndex {
        guard !validCells.isEmpty else { throw BuildError(message: "radio map has no collected cell") }
        let collectedSorted = stableSorted(validCells) { $0.gridNo < $1.gridNo }
        let collectedGridNos = Set(collectedSorted.map(\.gridNo))
        let extraEmpty = emptyWalkableCells.filter { !collectedGridNos.contains($0.gridNo) }
        var seenGridNos = Set<Int>()
        let distinct = (collectedSorted + extraEmpty).filter { seenGridNos.insert($0.gridNo).inserted }
        let cells = stableSorted(distinct) { $0.gridNo < $1.gridNo }
            .enumerated().map { i, c in c.with(index: i) }
        let n = cells.count
        let nCollected = collectedSorted.count
        let isCollected = (0..<n).map { collectedGridNos.contains(cells[$0].gridNo) }
        let isInterpolated = isCollected.map { !$0 }
        var idxByGrid: [Int: Int] = [:]
        for c in cells { idxByGrid[c.gridNo] = c.index }
        let usable = rows.filter {
            collectedGridNos.contains($0.gridNo) && (1...4).contains($0.scanRound) && (-120 ... -1).contains($0.rssi)
        }

        let coverageThreshold = KMath.toInt(floor(coverageRatio * Double(nCollected)))
        var bleCoverage: [String: Set<Int>] = [:]
        var names: [String: String] = [:]
        var bleAnyCoverage: [String: Set<Int>] = [:]
        var bleAnySum: [String: Double] = [:]
        var bleAnyCnt: [String: Int] = [:]
        for r in usable {
            let mac = r.mac.uppercased()
            let nm = KChar.trim(r.name)
            if !nm.isEmpty && nm != "N/A" { names[mac] = nm }
            if !r.isValidAnchor { continue }
            bleAnyCoverage[mac, default: []].insert(r.gridNo)
            bleAnySum[mac] = (bleAnySum[mac] ?? 0.0) + Double(r.rssi)
            bleAnyCnt[mac] = (bleAnyCnt[mac] ?? 0) + 1
            if r.hitCount >= bleMinHits {
                bleCoverage[mac, default: []].insert(r.gridNo)
            }
        }
        let strictBleMacs = bleCoverage.filter { $0.value.count >= coverageThreshold }.keys.sorted(by: KChar.less)
        guard extraEmpty.isEmpty && strictBleMacs.count >= minStrictAnchors else {
            throw BuildError(
                message: "radio map needs \(minStrictAnchors)+ fixed devices heard across the floor (got \(strictBleMacs.count))"
            )
        }

        let bleMacs = strictBleMacs
        let sparseMacs: [String]
        if !sparseBle {
            sparseMacs = []
        } else {
            let sparseThreshold = KMath.toInt(floor(sparseCoverageRatio * Double(nCollected)))
            sparseMacs = bleAnyCoverage.filter { mac, set in
                !bleMacs.contains(mac) && set.count >= sparseThreshold &&
                    (bleAnySum[mac] ?? -200.0) / Double(bleAnyCnt[mac] ?? 1) >= sparseMinMeanDbm
            }.keys.sorted(by: KChar.less)
        }
        let bleAll = bleMacs + sparseMacs
        let macs = bleAll
        let a = macs.count
        var anchorIdx: [String: Int] = [:]
        for (i, m) in macs.enumerated() { anchorIdx[m] = i }

        var sums = [[Double]](repeating: [Double](repeating: 0, count: n * a), count: 4)
        var cnts = [[Int]](repeating: [Int](repeating: 0, count: n * a), count: 4)
        for r in usable {
            let mac = r.mac.uppercased()
            guard let ai = anchorIdx[mac] else { continue }
            let isSparse = ai >= bleMacs.count
            if !r.isValidAnchor { continue }
            if !isSparse && r.hitCount < bleMinHits { continue }
            guard let ci = idxByGrid[r.gridNo] else { continue }   // usable 은 수집 칸의 줄뿐이다 — 늘 있다
            let k = ci * a + ai
            sums[r.scanRound - 1][k] += cleanRssi(r.rssi, r.hitCount, r.rssiMax, r.rssiMin)
            cnts[r.scanRound - 1][k] += 1
        }
        var byRoundRaw: [[Float]] = (0..<4).map { rd in
            (0..<(n * a)).map { k in cnts[rd][k] > 0 ? Float(sums[rd][k] / Double(cnts[rd][k])) : Float.nan }
        }
        var omniRaw: [Float] = (0..<(n * a)).map { k in
            var s = 0.0
            var c = 0
            for rd in 0..<4 {
                let v = byRoundRaw[rd][k]
                if !v.isNaN {
                    s += Double(v)
                    c += 1
                }
            }
            return c > 0 ? Float(s / Double(c)) : Float.nan
        }

        for ai in bleMacs.count..<bleAll.count {
            let raw: [Double] = (0..<n).map { ci in
                var sm = 0.0
                var c = 0
                for rd in 0..<4 {
                    let k = ci * a + ai
                    sm += sums[rd][k]
                    c += cnts[rd][k]
                }
                return c > 0 ? sm / Double(c) : Double.nan
            }
            let have = raw.filter { !$0.isNaN }
            let mean = have.isEmpty ? -100.0 : average(have)
            for ci in 0..<n {
                var sm = 0.0
                var c = 0
                for cj in 0..<n {
                    if raw[cj].isNaN { continue }
                    if hypot(cells[cj].cx - cells[ci].cx, cells[cj].cy - cells[ci].cy) <= sparseSmoothRadiusM {
                        sm += raw[cj]
                        c += 1
                    }
                }
                omniRaw[ci * a + ai] = Float(c > 0 ? sm / Double(c) : mean)
                for rd in 0..<4 { byRoundRaw[rd][ci * a + ai] = Float.nan }
            }
        }

        var floors = [Double](repeating: 0, count: a)
        var means = [Double](repeating: 0, count: a)
        var coverages = [Int](repeating: 0, count: a)
        for ai in 0..<a {
            var mn = Double.greatestFiniteMagnitude
            var s = 0.0
            var c = 0
            for ci in 0..<n {
                if !isCollected[ci] { continue }
                let v = omniRaw[ci * a + ai]
                if !v.isNaN {
                    mn = KMath.min(mn, Double(v))
                    s += Double(v)
                    c += 1
                }
            }
            floors[ai] = c > 0 ? mn - missingFloorMarginDb : -100.0
            means[ai] = c > 0 ? s / Double(c) : -100.0
            coverages[ai] = c
        }
        let omniFilled: [Float] = (0..<(n * a)).map { k in
            let v = omniRaw[k]
            return v.isNaN ? Float(floors[k % a]) : v
        }
        let roundFilled: [[Float]] = (0..<4).map { rd in
            (0..<(n * a)).map { k in
                let v = byRoundRaw[rd][k]
                return v.isNaN ? omniFilled[k] : v
            }
        }

        var omniPathLossFilled = omniFilled
        var roundPathLossFilled = roundFilled
        let plBlend = pathLossSmoothBlend.kCoerceIn(0.0, 0.5)
        if plBlend > 0.0 && n >= 10 {
            let dz2 = pathLossHeightDiffM * pathLossHeightDiffM
            var logD = [Double](repeating: 0, count: n)
            for ai in 0..<bleMacs.count {
                var obsCnt = 0
                var ySum = 0.0
                for ci in 0..<n {
                    let v = omniRaw[ci * a + ai]
                    if !v.isNaN {
                        obsCnt += 1
                        ySum += Double(v)
                    }
                }
                if obsCnt < 10 { continue }
                let yMean = ySum / Double(obsCnt)
                var ssTot = 0.0
                for ci in 0..<n {
                    let v = omniRaw[ci * a + ai]
                    if !v.isNaN {
                        let dy = Double(v) - yMean
                        ssTot += dy * dy
                    }
                }
                if ssTot <= 1e-6 { continue }

                var bestR2 = -1.0
                var bestR0 = 0.0
                var bestN = 0.0
                var bestCand = -1
                for cand in anchorFitCandidateCells(omniRaw, anchor: ai, anchorCount: a, cellCount: n) {
                    let ax = cells[cand].cx
                    let ay = cells[cand].cy
                    var xSum = 0.0
                    for ci in 0..<n {
                        let dx = cells[ci].cx - ax
                        let dy = cells[ci].cy - ay
                        let lx = log10(sqrt(dx * dx + dy * dy + dz2))
                        logD[ci] = lx
                        if !omniRaw[ci * a + ai].isNaN { xSum += lx }
                    }
                    let xMean = xSum / Double(obsCnt)
                    var sxx = 0.0
                    var sxy = 0.0
                    for ci in 0..<n {
                        let v = omniRaw[ci * a + ai]
                        if !v.isNaN {
                            let dx = logD[ci] - xMean
                            sxx += dx * dx
                            sxy += dx * (Double(v) - yMean)
                        }
                    }
                    if sxx <= 1e-9 { continue }
                    let slope = sxy / sxx
                    let nFit = -slope / 10.0
                    if !(pathLossMinN...pathLossMaxN).contains(nFit) { continue }
                    let r0Fit = yMean - slope * xMean
                    var ssRes = 0.0
                    for ci in 0..<n {
                        let v = omniRaw[ci * a + ai]
                        if !v.isNaN {
                            let err = Double(v) - (r0Fit + slope * logD[ci])
                            ssRes += err * err
                        }
                    }
                    let r2 = 1.0 - ssRes / ssTot
                    if r2 > bestR2 {
                        bestR2 = r2
                        bestR0 = r0Fit
                        bestN = nFit
                        bestCand = cand
                    }
                }
                if bestCand >= 0 && bestR2 >= pathLossMinR2 {
                    let ax = cells[bestCand].cx
                    let ay = cells[bestCand].cy
                    for ci in 0..<n {
                        let k = ci * a + ai
                        let dx = cells[ci].cx - ax
                        let dy = cells[ci].cy - ay
                        let pred = bestR0 - 10.0 * bestN * log10(sqrt(dx * dx + dy * dy + dz2))
                        let oldOmni = Double(omniFilled[k])
                        let newOmni = (1.0 - plBlend) * oldOmni + plBlend * pred
                        let shift = newOmni - oldOmni
                        omniPathLossFilled[k] = Float(newOmni)
                        for rd in 0..<4 {
                            roundPathLossFilled[rd][k] = Float(Double(roundFilled[rd][k]) + shift)
                        }
                    }
                }
            }
        }

        let isTv: [Bool] = (0..<a).map { i in
            let nm = names[macs[i]] ?? ""
            return i < bleMacs.count && nm.range(of: displayNameMarker, options: .caseInsensitive) != nil
        }
        var weights: [Double] = (0..<a).map { i in i >= bleMacs.count ? sparseWeight : 1.0 }
        var correlations: [AnchorCorrelation] = []
        for i in 0..<bleMacs.count {
            for j in (i + 1)..<bleMacs.count {
                var xa: [Double] = []
                var xb: [Double] = []
                for ci in 0..<n {
                    if !isCollected[ci] { continue }
                    let va = omniRaw[ci * a + i]
                    let vb = omniRaw[ci * a + j]
                    if !va.isNaN && !vb.isNaN {
                        xa.append(Double(va))
                        xb.append(Double(vb))
                    }
                }
                let r = pearson(xa, xb)
                let dup = r > dupCorrelation && !isTv[i] && !isTv[j]
                if dup {
                    weights[i] = KMath.min(weights[i], dupWeight)
                    weights[j] = KMath.min(weights[j], dupWeight)
                }
                if r > 0.6 {
                    correlations.append(
                        AnchorCorrelation(nameA: names[macs[i]] ?? macs[i], nameB: names[macs[j]] ?? macs[j], r: r, downWeighted: dup)
                    )
                }
            }
        }

        let anchors: [RadioAnchor] = macs.enumerated().map { i, mac in
            RadioAnchor(
                index: i,
                mac: mac,
                name: names[mac] ?? "N/A",
                coverageCells: i >= bleMacs.count ? (bleAnyCoverage[mac]?.count ?? 0) : coverages[i],
                meanRssi: means[i],
                weight: weights[i],
                isTv: isTv[i],
                floorRssi: floors[i],
                isSparse: i >= bleMacs.count
            )
        }

        // 칸 번호 × 10 + 수집 회차로 키를 만들면 서버가 준 칸 번호가 아주 클 때 정수가 넘쳐 앱이 멈춘다 — 둘을 묶은 키로 찾는다.
        var anglesByCellRound: [CellRound: [Double]] = [:]
        for r in usable {
            anglesByCellRound[CellRound(gridNo: r.gridNo, round: r.scanRound), default: []].append(r.imuAngle)
        }
        var roundMedians = [Double](repeating: .nan, count: 4)
        for rd in 1...4 {
            let perCell: [Double] = cells.compactMap { c in
                anglesByCellRound[CellRound(gridNo: c.gridNo, round: rd)].map { circularMeanDeg($0) }
            }
            if !perCell.isEmpty { roundMedians[rd - 1] = circularMedianDeg(perCell) }
        }
        let mapNorth: Double
        if !roundMedians[0].isNaN {
            mapNorth = roundMedians[0]
        } else {
            let est = (1...3).filter { !roundMedians[$0].isNaN }.map { roundMedians[$0] - Double($0) * 90.0 }
            mapNorth = est.isEmpty ? 0.0 : circularMeanDeg(est)
        }

        let strong: [[Bool]] = (0..<a).map { ai in
            (0..<n).map { ci in
                let v = omniRaw[ci * a + ai]
                return ai < bleMacs.count && isCollected[ci] && !v.isNaN && Double(v) >= strongRssiDbm
            }
        }

        return RadioMapIndex(
            cells: cells,
            blockedCells: stableSorted(blockedCells) { $0.gridNo < $1.gridNo }.map { $0.with(index: -1) },
            anchors: anchors,
            byRoundRaw: byRoundRaw,
            omniFilled: omniFilled,
            roundFilled: roundFilled,
            omniPathLossFilled: omniPathLossFilled,
            roundPathLossFilled: roundPathLossFilled,
            mapNorthMedianDeg: mapNorth,
            strongCells: strong,
            correlations: stableSorted(correlations) { $0.r > $1.r },
            rowsUsed: usable.count,
            gridSizeM: gridSizeM,
            collectedCellCount: nCollected,
            isInterpolatedCell: isInterpolated,
            isSparseMap: false,
            mapNorthOverrideDeg: mapNorthOverrideDeg
        )
    }
}
