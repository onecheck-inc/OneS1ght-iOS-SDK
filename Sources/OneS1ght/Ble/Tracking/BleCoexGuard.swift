//
//  BleCoexGuard.swift
//  갑자기 튀어 오른 세기를 잠깐 붙잡아 두었다가, 계속 높을 때만 기기별 창에 넣는다 — Android `BleCoexGuard.kt` 와 같다.
//
//  · 한 기기가 바로 전보다 [jumpDb] 넘게, [strongDbm] 이상으로 세지면 [holdMs] 동안 붙잡아 둔다. 그동안 계속 높으면 넣는다.
//  · 서로 다른 기기 둘 이상이 함께 튀면 주변 스캔(다른 폰·앱)이 만든 순간적인 잡음으로 보고 [externalBlankMs] 동안 튀는 값을 버린다.
//  · 우리 스캔을 새로 걸면([onOwnScanStarted]) 그 직후 [ownBlankMs] 동안 들어온 것은 버린다.
//  Android 는 스캔 스레드에서도 불러 잠금(@Synchronized)을 걸었다 — 여기서는 한 스레드에서만 부른다.
//

import Foundation

final class BleCoexGuard {
    static let ownScanBlankMs: Int64 = 1_700

    static let ownScanGuardMs: Int64 = 2_600

    static let jumpDb = 15.0

    static let strongDbm = -49

    static let baselinePackets = 3
    static let baselineKeepMs: Int64 = 3_000

    static let holdMs: Int64 = 1_700
    static let externalBlankMs: Int64 = 1_700

    static let postBurstMs: Int64 = 1_000

    static let flushSlackMs: Int64 = 300

    /// 같은 신호원(상관이 높아 무게를 줄인 기기끼리)을 한 묶음으로 — 같은 묶음끼리 함께 튀는 것은 「여럿이 튐」으로 치지 않는다.
    static func deviceGroups(_ index: RadioMapIndex) -> [Int] {
        let n = index.anchorCount
        var parent = Array(0..<n)
        func find(_ x: Int) -> Int {
            var r = x
            while parent[r] != r { r = parent[r] }
            return r
        }
        var byLabel: [String: Int] = [:]
        for a in index.anchors {
            byLabel[a.mac] = a.index
            if a.name != "N/A" && !KChar.isBlank(a.name) { byLabel[a.name] = a.index }
        }
        for c in index.correlations {
            if !c.downWeighted { continue }
            guard let a = byLabel[c.nameA], let b = byLabel[c.nameB] else { continue }
            parent[find(a)] = find(b)
        }
        return (0..<n).map { find($0) }
    }

    typealias Sink = (_ anchorIndex: Int, _ timeMs: Int64, _ rssi: Int) -> Void

    private let anchorCount: Int
    private let deviceOf: [Int]
    private let ownBlankMs: Int64
    private let sink: Sink

    private var recentT: [[Int64]]
    private var recentV: [[Int]]
    private var recentN: [Int]
    private var pendT: [[Int64]]
    private var pendV: [[Int]]

    private var holdRef: [Double]
    private var droppedInBurst: [Bool]

    private var ownScanAtMs: Int64 = 0
    private var burstUntilMs: Int64 = 0

    private(set) var ownBlankDropped: Int64 = 0

    private(set) var spikeDropped: Int64 = 0

    private(set) var externalBursts = 0

    private(set) var heldReleased: Int64 = 0

    init(anchorCount: Int, deviceOf: [Int]? = nil, ownBlankMs: Int64 = BleCoexGuard.ownScanBlankMs, sink: @escaping Sink) {
        self.anchorCount = anchorCount
        // 묶음 표가 기기 수와 다르면(일어나지 않아야 한다 — deviceGroups 는 기기 수만큼 낸다) 기기마다 한 묶음으로 본다.
        // 표 밖을 읽다 앱이 멈추지 않게.
        if let deviceOf, deviceOf.count == anchorCount {
            self.deviceOf = deviceOf
        } else {
            self.deviceOf = Array(0..<anchorCount)
        }
        self.ownBlankMs = ownBlankMs
        self.sink = sink
        recentT = [[Int64]](repeating: [Int64](repeating: 0, count: BleCoexGuard.baselinePackets), count: anchorCount)
        recentV = [[Int]](repeating: [Int](repeating: 0, count: BleCoexGuard.baselinePackets), count: anchorCount)
        recentN = [Int](repeating: 0, count: anchorCount)
        pendT = [[Int64]](repeating: [], count: anchorCount)
        pendV = [[Int]](repeating: [], count: anchorCount)
        holdRef = [Double](repeating: .nan, count: anchorCount)
        droppedInBurst = [Bool](repeating: false, count: anchorCount)
    }

    func reset() {
        for i in 0..<anchorCount {
            recentN[i] = 0
            pendT[i].removeAll()
            pendV[i].removeAll()
            holdRef[i] = .nan
            droppedInBurst[i] = false
        }
        ownScanAtMs = 0
        burstUntilMs = 0
        ownBlankDropped = 0
        spikeDropped = 0
        externalBursts = 0
        heldReleased = 0
    }

    func onOwnScanStarted(_ timeMs: Int64) {
        ownScanAtMs = timeMs
        burstUntilMs = Swift.max(burstUntilMs, timeMs + BleCoexGuard.ownScanGuardMs)

        for ai in 0..<anchorCount {
            if pendT[ai].isEmpty { continue }
            spikeDropped += Int64(pendT[ai].count)
            pendT[ai].removeAll()
            pendV[ai].removeAll()
            droppedInBurst[ai] = true
        }
    }

