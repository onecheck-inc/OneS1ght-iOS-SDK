//
//  MotionSource.swift
//  좌표 계산이 폰의 움직임(걸음·방향)을 읽는 창구 — Android `MotionSource.kt` 와 같은 계약.
//
//  실기기는 CoreMotion 으로 채운다(`CoreMotionPdrTracker`). 프로토콜로 둔 이유: 맥 테스트는 가짜 움직임을 물린다.
//  각도는 전부 도(°)이고 0° 가 도면 위쪽(+y), 시계 방향으로 커진다. 시각은 전부 단조 시계 ms(`BleClock.nowMs()`).
//

import Foundation

/// 걸음 하나 — Android `GyroPdrTracker.StepEvent` 와 같다.
struct StepEvent: Equatable {
    let timeMs: Int64
    let lengthM: Double
    /// 도면 기준 방향(°).
    let mapHeadingDeg: Double
    /// 도면과 맞추기 전 센서 방향(°).
    let rawGyroDeg: Double
}

/// 좌표 계산이 쓰는 움직임 입력. 한 스레드(메인)에서만 부른다.
protocol MotionSource: AnyObject {
    /// 방향 센서 값이 한 번이라도 들어왔는가.
    var hasHeading: Bool { get }
    /// 센서 기준 방향 — 도면과 맞추기 전 값. 아직 없으면 NaN.
    var gyroHeadingDeg: Double { get }
    /// 도면 기준 방향.
    var mapHeadingDeg: Double { get }
    /// 도면 기준 방향을 믿어도 되는가(나침반으로 맞췄거나 걸으면서 맞췄다).
    var headingConfirmed: Bool { get }
    /// 마지막 걸음 시각(단조 시계 ms). 아직 없으면 0.
    var lastStepMs: Int64 { get }
    /// 걸음만으로 쌓은 위치(m) — 걸은 방향을 도면과 맞추는 데 쓴다.
    var pdrX: Double { get }
    var pdrY: Double { get }

    /// - Parameter compassOffsetDeg: 도면 위쪽을 볼 때의 나침반 값. 모르면 nil.
    func start(compassOffsetDeg: Double?, sparseFastEntry: Bool)
    func stop()
    /// 지난번 뒤로 생긴 걸음들.
    func drainSteps() -> [StepEvent]
    func isMoving(nowMs: Int64) -> Bool
    /// 도면 기준 방향을 `deg` 만큼 돌린다.
    func applyHeadingCorrection(_ deg: Double)
    /// 걸으면서 찾은 값으로 도면 기준 방향을 정한다.
    func confirmHeadingAuto(newOffsetDeg: Double)
    /// 걸은 자취가 지금 방향과 맞았다 — 방향을 믿는다.
    func confirmHeadingByTrajectory()
}

/// 단조 시계(ms) — Android `SystemClock.elapsedRealtime()` 자리.
/// 부팅 뒤 흐른 시간(`systemUptime`)이라 CoreMotion 센서 시각(`CMLogItem.timestamp`)과 같은 기준이다 —
/// 센서 시각 × 1000 을 그대로 이 시계의 ms 로 쓴다. 측위는 앞 화면에서만 돌아 잠자기 구간은 상관없다.
enum BleClock {
    static func nowMs() -> Int64 { ms(fromUptime: ProcessInfo.processInfo.systemUptime) }

    /// 시각(ms)의 끝 — ±2^53(약 28만 년). 부팅 뒤 시간은 이 안이다.
    /// Int64 끝값으로 접으면 다음 시각과의 차(걸음 간격·회전 각속도)를 셀 때 정수가 넘쳐 앱이 멈춘다 — 이 안이면 차의 합까지 넘치지 않는다.
    static let limitMs: Int64 = 1 << 53

    /// 센서가 숫자가 아닌 시각(NaN·무한)이나 터무니없는 값을 줘도 앱을 멈추지 않는다 — 0 또는 ±[limitMs] 로 접는다.
    static func ms(fromUptime seconds: TimeInterval) -> Int64 {
        let ms = (seconds * 1000).rounded()
        guard ms.isFinite else { return 0 }
        if ms >= Double(limitMs) { return limitMs }
        if ms <= -Double(limitMs) { return -limitMs }
        return Int64(ms)
    }
}

/// 움직임 판정 시각 — Android `GyroPdrTracker.STATIONARY_AFTER_MS`(= `StepDetector.WALK_HOLD_MS`).
/// 마지막 걸음 뒤 이만큼 지나면 걷기가 끝난 것으로 본다. 엔진(`BlePositionTracker`)과 걸음 판정(`StepDetector`)이 같은 값을 쓴다.
enum MotionTiming {
    static let walkHoldMs: Int64 = 1_900
    static let stationaryAfterMs: Int64 = walkHoldMs
}
