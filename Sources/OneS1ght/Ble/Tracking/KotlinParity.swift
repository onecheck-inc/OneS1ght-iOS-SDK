//
//  KotlinParity.swift
//  Android 엔진(Kotlin/JVM)과 같은 수가 나오게 하는 작은 도구들.
//
//  BLE 좌표 계산은 Android `ble/` 를 한 줄씩 옮긴 것이다. 언어가 달라 생기는 어긋남을 여기서 막는다:
//  · Java `Math.toRadians`·`toDegrees` 는 곱셈 한 번이다(JDK 9+) — 나눗셈으로 바꾸면 끝자리가 달라진다.
//  · Java `Math.max`·`min` 은 NaN 을 퍼뜨린다(Swift `max`·`min` 은 아니다).
//  · Kotlin `Double.toInt()` 는 NaN 을 0 으로, 범위 밖을 32비트 끝값으로 접는다(Swift `Int(_:)` 는 트랩).
//  · Kotlin `a..b` 는 a > b 면 빈 범위다(Swift `a...b` 는 트랩).
//  · Kotlin `HashMap` 을 도는 순서가 계산 순서(합의 끝자리·같은 값 줄 세우기)를 정한다 — Swift `Dictionary` 는
//    실행마다 순서가 다르므로 쓰지 않고, Java HashMap 이 도는 순서를 그대로 만든다([JavaHashMapOrder]).
//  · 정렬은 Kotlin `sortedBy` 처럼 안정 정렬로 한다([stableSorted]).
//

import Foundation

/// Kotlin/JVM 산술.
enum KMath {
    /// `java.lang.Math.toRadians`(JDK 9+) — `deg * DEGREES_TO_RADIANS`.
    static func toRadians(_ deg: Double) -> Double { deg * 0.017453292519943295 }

    /// `java.lang.Math.toDegrees`(JDK 9+) — `rad * RADIANS_TO_DEGREES`.
    static func toDegrees(_ rad: Double) -> Double { rad * 57.29577951308232 }

    /// `java.lang.Math.max(double, double)` — 둘 중 하나가 NaN 이면 NaN, +0.0 이 -0.0 보다 크다.
    static func max(_ a: Double, _ b: Double) -> Double {
        if a.isNaN { return a }
        if a == 0, b == 0, a.sign == .minus { return b }
        return a >= b ? a : b
    }

    /// `java.lang.Math.min(double, double)` — 둘 중 하나가 NaN 이면 NaN, -0.0 이 +0.0 보다 작다.
    static func min(_ a: Double, _ b: Double) -> Double {
        if a.isNaN { return a }
        if a == 0, b == 0, b.sign == .minus { return b }
        return a <= b ? a : b
    }

    /// `Math.floorDiv(long, long)` — 음수에서도 내림.
    static func floorDiv(_ x: Int64, _ y: Int64) -> Int64 {
        let q = x / y
        if (x ^ y) < 0 && q * y != x { return q - 1 }
        return q
    }

    /// `Math.floorMod(long, long)` — 결과 부호가 나누는 수를 따른다.
    static func floorMod(_ x: Int64, _ y: Int64) -> Int64 { x - floorDiv(x, y) * y }

    /// Kotlin `Double.toInt()` — NaN 은 0, 범위 밖은 Int(32비트) 끝값, 나머지는 0 쪽으로 자른다.
    static func toInt(_ d: Double) -> Int {
        if d.isNaN { return 0 }
        if d >= Double(Int32.max) { return Int(Int32.max) }
        if d <= Double(Int32.min) { return Int(Int32.min) }
        return Int(d)
    }

    /// Kotlin `a..b`(IntRange) — a > b 면 빈 범위.
    static func closedRange(_ a: Int, _ b: Int) -> StrideThrough<Int> { stride(from: a, through: b, by: 1) }
}

extension Double {
    /// Kotlin `coerceIn` — NaN 은 그대로 둔다.
    /// ⚠️ Kotlin 은 lo > hi 면 예외(IllegalArgumentException)를 던진다 — 여기서는 NaN 을 돌려준다.
    ///    Android 는 그 예외로 그 층의 좌표 계산을 내려놓는다(BleFloorProvider) — iOS 는 숫자가 아닌 좌표로 같은 곳에 닿는다.
    func kCoerceIn(_ lo: Double, _ hi: Double) -> Double {
        if lo > hi { return .nan }
        if self < lo { return lo }
        if self > hi { return hi }
        return self
    }

    /// Kotlin `coerceAtLeast` — NaN 은 그대로 둔다.
    func kCoerceAtLeast(_ lo: Double) -> Double { self < lo ? lo : self }
}

extension Comparable {
    /// Kotlin `coerceIn`(정수) — 범위가 상수인 곳에서만 쓴다.
    func kCoerceIn(_ lo: Self, _ hi: Self) -> Self {
        if self < lo { return lo }
        if self > hi { return hi }
        return self
    }
}

