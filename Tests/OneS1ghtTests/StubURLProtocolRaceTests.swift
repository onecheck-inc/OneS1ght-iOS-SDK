import XCTest

/// 가짜 네트워크(StubURLProtocol)의 기록이 스레드에 안전한가 — 세션마다 다른 네트워크 스레드의 startLoading 기록과
/// 다른 스레드의 reset·읽기가 겹쳐도 메모리가 깨지지 않아야 한다.
/// 2026-12-17 v0.2.9 release CI 에서 SessionCoordinatorTests.setUp → StubURLProtocol.reset() 이 SIGSEGV 로 죽었다
/// (lastRequest 를 두 스레드가 동시에 덮어 같은 URLRequest 를 두 번 해제). `swift test --sanitize=thread` 로 경합을 잡는다.
final class StubURLProtocolRaceTests: XCTestCase {

    func testRecordingFromManySessionsWhileResettingDoesNotRace() async throws {
        let sessions = (0..<8).map { _ in makeStubSession() }
        let url = URL(string: "https://stub.test/api/sdk/v1/logs")!
        let done = Flag()
        let resetting = Task.detached {
            while !done.value {
                StubURLProtocol.reset()
                _ = StubURLProtocol.requests.count
                _ = StubURLProtocol.lastRequest
            }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (n, session) in sessions.enumerated() {
                group.addTask {
                    for i in 0..<60 {
                        var req = URLRequest(url: url)
                        req.httpMethod = "POST"
                        req.httpBody = Data("{\"s\":\(n),\"i\":\(i)}".utf8)
                        _ = try await session.data(for: req)
                    }
                }
            }
            try await group.waitForAll()
        }
        done.set()
        await resetting.value
        StubURLProtocol.reset()
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }
}

/// 테스트 안 멈춤 신호 — 잠금으로 지킨다(신호 자체가 경합이면 안 된다).
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var value: Bool { lock.withLock { on } }
    func set() { lock.withLock { on = true } }
}
