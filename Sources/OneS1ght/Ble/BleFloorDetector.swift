//
//  BleFloorDetector.swift
//  들린 등록 기기의 세기로 「지금 어느 층인가」를 고른다 — Android `BleFloorDetector.kt` 와 같다.
//
//  · 세기 값 = 최근 3초에 가장 세게 들린 세기를 0~1 로 바꾼 것. -100 dBm 이하는 0, -40 dBm 이상은 1 이다.
//  · **마스터가 먼저다**(2026-12-19 사용자: 층마다 BLE 기기 하나를 마스터로 지정 — 들어오면 자동으로 수신).
//    이번 판정에 들린 층(기기 세기 합이 0 보다 큰 층)이 **모두 마스터를 가졌고** 그중 어느 층 마스터든 [minMasterScore]
//    이상으로 들리면 층 점수 = 그 층 마스터의 세기 값이다. 그렇지 않을 때는 층 점수 = 그 층 기기들 세기 값의 합(예전 규칙)으로 고른다.
//    ⚠️ 마스터 없는 층이 하나라도 들리면 합 규칙이다 — 마스터 점수만 쓰면 마스터 없는 층은 0점이라, 그 층에 서 있어도 위층
//       마스터가 바닥 너머로 -80 dBm 만 들려도 위층으로 정했다(2026-12-21 리뷰 ④).
//    ⚠️ 합 규칙은 등록 기기가 많은 층으로 쏠린다 — 내 층 2대 -62 dBm(1.27점)보다 위층 8대 -85 dBm(2.0점)이 이긴다.
//       마스터는 층마다 한 대라 그 쏠림이 없다.
//  · 1등 층의 점수가 최소 점수(마스터 [minMasterScore] · 합 [minScore]) 이상이고 2등의 [winRatio] 배 이상인 판정이
//    [winStreak] 번 이어지면 그 층이다. 다른 층으로 바뀔 때도 같은 조건이라, 층 경계에서 한두 번 튀는 것으로는 바뀌지 않는다.
//  · 잡은 층의 기기가 [lostAfterMs] 동안 하나도 안 들리면 층을 잃은 것으로 본다.
//  · (iOS 만 — 디바이스 이름으로 맞출 때) 층은 그 층 기기 여럿이 함께 들려야 정한다([minHeard]). 이름 하나를 흉내 낸 기기
//    혼자서는 층을 못 정하게 한다. Android 는 끈다(nil) — 그때 판정은 예전과 한 자리도 다르지 않다.
//
//  규칙과 숫자는 Android·iOS 공통이다. 시계는 밖에서 받는다(상태만 든다 — 맥 테스트로 그대로 돈다).
//

import Foundation

/// - Parameters:
///   - anchorCounts: 층마다 등록된 기기 수. 층 번호·기기 번호는 [BleAnchorMatcher.Hit] 와 같다.
///   - masters: 층마다 마스터 기기의 번호(그 층 안의 순서). 마스터가 없는 층은 -1([NONE]). nil 이면 모든 층이 마스터 없음.
///   - minHeard: 층마다 최근 3초에 들렸어야 하는 기기 수(마스터가 있으면 마스터 포함) — 못 미친 층은 이번 판정에서 이길 수 없다
///     (점수를 0 으로 친다 — 1등도 2등도 못 한다). nil 이면 끈다.
final class BleFloorDetector {

    static let NONE = -1

    /// 점수를 다시 매기는 간격.
    static let evaluateEveryMs: Int64 = 500

    static let rssiZero = -100.0
    static let rssiSpan = 60.0

    /// 1등 층이 넘어야 하는 점수 — 약한 기기 한 대(예: -70 dBm = 0.5)만으로는 정하지 않는다.
    static let minScore = 0.8

    /// 마스터로 고를 때 1등 마스터가 넘어야 하는 세기 값 — -82 dBm(0.3). 같은 층에서는 보통 이보다 세고,
    /// 바닥·천장 너머 마스터는 대개 이보다 약하다. 2등의 [winRatio] 배 조건이 같이 걸린다.
    static let minMasterScore = 0.3

    /// 1등이 2등의 몇 배여야 하는가.
    static let winRatio = 1.5

    /// 같은 층이 몇 번 이어서 이겨야 하는가.
    static let winStreak = 2

    /// 잡은 층의 기기가 이만큼 안 들리면 층을 잃었다.
    static let lostAfterMs: Int64 = 20_000

    private static let bucketMs: Int64 = 500
    private static let buckets = 6

    private let masters: [Int]
    private let floorCount: Int
    private let minHeard: [Int]?
    /// 이번 판정에서 이길 수 있는 층인가([minHeard]). 끄면 늘 true.
    private var eligible: [Bool]

