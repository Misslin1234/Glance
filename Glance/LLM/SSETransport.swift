import Foundation

enum SSEStopDisposition: Sendable, Equatable {
    case normal
    case truncated(LLMError.TruncationReason)
    case contentFiltered
    case refused(String? = nil)
    case unsupported(String)

    static func classify(_ raw: String?) -> SSEStopDisposition? {
        guard let reason = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else {
            return nil
        }
        switch reason.lowercased() {
        case "stop", "end_turn", "stop_sequence": return .normal
        case "length", "max_tokens": return .truncated(.maxTokens)
        case "model_context_window_exceeded": return .truncated(.contextWindowExceeded)
        case "content_filter": return .contentFiltered
        case "refusal": return .refused(nil)
        case "tool_calls", "function_call", "tool_use", "pause_turn", "pause": return .unsupported(reason)
        default: return nil
        }
    }
}

struct SSEEventStep: Sendable, Equatable {
    var text: String? = nil
    var hasThinking: Bool = false
    var refusalDelta: String? = nil
    var stopDisposition: SSEStopDisposition? = nil
    var isFinished: Bool = false

    static let ignore = SSEEventStep()

    static func text(_ delta: String) -> SSEEventStep {
        SSEEventStep(text: delta)
    }
}

enum LLMStreamChunk: Sendable, Equatable {
    case thinking
    case text(String)
}

typealias LLMStream = AsyncThrowingStream<LLMStreamChunk, Error>

protocol SSEStreamDecoding: Sendable {
    mutating func step(for event: SSEEvent) throws -> SSEEventStep
    mutating func finish() throws -> SSEEventStep
}

extension SSEStreamDecoding {
    mutating func finish() throws -> SSEEventStep { .ignore }
}

struct ProviderErrorBody: Decodable {
    struct Inner: Decodable { var message: String? }
    var error: Inner?
}

enum SSETransport {
    static let routingSessionHeader = "x-opencode-session"
    private static let routingSessionDefaultsKey = "routingSessionID"
    private static let routingHostSuffixes = ["opencode.ai"]

    static func isRoutingGateway(_ host: String) -> Bool {
        let lowered = host.lowercased()
        return routingHostSuffixes.contains { lowered == $0 || lowered.hasSuffix(".\($0)") }
    }

