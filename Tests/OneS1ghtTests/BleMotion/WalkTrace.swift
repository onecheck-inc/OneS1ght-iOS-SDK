//
//  WalkTrace.swift
//  걸음 판정 시험용 가짜 센서 기록 — 50 Hz, 36초.
//
//  · Android 쪽 기대값(골든)을 만든 Kotlin 생성기와 **같은 식, 같은 계산 순서**다. 더하기·빼기·곱하기·나누기만
//    써서(sin·cos 없음) 어느 IEEE 754 기기에서도 비트까지 같은 입력이 나온다 → Kotlin `StepDetector` 출력과
//    Swift 출력을 비트 단위로 비교할 수 있다.
//  · 구간: 정지 → 센 걸음(520 ms) → 걸으며 60°/s 회전 → 정지 → 약한 걸음(600 ms) → 200°/s 제자리 회전 →
//    다시 걸음(540 ms) → 정지.
//

@testable import OneS1ght

struct WalkTrace {
    static let sampleCount = 1_800
    static let t0: Int64 = 5_000_000

    /// 한 샘플 — Android 규약(기기 좌표 m/s², 회전 행렬 기기 → 세계 ENU).
    struct Sample {
        let i: Int
        let tMs: Int64
        let ax: Double
        let ay: Double
        let az: Double
        let r: [Float]
    }

    private var seed: Int64 = 12_345
    /// 행 E, N, U · 열 기기 X, Y, Z. 처음은 폰 머리를 약 30° 든 채 북쪽.
    private var d = [Double](repeating: 0, count: 9)

    init() {
        let t = 0.27
        let c = (1.0 - t * t) / (1.0 + t * t)
        let s = 2.0 * t / (1.0 + t * t)
        d = [1.0, 0.0, 0.0,
             0.0, c, -s,
             0.0, s, c]
    }

    private mutating func noise() -> Double {
        seed = (seed * 1_103_515_245 + 12_345) & 0x7fff_ffff
        return (Double(seed) / 2_147_483_648.0 - 0.5) * 0.12
    }

    /// 시계 방향으로 조금 돈다(tan(각/2) = th).
    private mutating func turn(_ th: Double) {
        let cd = (1.0 - th * th) / (1.0 + th * th)
        let sd = 2.0 * th / (1.0 + th * th)
        for j in 0..<3 {
            let e = d[j]
            let n = d[3 + j]
            d[j] = cd * e + sd * n
            d[3 + j] = -sd * e + cd * n
        }
    }

    private func wave(_ i: Int, _ start: Int, _ period: Int) -> Double {
        let p = Double((i - start) % period) / Double(period)
        let u = 4.0 * p * (1.0 - p)
        return 2.0 * u * u - 1.0
    }

    static func samples() -> [Sample] {
        var tr = WalkTrace()
        var out: [Sample] = []
        out.reserveCapacity(sampleCount)
        for i in 0..<sampleCount {
            let tMs = t0 + Int64(i) * 20
            var lin = 0.0
            var fwd = 0.0
            if i < 150 {
            } else if i < 650 {
                let w = tr.wave(i, 150, 26); lin = 1.8 * w; fwd = 0.4 * w
            } else if i < 800 {
                tr.turn(0.010472); let w = tr.wave(i, 650, 26); lin = 1.8 * w; fwd = 0.4 * w
            } else if i < 950 {
            } else if i < 1_250 {
                let w = tr.wave(i, 950, 30); lin = 0.6 * w; fwd = 0.15 * w
            } else if i < 1_400 {
                tr.turn(0.034921); let w = tr.wave(i, 1_250, 24); lin = 1.2 * w
            } else if i < 1_700 {
                let w = tr.wave(i, 1_400, 27); lin = 1.4 * w; fwd = 0.3 * w
            }
            let fE = 0.0
            let fN = fwd
            let fU = 9.80665 + lin
            let d = tr.d
            let ax = d[0] * fE + d[3] * fN + d[6] * fU + tr.noise()
            let ay = d[1] * fE + d[4] * fN + d[7] * fU + tr.noise()
            let az = d[2] * fE + d[5] * fN + d[8] * fU + tr.noise()
            out.append(Sample(i: i, tMs: tMs, ax: ax, ay: ay, az: az, r: d.map { Float($0) }))
        }
        return out
    }
}
