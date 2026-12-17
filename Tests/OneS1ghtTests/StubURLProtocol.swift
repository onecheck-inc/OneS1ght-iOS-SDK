//
//  StubURLProtocol.swift
//  네트워크 대역 — 요청을 가로채 canned 응답 반환 + 요청 이력 기록 (실서버 0회)
//

import Foundation

final class StubURLProtocol: URLProtocol {

    // ⚠️ 모든 기록은 잠금 안에서만 읽고 쓴다. startLoading 은 세션마다 다른 네트워크 스레드에서 돌고, 테스트는
    //    다른 스레드에서 reset·읽기를 한다. 잠금 없이 두었더니 앞 테스트가 남긴 요청과 다음 테스트의 setUp 이 겹쳐
    //    lastRequest 를 두 번 해제해 테스트 프로세스가 SIGSEGV 로 죽었다(2026-12-17 v0.2.9 release CI,
    //    StubURLProtocolRaceTests 가 --sanitize=thread 로 잡는다).
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) private static var _lastRequest: URLRequest?
    nonisolated(unsafe) private static var _lastBody: Data?
    nonisolated(unsafe) private static var _requests: [(path: String, method: String, body: Data?)] = []
    nonisolated(unsafe) private static var _urls: [URL] = []

    /// 테스트가 세팅: 요청 → (상태코드, 응답바디). 경로별 라우팅은 이 클로저 안에서.
    static var handler: ((URLRequest) -> (Int, Data))? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    /// 검증용 이력
    static var lastRequest: URLRequest? {
        get { lock.withLock { _lastRequest } }
        set { lock.withLock { _lastRequest = newValue } }
    }
    static var lastBody: Data? {
        get { lock.withLock { _lastBody } }
        set { lock.withLock { _lastBody = newValue } }
    }
    static var requests: [(path: String, method: String, body: Data?)] {
        get { lock.withLock { _requests } }
        set { lock.withLock { _requests = newValue } }
    }
    /// 요청 URL 전체 — 호스트까지 봐야 하는 테스트(어느 서버로 갔는가)용.
    static var urls: [URL] {
        get { lock.withLock { _urls } }
        set { lock.withLock { _urls = newValue } }
    }

    static func reset() {
        lock.withLock { _handler = nil; _lastRequest = nil; _lastBody = nil; _requests = []; _urls = [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
            // URLSession은 POST 바디를 stream으로 넘김 → 읽어서 복원
            stream.open(); defer { stream.close() }
            var data = Data(); let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 1024)
            defer { buf.deallocate() }
            while stream.hasBytesAvailable {
                let n = stream.read(buf, maxLength: 1024)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            return data
        }
        // 기록은 한 번에(잠금 하나), 응답 고르기(handler)는 잠금 밖에서 — handler 가 이력을 읽어도 막히지 않게.
        let handler = Self.lock.withLock { () -> ((URLRequest) -> (Int, Data))? in
            Self._lastRequest = request
            Self._lastBody = body
            Self._requests.append((request.url?.path ?? "", request.httpMethod ?? "", body))
            if let url = request.url { Self._urls.append(url) }
            return Self._handler
        }
        let (status, resBody) = handler?(request) ?? (200, Data("{}".utf8))
        let res = HTTPURLResponse(url: request.url!, statusCode: status,
                                  httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: resBody)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// 스텁 세션 팩토리 (테스트 공용)
func makeStubSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: config)
}