    static var routingSessionID: String {
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: routingSessionDefaultsKey) { return existing }
        let fresh = UUID().uuidString
        defaults.set(fresh, forKey: routingSessionDefaultsKey)
        return fresh
    }

    static let maxErrorBodyBytes = 64 * 1024

    static func endpoint(baseURL: String, path: String) throws -> URL {
        var components: URLComponents
        switch ProviderBaseURLValidator.validate(baseURL) {
        case .success(let valid):
            components = valid
        case .failure(.insecureRemoteHTTP):
            throw LLMError(.insecureBaseURL(ProviderBaseURLValidator.redactedDisplay(baseURL)))
        case .failure(.invalidFormat), .failure(.disallowedCredentials):
            throw LLMError(.invalidBaseURL(ProviderBaseURLValidator.redactedDisplay(baseURL)))
        }
        var normalizedPath = components.percentEncodedPath
        while normalizedPath.hasSuffix("/") { normalizedPath.removeLast() }
        if !normalizedPath.hasSuffix(path) {
            if path.hasPrefix("/v1/"), normalizedPath.hasSuffix("/v1") { normalizedPath.removeLast(3) }
            normalizedPath += path
        }
        components.percentEncodedPath = normalizedPath
        guard let url = components.url else {
            throw LLMError(.invalidBaseURL(ProviderBaseURLValidator.redactedDisplay(baseURL)))
        }
        return url
    }

    static func makeJSONPostRequest<Body: Encodable>(
        settings: LLMSettings,
        path: String,
        headers: (_ apiKey: String) -> [(String, String)],
        body: (_ model: String) throws -> Body
    ) throws -> URLRequest {
        let apiKey = settings.trimmedAPIKey
        guard !apiKey.isEmpty else { throw LLMError(.missingAPIKey) }
        let model = settings.trimmedModel
        guard !model.isEmpty else { throw LLMError(.missingModel) }
        let payload = try body(model)
        var request = URLRequest(url: try endpoint(baseURL: settings.trimmedBaseURL, path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (field, value) in headers(apiKey) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try encoder.encode(payload)
        return request
    }

    struct StreamFallback<Prepared: Sendable>: Sendable {
        let makeRequest: @Sendable (Prepared) throws -> URLRequest
        let isRetryableError: @Sendable (Error) -> Bool
        let onCommitted: @Sendable () -> Void
    }

    private struct AttemptError: Error {
        let underlying: Error
        let yieldedAnyDelta: Bool
    }

    static func streamText<Prepared: Sendable, Decoder: SSEStreamDecoding>(
        prepare: @escaping @Sendable () async throws -> Prepared,
        makeRequest: @escaping @Sendable (Prepared) throws -> URLRequest,
        makeDecoder: @escaping @Sendable () -> Decoder,
        session: URLSession,
        fallback: StreamFallback<Prepared>? = nil,
        mapError: (@Sendable (Error) -> Error)? = nil
    ) -> LLMStream {
        LLMStream { continuation in
            let task = Task {
                func runAttempt(
                    request rawRequest: URLRequest,
                    onSucceeded: (@Sendable () -> Void)? = nil
                ) async throws {
                    var decoder = makeDecoder()
                    var finished = false
                    var receivedText = false
                    var committed = false
                    func notifySucceededOnce() {
                        guard !committed else { return }
                        committed = true
                        onSucceeded?()
                    }
                    do {
                        var request = rawRequest
                        try Task.checkCancellation()
                        if let host = request.url?.host, Self.isRoutingGateway(host) {
                            request.setValue(Self.routingSessionID, forHTTPHeaderField: Self.routingSessionHeader)
                        }
                        let (bytes, response) = try await session.bytes(for: request)
                        if let http = response as? HTTPURLResponse {
                            let host = request.url?.host ?? "unknown"
                            if !(200...299).contains(http.statusCode) {
                                var message: String?
                                do {
                                    message = try await Self.drainErrorBody(bytes)
                                } catch is CancellationError {
                                    throw CancellationError()
                                } catch let urlError as URLError where urlError.code == .cancelled {
                                    throw CancellationError()
                                } catch {
                                    message = nil
                                }
                                try Task.checkCancellation()
                                if http.statusCode == 429,
                                   let retrySeconds = Self.parseRetryAfterSeconds(http.value(forHTTPHeaderField: "Retry-After")) {
                                    let hint = "请约 \(retrySeconds) 秒后重试"
                                    message = message.flatMap { $0.isEmpty ? nil : "\($0)（\(hint)）" } ?? hint
                                }
                                GlanceLog.network.error("HTTP 请求失败：host=\(host, privacy: .public) status=\(http.statusCode, privacy: .public)")
                                throw LLMError(.http(status: http.statusCode, message: message))
                            }
                            if let nonSSEError = try await Self.validateStreamingContentType(http: http, bytes: bytes, host: host) {
                                throw nonSSEError
                            }
                        }
                        var parser = SSEParser()
                        var sawThinking = false
                        var refusalText = ""
                        var abnormalStop: SSEStopDisposition?
                        func recordStop(_ disposition: SSEStopDisposition) {
                            if case .normal = disposition { return }
                            if abnormalStop == nil { abnormalStop = disposition }
                        }
                        func apply(_ step: SSEEventStep) {
                            if step.hasThinking {
                                sawThinking = true
                                continuation.yield(.thinking)
                            }
                            if let delta = step.text, !delta.isEmpty {
                                receivedText = true
                                notifySucceededOnce()
                                continuation.yield(.text(delta))
                            }
                            if let disposition = step.stopDisposition { recordStop(disposition) }
                            if let refusal = step.refusalDelta, !refusal.isEmpty {
                                refusalText += refusal
                                recordStop(.refused(nil))
                            }
                            if step.isFinished { finished = true }
                        }
                        streamLoop: for try await byte in bytes {
                            if let event = try parser.appendByte(byte) {
                                apply(try decoder.step(for: event))
                                if finished { break streamLoop }
                            }
                        }
                        if !finished {
                            for event in try parser.finish() {
                                apply(try decoder.step(for: event))
                                if finished { break }
                            }
                        }
                        apply(try decoder.finish())
                        if let abnormalStop {
                            switch abnormalStop {
                            case .normal: break
                            case .truncated(let reason): throw LLMError(.truncated(reason))
                            case .contentFiltered: throw LLMError(.contentFiltered)
                            case .refused(let reason):
                                throw LLMError(.refused(reason ?? (refusalText.isEmpty ? nil : refusalText)))
                            case .unsupported(let reason): throw LLMError(.unsupportedStopReason(reason))
                            }
                        }
                        guard receivedText else { throw LLMError(sawThinking ? .thinkingOnly : .emptyTranslation) }
                        guard finished else { throw LLMError(.incompleteTranslation) }
                        notifySucceededOnce()
                    } catch {
                        if !finished, let flushed = (try? decoder.finish())?.text, !flushed.isEmpty {
                            receivedText = true
                            continuation.yield(.text(flushed))
                        }
                        throw AttemptError(underlying: error, yieldedAnyDelta: receivedText)
                    }
                }

                func finishThrowing(_ error: Error) {
                    let normalized = mapped(error)
                    continuation.finish(throwing: mapError?(normalized) ?? normalized)
                }

                do {
                    let prepared = try await prepare()
                    try Task.checkCancellation()
                    let initialRequest = try makeRequest(prepared)
                    do {
                        try await runAttempt(request: initialRequest)
                    } catch let failure as AttemptError {
                        guard let fallback,
                              !failure.yieldedAnyDelta,
                              fallback.isRetryableError(failure.underlying) else {
                            throw failure.underlying
                        }
                        try Task.checkCancellation()
                        let fallbackRequest = try fallback.makeRequest(prepared)
                        try await runAttempt(request: fallbackRequest, onSucceeded: fallback.onCommitted)
                    }
                    continuation.finish()
                } catch let failure as AttemptError {
                    finishThrowing(failure.underlying)
                } catch {
                    finishThrowing(error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func parseRetryAfterSeconds(_ rawHeader: String?, now: Date = Date()) -> Int? {
        guard let trimmed = rawHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let seconds = Double(trimmed), seconds.isFinite, seconds > 0 {
            return min(Int(ceil(seconds)), 3_600)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                let delta = date.timeIntervalSince(now)
                guard delta > 0 else { return nil }
                return min(Int(ceil(delta)), 3_600)
            }
        }
        return nil
    }

    private static func validateStreamingContentType(
        http: HTTPURLResponse,
        bytes: URLSession.AsyncBytes,
        host: String
    ) async throws -> LLMError? {
        guard let rawContentType = http.value(forHTTPHeaderField: "Content-Type")?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            !rawContentType.isEmpty else {
            return nil
        }
        if rawContentType == "text/event-stream"
            || rawContentType == "text/plain"
            || rawContentType == "application/octet-stream" {
            return nil
        }
        if rawContentType == "application/json" || rawContentType.hasSuffix("+json") {
            let detail = try? await drainErrorBody(bytes)
            GlanceLog.network.error("HTTP 200 返回非流式 JSON：host=\(host, privacy: .public) contentType=\(rawContentType, privacy: .public)")
            if let detail, !detail.isEmpty {
                return LLMError(.provider(detail))
            }
            return LLMError(.provider("服务端返回了非流式 JSON 响应，请检查接口地址与流式支持"))
        }
        if rawContentType == "text/html" || rawContentType == "application/xhtml+xml"
            || rawContentType == "text/xml" || rawContentType == "application/xml" {
            GlanceLog.network.error("HTTP 200 返回非流式页面：host=\(host, privacy: .public) contentType=\(rawContentType, privacy: .public)")
            return LLMError(.provider("服务端返回了非流式响应（\(rawContentType)），请检查服务地址"))
        }
        return nil
    }

    private static func drainErrorBody(_ bytes: URLSession.AsyncBytes) async throws -> String? {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= maxErrorBodyBytes { break }
        }
        guard !data.isEmpty else { return nil }
        return (try? JSONDecoder().decode(ProviderErrorBody.self, from: data))?.error?.message
    }

    static func mapped(_ error: Error) -> Error {
        switch error {
        case let error as LLMError: error
        case is CancellationError: CancellationError()
        case let urlError as URLError where urlError.code == .cancelled: CancellationError()
        case let urlError as URLError: LLMError(.network(urlError.readableMessage))
        default: LLMError(.network(error.localizedDescription))
        }
    }
}