    // 기기마다 0.5초 칸 6개(= 3초)에 그 칸에서 가장 센 세기를 둔다.
    private var bucketMax: [[[Int]]]
    private var bucketId: [[[Int64]]]
    private var lastHeardMs: [Int64]
    private var scores: [Double]
    private var sumScores: [Double]
    private var masterScores: [Double]

    private var candidate = BleFloorDetector.NONE
    private var streak = 0

    /// 지금 층 번호. 없으면 [NONE].
    private(set) var current = BleFloorDetector.NONE

    /// 마지막 [evaluate] 가 마스터끼리 겨뤘는가(아니면 기기 합).
    private(set) var byMaster = false

    init(anchorCounts: [Int], masters: [Int]? = nil, minHeard: [Int]? = nil) {
        floorCount = anchorCounts.count
        self.masters = masters ?? [Int](repeating: BleFloorDetector.NONE, count: anchorCounts.count)
        self.minHeard = minHeard
        eligible = [Bool](repeating: true, count: anchorCounts.count)
        bucketMax = anchorCounts.map { count in
            [[Int]](repeating: [Int](repeating: 0, count: BleFloorDetector.buckets), count: count)
        }
        bucketId = anchorCounts.map { count in
            [[Int64]](repeating: [Int64](repeating: Int64.min, count: BleFloorDetector.buckets), count: count)
        }
        lastHeardMs = [Int64](repeating: Int64.min, count: anchorCounts.count)
        scores = [Double](repeating: 0, count: anchorCounts.count)
        sumScores = [Double](repeating: 0, count: anchorCounts.count)
        masterScores = [Double](repeating: 0, count: anchorCounts.count)
    }

    /// 등록 기기가 들렸다.
    func onHit(floor: Int, anchor: Int, rssi: Int, nowMs: Int64) {
        if floor < 0 || floor >= floorCount || anchor < 0 || anchor >= bucketMax[floor].count { return }
        let id = KMath.floorDiv(nowMs, BleFloorDetector.bucketMs)
        let slot = Int(KMath.floorMod(id, Int64(BleFloorDetector.buckets)))
        if bucketId[floor][anchor][slot] != id {
            bucketId[floor][anchor][slot] = id
            bucketMax[floor][anchor][slot] = rssi
        } else if rssi > bucketMax[floor][anchor][slot] {
            bucketMax[floor][anchor][slot] = rssi
        }
        lastHeardMs[floor] = nowMs
    }

    /// 점수를 다시 매기고 층을 고른다 — [evaluateEveryMs] 마다 부른다. - Returns: 지금 층 번호([NONE] = 없음)
    @discardableResult
    func evaluate(nowMs: Int64) -> Int {
        let nowId = KMath.floorDiv(nowMs, BleFloorDetector.bucketMs)
        var strongestMaster = 0.0
        var heardFloorsHaveMasters = true
        for f in 0..<floorCount {
            var sum = 0.0
            for a in bucketMax[f].indices { sum += strength(f, a, nowId) }
            sumScores[f] = sum
            let m = f < masters.count ? masters[f] : BleFloorDetector.NONE
            let hasMaster = m >= 0 && m < bucketMax[f].count
            if sum > 0.0 && !hasMaster { heardFloorsHaveMasters = false }
            masterScores[f] = hasMaster ? strength(f, m, nowId) : 0.0
            if let minHeard { eligible[f] = corroborated(f, master: m, need: f < minHeard.count ? minHeard[f] : 0, nowId) }
            if eligible[f] && masterScores[f] > strongestMaster { strongestMaster = masterScores[f] }
        }
        // 들린 층이 모두 마스터를 가졌고 마스터가 충분히 세게 들리면 마스터끼리 겨룬다. 아니면(마스터 없는 층이 들린다 ·
        // 마스터가 멀다) 예전처럼 층마다 합으로 겨룬다 — 바닥 너머로 새는 다른 층 마스터 하나 때문에 층을 잘못 정하지 않게.
        byMaster = heardFloorsHaveMasters && strongestMaster >= BleFloorDetector.minMasterScore
        let source = byMaster ? masterScores : sumScores
        let minScore = byMaster ? BleFloorDetector.minMasterScore : BleFloorDetector.minScore
        var best = BleFloorDetector.NONE
        var bestScore = 0.0
        var secondScore = 0.0
        for f in 0..<floorCount {
            let v = eligible[f] ? source[f] : 0.0
            scores[f] = v
            if best == BleFloorDetector.NONE || v > bestScore {
                if best != BleFloorDetector.NONE { secondScore = bestScore }
                best = f
                bestScore = v
            } else if v > secondScore {
                secondScore = v
            }
        }

        if best != BleFloorDetector.NONE && bestScore >= minScore && bestScore >= BleFloorDetector.winRatio * secondScore {
            if candidate == best {
                streak += 1
            } else {
                candidate = best
                streak = 1
            }
            if streak >= BleFloorDetector.winStreak { current = best }
        } else {
            candidate = BleFloorDetector.NONE
            streak = 0
        }

        if current != BleFloorDetector.NONE && nowMs &- lastHeardMs[current] >= BleFloorDetector.lostAfterMs {
            current = BleFloorDetector.NONE
        }
        return current
    }