    func inOwnBlank(_ nowMs: Int64) -> Bool {
        let own = ownScanAtMs
        return own > 0 && nowMs >= own && nowMs - own < ownBlankMs
    }

    func flush(_ nowMs: Int64) { releaseExpired(nowMs - BleCoexGuard.flushSlackMs) }

    func onPacket(_ ai: Int, _ timeMs: Int64, _ rssi: Int) {
        if ai < 0 || ai >= anchorCount { return }
        let own = ownScanAtMs
        if own > 0 && timeMs >= own && timeMs - own < ownBlankMs {
            ownBlankDropped += 1
            return
        }
        releaseExpired(timeMs)

        if timeMs < burstUntilMs {
            let ref = !holdRef[ai].isNaN ? holdRef[ai] : baseline(ai, timeMs)
            if isSpike(rssi, ref) {
                holdRef[ai] = ref
                droppedInBurst[ai] = true
                spikeDropped += 1
                return
            }

            holdRef[ai] = .nan
            droppedInBurst[ai] = false
            accept(ai, timeMs, rssi)
            return
        }

        if droppedInBurst[ai] {
            droppedInBurst[ai] = false
            let ref = holdRef[ai]
            holdRef[ai] = .nan
            if timeMs - burstUntilMs < BleCoexGuard.postBurstMs && isSpike(rssi, ref) {
                recentN[ai] = 0
                accept(ai, timeMs, rssi)
                return
            }
        }

        if !pendT[ai].isEmpty {
            if isSpike(rssi, holdRef[ai]) {
                pendT[ai].append(timeMs)
                pendV[ai].append(rssi)
                confirmBurstIfPaired(ai)
                return
            }

            spikeDropped += Int64(pendT[ai].count)
            pendT[ai].removeAll()
            pendV[ai].removeAll()
            holdRef[ai] = .nan
            accept(ai, timeMs, rssi)
            return
        }

        let ref = baseline(ai, timeMs)
        if isSpike(rssi, ref) {
            holdRef[ai] = ref
            pendT[ai].append(timeMs)
            pendV[ai].append(rssi)
            confirmBurstIfPaired(ai)
            return
        }
        accept(ai, timeMs, rssi)
    }

    private func isSpike(_ rssi: Int, _ ref: Double) -> Bool {
        !ref.isNaN && rssi >= BleCoexGuard.strongDbm && Double(rssi) - ref >= BleCoexGuard.jumpDb
    }

    private func baseline(_ ai: Int, _ timeMs: Int64) -> Double {
        let n = recentN[ai]
        if n == 0 { return .nan }
        let ts = recentT[ai]
        let vs = recentV[ai]
        var a = 0
        var b = 0
        var c = 0
        var k = 0
        var last = 0
        for i in 0..<n {
            if timeMs - ts[i] > BleCoexGuard.baselineKeepMs { continue }
            switch k {
            case 0: a = vs[i]
            case 1: b = vs[i]
            default: c = vs[i]
            }
            last = vs[i]
            k += 1
        }
        let median: Double
        switch k {
        case 0: return .nan
        case 1: median = Double(a)
        case 2: median = Double(a + b) / 2.0
        default: median = Double(a + b + c - Swift.max(a, b, c) - Swift.min(a, b, c))
        }
        return KMath.max(Double(last), median)
    }

    private func accept(_ ai: Int, _ timeMs: Int64, _ rssi: Int) {
        if recentN[ai] == BleCoexGuard.baselinePackets {
            for i in 1..<BleCoexGuard.baselinePackets {
                recentT[ai][i - 1] = recentT[ai][i]
                recentV[ai][i - 1] = recentV[ai][i]
            }
            recentN[ai] -= 1
        }
        recentT[ai][recentN[ai]] = timeMs
        recentV[ai][recentN[ai]] = rssi
        recentN[ai] += 1
        sink(ai, timeMs, rssi)
    }

    private func confirmBurstIfPaired(_ ai: Int) {
        var paired = false
        for b in 0..<anchorCount where b != ai && !pendT[b].isEmpty && deviceOf[b] != deviceOf[ai] {
            paired = true
            break
        }
        if !paired { return }
        var first = Int64.max
        for b in 0..<anchorCount where !pendT[b].isEmpty { first = Swift.min(first, pendT[b][0]) }
        burstUntilMs = Swift.max(burstUntilMs, first + BleCoexGuard.externalBlankMs)
        externalBursts += 1
        for b in 0..<anchorCount {
            if pendT[b].isEmpty { continue }
            spikeDropped += Int64(pendT[b].count)
            pendT[b].removeAll()
            pendV[b].removeAll()
            droppedInBurst[b] = true
        }
    }

    private func releaseExpired(_ timeMs: Int64) {
        for ai in 0..<anchorCount {
            let pt = pendT[ai]
            if pt.isEmpty || timeMs - pt[0] < BleCoexGuard.holdMs { continue }
            let pv = pendV[ai]
            recentN[ai] = 0
            holdRef[ai] = .nan
            heldReleased += Int64(pt.count)
            for i in pt.indices { accept(ai, pt[i], pv[i]) }
            pendT[ai].removeAll()
            pendV[ai].removeAll()
        }
    }
}