/// Kotlin 문자 규칙(UTF-16 단위) — `Char.isWhitespace()`·`Char.lowercaseChar()`·`Character.digit(c, 16)`.
enum KChar {
    /// Kotlin `Char.isWhitespace()` = `Character.isWhitespace || Character.isSpaceChar`.
    static func isWhitespace(_ u: UInt16) -> Bool {
        switch u {
        case 0x09...0x0D, 0x1C...0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        default:
            return false
        }
    }

    /// Kotlin `String.isBlank()`.
    static func isBlank(_ s: String) -> Bool { s.utf16.allSatisfy(isWhitespace) }

    /// Kotlin `String.trim()`.
    static func trim(_ s: String) -> String {
        let units = Array(s.utf16)
        var lo = 0
        var hi = units.count
        while lo < hi && isWhitespace(units[lo]) { lo += 1 }
        while hi > lo && isWhitespace(units[hi - 1]) { hi -= 1 }
        if lo == 0 && hi == units.count { return s }
        return String(decoding: units[lo..<hi], as: UTF16.self)
    }

    /// Kotlin `Char.lowercaseChar()` — UTF-16 한 단위의 단순 소문자(대리 쌍은 그대로).
    static func lowercase(_ u: UInt16) -> UInt16 {
        guard let s = Unicode.Scalar(u) else { return u }
        if u == 0x0130 { return 0x0069 }   // İ — 단순 소문자는 i 하나
        let mapped = s.properties.lowercaseMapping.unicodeScalars
        guard mapped.count == 1, let m = mapped.first, m.value <= 0xFFFF else { return u }
        return UInt16(m.value)
    }

    /// `Character.digit(c, 16)` — 16진 숫자가 아니면 -1. 유니코드 10진 숫자(Nd)와 전각 A~F 도 받는다(Java 와 같다).
    static func digit16(_ u: UInt16) -> Int {
        switch u {
        case 0x30...0x39: return Int(u - 0x30)
        case 0x41...0x46: return Int(u - 0x41) + 10
        case 0x61...0x66: return Int(u - 0x61) + 10
        case 0xFF21...0xFF26: return Int(u - 0xFF21) + 10
        case 0xFF41...0xFF46: return Int(u - 0xFF41) + 10
        default:
            guard let s = Unicode.Scalar(u), s.properties.numericType == .decimal,
                  let v = s.properties.numericValue else { return -1 }
            return Int(v)
        }
    }

    /// Kotlin `String.compareTo` — UTF-16 단위 사전순.
    static func less(_ a: String, _ b: String) -> Bool { a.utf16.lexicographicallyPrecedes(b.utf16) }
}

/// `java.util.HashMap<Int, V>()`(기본 용량 16, 지우기 없음)를 도는 순서.
///
/// Android 엔진은 기기별 세기를 HashMap 에 담아 돌며 합·가운데 값을 낸다. 도는 순서가 다르면 합의 끝자리가
/// 달라지므로 그 순서를 그대로 만든다: 칸 번호 = hash & (용량 − 1), 칸 안은 넣은 순서. 크기가 용량의 3/4 을 넘거나,
/// 용량 64 미만에서 한 칸에 9개가 쌓이면 용량을 두 배로 늘린다(칸 안 순서는 유지된다).
/// 용량 64 이상에서 한 칸에 9개가 쌓이면 Java 는 그 칸을 나무로 바꾸는데, 그 순서는 따라 하지 않는다 —
/// 기기 번호가 576 을 넘어야 생기는 일이다.
enum JavaHashMapOrder {
    static func iterationOrder(intKeysInsertedInOrder keys: [Int]) -> [Int] {
        var cap = 16
        var buckets = [[Int]](repeating: [], count: cap)
        var size = 0

        func hash(_ k: Int) -> Int {
            let h = UInt32(bitPattern: Int32(truncatingIfNeeded: k))   // Integer.hashCode
            return Int(h ^ (h >> 16))
        }
        func resize() {
            let newCap = cap * 2
            var next = [[Int]](repeating: [], count: newCap)
            for bucket in buckets {
                for k in bucket { next[hash(k) & (newCap - 1)].append(k) }
            }
            cap = newCap
            buckets = next
        }

        for k in keys {
            let i = hash(k) & (cap - 1)
            if buckets[i].contains(k) { continue }   // 같은 키 — 자리는 그대로
            buckets[i].append(k)
            if buckets[i].count >= 9 && cap < 64 { resize() }   // treeifyBin → 용량이 작으면 늘린다
            size += 1
            if size > cap * 3 / 4 { resize() }
        }
        return buckets.flatMap { $0 }
    }
}

/// Kotlin `sortedBy`·`sortBy` 처럼 같은 값끼리는 원래 순서를 지키는 정렬.
func stableSorted<T>(_ items: [T], by less: (T, T) -> Bool) -> [T] {
    items.enumerated()
        .sorted { l, r in
            if less(l.element, r.element) { return true }
            if less(r.element, l.element) { return false }
            return l.offset < r.offset
        }
        .map(\.element)
}
