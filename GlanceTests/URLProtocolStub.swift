import Foundation
@testable import Glance

/// URLProtocol mock：按预设分片（chunks）推送响应体，模拟服务端流式下发与错误响应。
final class URLProtocolStub: URLProtocol, @unchecked Sendable {
    struct Stub {
        var status: Int
        var headers: [String: String]
        var chunks: [Data]
        var error: Error?
        var responseGate: ResponseGate?
        var errorGate: ResponseGate?

        init(
            status: Int,
            headers: [String: String] = [:],
            chunks: [Data] = [],
            error: Error? = nil,
            responseGate: ResponseGate? = nil,
            errorGate: ResponseGate? = nil
        ) {
            self.status = status
            self.headers = headers
            self.chunks = chunks
            self.error = error
            self.responseGate = responseGate
            self.errorGate = errorGate
        }
    }

    /// 测试显式放行响应，不依赖网络延迟；取消后放行的响应不会交付给 URLSession。
    final class ResponseGate: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [() -> Void] = []
        private var isReleased = false
        private var cancellations = 0

        var pendingCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return pending.count
        }

        var cancellationCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return cancellations
        }

        fileprivate func hold(_ response: @escaping () -> Void) {
            lock.lock()
            if !isReleased {
                pending.append(response)
                lock.unlock()
                return
            }
            lock.unlock()
            response()
        }

        fileprivate func recordCancellation() {
            lock.lock()
            cancellations += 1
            lock.unlock()
        }

        func release() {
            lock.lock()
            isReleased = true
            let responses = pending
            pending = []
            lock.unlock()
            for response in responses { response() }
        }
    }

    private let responseLock = NSRecursiveLock()
    private var isStopped = false
    private var hasFinished = false
    private var pendingGate: ResponseGate?
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stub: Stub?
    nonisolated(unsafe) private static var requestHandler: ((URLRequest) -> Stub)?
    nonisolated(unsafe) private static var requestObserver: ((URLRequest) -> Void)?

    static func install(_ stub: Stub) {
        lock.lock()
        defer { lock.unlock() }
        Self.stub = stub
        requestHandler = nil
    }

    /// 多端点场景（模型容量 GET 后发起流式 POST）按实际请求返回独立响应。
    static func installHandler(_ handler: @escaping (URLRequest) -> Stub) {
        lock.lock()
        defer { lock.unlock() }
        requestHandler = handler
        stub = nil
    }

    static func observeRequests(_ observer: ((URLRequest) -> Void)?) {
        lock.lock()
        defer { lock.unlock() }
        requestObserver = observer
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        stub = nil
        requestHandler = nil
        requestObserver = nil
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let stub = Self.stub
        let handler = Self.requestHandler
        let observer = Self.requestObserver
        Self.lock.unlock()
        observer?(request)
        guard let stub = handler?(request) ?? stub else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if let gate = stub.responseGate {
            responseLock.lock()
            guard !isStopped else {
                responseLock.unlock()
                return
            }
            pendingGate = gate
            responseLock.unlock()
            gate.hold { [weak self] in self?.deliver(stub) }
        } else {
            deliver(stub)
        }
    }

    private func deliver(_ stub: Stub) {
        responseLock.lock()
        defer { responseLock.unlock() }
        guard !isStopped, !hasFinished else { return }
        pendingGate = nil
        if stub.chunks.isEmpty, let error = stub.error {
            hasFinished = true
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://unit.test")!,
            statusCode: stub.status,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in stub.chunks {
            guard !isStopped else { return }
            client?.urlProtocol(self, didLoad: chunk)
        }
        guard !isStopped else { return }
        if let error = stub.error {
            let finishWithError = { [weak self] in
                guard let self else { return }
                self.responseLock.lock()
                defer { self.responseLock.unlock() }
                guard !self.isStopped, !self.hasFinished else { return }
                self.pendingGate = nil
                self.hasFinished = true
                self.client?.urlProtocol(self, didFailWithError: error)
            }
            if let errorGate = stub.errorGate {
                pendingGate = errorGate
                errorGate.hold(finishWithError)
            } else {
                finishWithError()
            }
        } else {
            hasFinished = true
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        responseLock.lock()
        guard !isStopped, !hasFinished else {
            responseLock.unlock()
            return
        }
        isStopped = true
        let gate = pendingGate
        pendingGate = nil
        responseLock.unlock()
        gate?.recordCancellation()
    }
}

/// 跨线程收集请求：URLProtocol 回调在 session 队列，断言发生在测试协程。
final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URLRequest] = []

    func append(_ request: URLRequest) {
        lock.lock()
        defer { lock.unlock() }
        items.append(request)
    }

    var all: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

extension URLRequest {
    /// URLProtocol 收到的请求 body 在 httpBodyStream 里；同步读尽用于断言。
    var drainedBody: Data? {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        var data = Data()
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

func collectStream(from stream: LLMStream) async throws -> (text: String, thinkingCount: Int) {
    var text = ""
    var thinkingCount = 0
    for try await chunk in stream {
        switch chunk {
        case .thinking:
            thinkingCount += 1
        case .text(let delta):
            text += delta
        }
    }
    return (text, thinkingCount)
}

func collectText(from stream: LLMStream) async throws -> String {
    try await collectStream(from: stream).text
}

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() {
        lock.lock()
        defer { lock.unlock() }
        storage += 1
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
