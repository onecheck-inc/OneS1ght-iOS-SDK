//
//  BleScanWatchdog.swift
//  스캔이 조용히 멈췄는지 본다 — Android `BleScanWatchdog.kt` 와 같다.
//
//  · 계산에 쓰는 기기가 [stallMs] 동안 하나도 안 들리면 스캔을 다시 건다. 다시 건 간격은 10초에서 두 배씩 60초까지 늘린다.
//  · 스캔을 [refreshForceAfterMs] 넘게 켜 두었으면 들리든 말든 한 번 다시 건다(오래 켠 스캔을 OS 가 늦추는 기기가 있다).
//

import Foundation

final class BleScanWatchdog {
    static let stallMs: Int64 = 5_000
    static let minRestartIntervalMs: Int64 = 10_000
    static let maxRestartIntervalMs: Int64 = 60_000

    static let refreshForceAfterMs: Int64 = 180_000

    private var intervalMs = BleScanWatchdog.minRestartIntervalMs

    private(set) var restarts = 0

    private(set) var refreshes = 0

    func reset() {
        intervalMs = BleScanWatchdog.minRestartIntervalMs
        restarts = 0
        refreshes = 0
    }

    func shouldRefresh(nowMs: Int64, scanStartedMs: Int64) -> Bool {
        let age = nowMs - scanStartedMs
        if age >= BleScanWatchdog.refreshForceAfterMs {
            refreshes += 1
            return true
        }
        return false
    }

    func shouldRestart(nowMs: Int64, lastAnchorPacketMs: Int64, scanStartedMs: Int64) -> Bool {
        let heardSinceStart = lastAnchorPacketMs >= scanStartedMs

        if heardSinceStart && nowMs - lastAnchorPacketMs < BleScanWatchdog.stallMs {
            intervalMs = BleScanWatchdog.minRestartIntervalMs
            return false
        }
        let silentSince = Swift.max(lastAnchorPacketMs, scanStartedMs)
        if nowMs - silentSince < BleScanWatchdog.stallMs { return false }
        if nowMs - scanStartedMs < intervalMs { return false }
        restarts += 1
        intervalMs = Swift.min(intervalMs * 2, BleScanWatchdog.maxRestartIntervalMs)
        return true
    }
}
