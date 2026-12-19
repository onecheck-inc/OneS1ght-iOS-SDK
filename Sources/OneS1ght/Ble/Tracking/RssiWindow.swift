//
//  RssiWindow.swift
//  기기 하나의 최근 세기를 모아 두고 「지금 세기」를 낸다 — Android `RssiWindow.kt` 와 같다.
//
//  걸을 때는 최근 1초를 시간 가중(반감기 0.3초)으로, 서 있을 때는 멈춘 뒤 2~4.5초의 가운데 값으로.
//  Android 는 스캔 스레드에서도 넣어 잠금(@Synchronized)을 걸었다 — 여기서는 한 스레드에서만 부른다.
//

import Foundation

final class RssiWindow {
    static let keepMs: Int64 = 5_000

    static let walkWindowMs: Int64 = 1_000
    static let walkHalfLifeMs = 300.0

    static let sparseTier1WalkWindowMs: Int64 = 2_500
    static let sparseTier1WalkHalfLifeMs = 900.0

    static let sparseWalkWindowMs: Int64 = 4_500
    static let sparseWalkHalfLifeMs = 1_500.0
    static let stillWindowMs: Int64 = 4_500
    static let stillMinWindowMs: Int64 = 2_000

    static let spreadWindowMs: Int64 = 3_500
    static let spreadMinPackets = 3

    private let walkWindowMs: Int64
    private let walkHalfLifeMs: Double

    private var times: [Int64] = []
    private var values: [Int] = []

    private(set) var lastSeenMs: Int64 = 0

    private(set) var lastRssi: Int = 0

    init(walkWindowMs: Int64 = RssiWindow.walkWindowMs, walkHalfLifeMs: Double = RssiWindow.walkHalfLifeMs) {
        self.walkWindowMs = walkWindowMs
        self.walkHalfLifeMs = walkHalfLifeMs
    }

    func add(_ timeMs: Int64, _ rssi: Int) {
        times.append(timeMs)
        values.append(rssi)
        if timeMs > lastSeenMs {
            lastSeenMs = timeMs
            lastRssi = rssi
        }
        prune(timeMs)
    }

    private func prune(_ nowMs: Int64) {
        var drop = 0
        while drop < times.count && nowMs - times[drop] > RssiWindow.keepMs { drop += 1 }
        if drop > 0 {
            times.removeFirst(drop)
            values.removeFirst(drop)
        }
    }

    func clear() {
        times.removeAll()
        values.removeAll()
        lastSeenMs = 0
    }

    func estimate(_ nowMs: Int64, stationary: Bool, stationarySinceMs: Int64 = 0) -> Double? {
        prune(nowMs)
        if !stationary { return decayedTrimmedMean(nowMs) }
        let sinceStill = stationarySinceMs > 0 ? nowMs - stationarySinceMs : RssiWindow.stillWindowMs
        let window = sinceStill.kCoerceIn(RssiWindow.stillMinWindowMs, RssiWindow.stillWindowMs)
        return median(nowMs, window)
    }

    struct Stats: Equatable {
        let used: Int
        let kept: Int
        let meanIntervalMs: Double
    }

    func stats(_ nowMs: Int64, stationary: Bool, stationarySinceMs: Int64 = 0) -> Stats {
        prune(nowMs)
        let window: Int64
        if !stationary {
            window = walkWindowMs
        } else {
            let sinceStill = stationarySinceMs > 0 ? nowMs - stationarySinceMs : RssiWindow.stillWindowMs
            window = sinceStill.kCoerceIn(RssiWindow.stillMinWindowMs, RssiWindow.stillWindowMs)
        }
        var used = 0
        for t in times where nowMs - t <= window { used += 1 }
        let n = times.count
        let interval = n >= 2 ? Double(times[n - 1] - times[0]) / Double(n - 1) : -1.0
        return Stats(used: used, kept: n, meanIntervalMs: interval)
    }

    func spread(_ nowMs: Int64) -> Double {
        prune(nowMs)
        var cnt = 0
        var sum = 0.0
        for i in times.indices where nowMs - times[i] <= RssiWindow.spreadWindowMs {
            cnt += 1
            sum += Double(values[i])
        }
        if cnt < RssiWindow.spreadMinPackets { return 0.0 }
        let mean = sum / Double(cnt)
        var sq = 0.0
        for i in times.indices where nowMs - times[i] <= RssiWindow.spreadWindowMs {
            let d = Double(values[i]) - mean
            sq += d * d
        }
        return sqrt(sq / Double(cnt))
    }

    func rawRecentMean(_ nowMs: Int64, windowMs: Int64? = nil) -> Double? {
        let windowMs = windowMs ?? walkWindowMs
        prune(nowMs)
        var sum = 0.0
        var cnt = 0
        for i in times.indices where nowMs - times[i] <= windowMs {
            sum += Double(values[i])
            cnt += 1
        }
        return cnt > 0 ? sum / Double(cnt) : nil
    }

    private func median(_ nowMs: Int64, _ windowMs: Int64) -> Double? {
        var xs: [Int] = []
        for i in times.indices where nowMs - times[i] <= windowMs { xs.append(values[i]) }
        if xs.isEmpty { return nil }
        xs.sort()
        let m = xs.count / 2
        return xs.count % 2 == 1 ? Double(xs[m]) : Double(xs[m - 1] + xs[m]) / 2.0
    }

    private func decayedTrimmedMean(_ nowMs: Int64) -> Double? {
        var idx: [Int] = []
        for i in times.indices where nowMs - times[i] <= walkWindowMs { idx.append(i) }
        if idx.isEmpty { return nil }
        if idx.count == 3 {
            let a = values[idx[0]]
            let b = values[idx[1]]
            let c = values[idx[2]]
            if Swift.max(a, b, c) - Swift.min(a, b, c) > 12 {
                return Double(a + b + c - Swift.max(a, b, c) - Swift.min(a, b, c))
            }
        }
        var skipMax = -1
        var skipMin = -1
        if idx.count >= 4 {
            // Kotlin `maxBy` · `minBy` — 같은 값이면 앞의 것.
            skipMax = idx[0]
            for i in idx.dropFirst() where values[i] > values[skipMax] { skipMax = i }
            let rest = idx.filter { $0 != skipMax }
            skipMin = rest[0]
            for i in rest.dropFirst() where values[i] < values[skipMin] { skipMin = i }
        }
        var w = 0.0
        var s = 0.0
        for i in idx {
            if i == skipMax || i == skipMin { continue }
            let age = Double(Swift.max(nowMs - times[i], 0))
            let wi = pow(0.5, age / walkHalfLifeMs)
            w += wi
            s += wi * Double(values[i])
        }
        return w > 0 ? s / w : nil
    }
}