    /// 등록 목록이 바뀌었다(콘솔에서 기기 추가·수정·삭제·마스터 변경) — 스캔을 끊지 않고 판정기를 새로 만들 때, 남은 기기의
    /// 최근 세기와 층 판정 상태(지금 층·이어 이긴 횟수)를 새 번호로 옮긴다. 옮기지 않으면 판정이 처음부터 다시 쌓이는 1초 남짓 동안
    /// 잡은 층을 잃은 것으로 보인다. 마스터는 새 목록의 것을 쓴다 — 다음 [evaluate] 부터 바뀐 마스터로 고른다.
    /// - Parameters:
    ///   - old: 바뀌기 전 판정기.
    ///   - floorOf: 새 층 번호마다 옛 층 번호(새로 생긴 층은 [NONE]).
    ///   - anchorOf: 새 층의 기기 번호마다 옛 기기 번호(새로 생긴 기기는 [NONE]).
    func carryOver(from old: BleFloorDetector, floorOf: [Int], anchorOf: [[Int]]) {
        var newFloorOf: [Int: Int] = [:]   // 옛 층 → 새 층
        for f in 0..<floorCount {
            let o = f < floorOf.count ? floorOf[f] : BleFloorDetector.NONE
            if o < 0 || o >= old.floorCount { continue }
            newFloorOf[o] = f
            lastHeardMs[f] = old.lastHeardMs[o]
            let row = f < anchorOf.count ? anchorOf[f] : []
            for a in bucketMax[f].indices {
                let oa = a < row.count ? row[a] : BleFloorDetector.NONE
                if oa < 0 || oa >= old.bucketMax[o].count { continue }
                bucketMax[f][a] = old.bucketMax[o][oa]
                bucketId[f][a] = old.bucketId[o][oa]
            }
        }
        current = newFloorOf[old.current] ?? BleFloorDetector.NONE
        candidate = newFloorOf[old.candidate] ?? BleFloorDetector.NONE
        streak = candidate == BleFloorDetector.NONE ? 0 : old.streak
    }

    /// 이 층에서 최근 3초에 들린 기기가 `need` 대 이상이고, 마스터가 있으면 그중에 마스터가 있는가.
    private func corroborated(_ f: Int, master: Int, need: Int, _ nowId: Int64) -> Bool {
        if master >= 0 && master < bucketMax[f].count && !heardRecently(f, master, nowId) { return false }
        if need <= 0 { return true }
        var heard = 0
        for a in bucketMax[f].indices where heardRecently(f, a, nowId) {
            heard += 1
            if heard >= need { return true }
        }
        return false
    }

    /// 이 기기가 최근 3초 칸 어디에든 들렸는가.
    private func heardRecently(_ f: Int, _ a: Int, _ nowId: Int64) -> Bool {
        for slot in 0..<BleFloorDetector.buckets {
            let id = bucketId[f][a][slot]
            if id > nowId &- Int64(BleFloorDetector.buckets) && id <= nowId { return true }
        }
        return false
    }

    /// 이 기기의 최근 3초 가장 센 세기를 0~1 로. 안 들렸으면 0.
    private func strength(_ f: Int, _ a: Int, _ nowId: Int64) -> Double {
        var strongest = Int.min
        for slot in 0..<BleFloorDetector.buckets {
            let id = bucketId[f][a][slot]
            if id > nowId &- Int64(BleFloorDetector.buckets) && id <= nowId && bucketMax[f][a][slot] > strongest {
                strongest = bucketMax[f][a][slot]
            }
        }
        if strongest == Int.min { return 0.0 }
        return ((Double(strongest) - BleFloorDetector.rssiZero) / BleFloorDetector.rssiSpan).kCoerceIn(0.0, 1.0)
    }

    /// 마지막 [evaluate] 때 그 층의 점수.
    func scoreOf(_ floor: Int) -> Double { floor >= 0 && floor < scores.count ? scores[floor] : 0.0 }
}
