import CryptoKit
import Foundation

struct AnthropicStreamClient: Sendable {
    static let apiVersion = "2023-06-01"

    let session: URLSession
    let outputCapacity: AnthropicOutputCapacity
    let compatibilityCache: GatewayCompatibilityCache

    init(
        session: URLSession = SharedNetworkSession.shared,
        outputCapacity: AnthropicOutputCapacity = .shared,
        compatibilityCache: GatewayCompatibilityCache = .shared
    ) {
        self.session = session
        self.outputCapacity = outputCapacity
        self.compatibilityCache = compatibilityCache
    }

    static func isOfficialAnthropicHost(_ baseURL: String) -> Bool {
        ProviderOrigin(baseURL: baseURL)?.host == "api.anthropic.com"
    }

    static func supportsPromptCaching(for settings: LLMSettings) -> Bool {
        isOfficialAnthropicHost(settings.trimmedBaseURL)
            || ThinkingPolicy.normalizedModelName(settings.trimmedModel).hasPrefix("claude")
    }

    func stream(
        makePayload: @escaping @Sendable () throws -> (system: String, messages: [ChatMessage]),
        settings: LLMSettings,
        thinkingPolicy: ThinkingPolicy = .providerDefault,
        enablePromptCaching: Bool = false,
        mapError: (@Sendable (Error) -> Error)? = nil
    ) -> LLMStream {
        let useThinkingSuppression = thinkingPolicy == .disabled
            && !Self.isOfficialAnthropicHost(settings.trimmedBaseURL)
            && compatibilityCache.supports(.thinkingSuppression, settings: settings)
        let usePromptCaching = enablePromptCaching
            && compatibilityCache.supports(.anthropicPromptCaching, settings: settings)

        let disabledFeatures: [GatewayCompatibilityCache.Feature] =
            (useThinkingSuppression ? [.thinkingSuppression] : [])
            + (usePromptCaching ? [.anthropicPromptCaching] : [])
        let fallback = compatibilityCache.makeFallback(
            disabling: disabledFeatures,
            settings: settings,
            makeRequest: { (prepared: (String, [ChatMessage], Int)) in
                try Self.makeRequest(
                    settings: settings, system: prepared.0, messages: prepared.1,
                    maxTokens: prepared.2, thinkingPolicy: .providerDefault, enablePromptCaching: false
                )
            }
        )
        let session = session
        let outputCapacity = outputCapacity
        return SSETransport.streamText(
            prepare: {
                let payload = try makePayload()
                let maxTokens = try await outputCapacity.resolveImmediately(settings: settings, session: session)
                return (payload.system, payload.messages, maxTokens)
            },
            makeRequest: { prepared in
                try Self.makeRequest(
                    settings: settings, system: prepared.0, messages: prepared.1, maxTokens: prepared.2,
                    thinkingPolicy: useThinkingSuppression ? .disabled : .providerDefault,
                    enablePromptCaching: usePromptCaching
                )
            },
            makeDecoder: { AnthropicStreamDecoder() },
            session: session,
            fallback: fallback,
            mapError: mapError
        )
    }

    static func makeRequest(
        settings: LLMSettings,
        system: String,
        messages: [ChatMessage],
        maxTokens: Int? = nil,
        thinkingPolicy: ThinkingPolicy = .providerDefault,
        enablePromptCaching: Bool = false
    ) throws -> URLRequest {
        struct Body: Encodable {
            struct Message: Encodable {
                let role: String
                let content: AnthropicUserContent
            }
            struct ThinkingOption: Encodable { let type: String }

            let model: String
            let max_tokens: Int
            let stream: Bool
            let system: AnthropicSystemContent
            let messages: [Message]
            let thinking: ThinkingOption?
        }

        let cachedMessageIndex = (enablePromptCaching && messages.count >= 2) ? messages.count - 2 : nil
        let thinkingOption: Body.ThinkingOption? = (thinkingPolicy == .disabled && !Self.isOfficialAnthropicHost(settings.trimmedBaseURL))
            ? Body.ThinkingOption(type: "disabled") : nil
        return try SSETransport.makeJSONPostRequest(
            settings: settings,
            path: "/v1/messages",
            headers: { [("x-api-key", $0), ("anthropic-version", apiVersion)] },
            body: { model in
                guard let resolvedMaxTokens = maxTokens ?? settings.anthropicMaxOutputTokens else {
                    throw LLMError(.outputCapacityUnavailable())
                }
                guard resolvedMaxTokens > 0 else { throw LLMError(.invalidOutputCapacity) }
                return Body(
                    model: model,
                    max_tokens: resolvedMaxTokens,
                    stream: true,
                    system: enablePromptCaching ? .cachedText(system) : .plain(system),
                    messages: messages.enumerated().map { index, message in
                        .init(
                            role: message.role.rawValue,
                            content: .init(text: message.content, image: message.image, cacheControl: index == cachedMessageIndex)
                        )
                    },
                    thinking: thinkingOption
                )
            }
        )
    }
}

actor AnthropicOutputCapacity {
    static let shared = AnthropicOutputCapacity()
    static let fallbackMaxOutputTokens = 4_096
    static let defaultCacheTTL: Duration = .seconds(300)
    private static let unsupportedHTTPStatuses: Set<Int> = [400, 403, 404, 405, 501]

    private struct Key: Hashable, Sendable {
        let url: URL
        let apiKeyDigest: Data

        init(url: URL, apiKey: String) {
            self.url = url
            self.apiKeyDigest = Data(SHA256.hash(data: Data(apiKey.utf8)))
        }
    }

    private let now: @Sendable () -> ContinuousClock.Instant
    private let cacheTTL: Duration
    private var cache: [Key: (tokens: Int, expires: ContinuousClock.Instant)] = [:]
    private var inFlight: [Key: Task<Void, Never>] = [:]

    init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        cacheTTL: Duration = AnthropicOutputCapacity.defaultCacheTTL
    ) {
        self.now = now
        self.cacheTTL = cacheTTL
    }

    func resolveImmediately(settings: LLMSettings, session: URLSession) throws -> Int {
        let apiKey = settings.trimmedAPIKey
        guard !apiKey.isEmpty else { throw LLMError(.missingAPIKey) }
        let model = settings.trimmedModel
        guard !model.isEmpty else { throw LLMError(.missingModel) }
        if let configured = settings.anthropicMaxOutputTokens {
            guard configured > 0 else { throw LLMError(.invalidOutputCapacity) }
            return configured
        }
        let url = try Self.modelURL(baseURL: settings.trimmedBaseURL, model: model)
        let key = Key(url: url, apiKey: apiKey)
        if let entry = cache[key] {
            if entry.expires <= now() { scheduleRefresh(key: key, apiKey: apiKey, session: session) }
            return entry.tokens
        }
        scheduleRefresh(key: key, apiKey: apiKey, session: session)
        return Self.fallbackMaxOutputTokens
    }

    func invalidateAll() {
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        cache.removeAll()
    }

    func awaitPendingRefreshes() async {
        while !inFlight.isEmpty {
            for task in Array(inFlight.values) { await task.value }
        }
    }

    private func scheduleRefresh(key: Key, apiKey: String, session: URLSession) {
        guard inFlight[key] == nil else { return }
        inFlight[key] = Task.detached(priority: .utility) { [weak self] in
            let discovered = await Self.fetchCapacity(url: key.url, apiKey: apiKey, session: session)
            await self?.finishRefresh(key: key, discovered: discovered)
        }
    }

    private func finishRefresh(key: Key, discovered: Int?) {
        inFlight.removeValue(forKey: key)
        guard let tokens = discovered else { return }
        let current = now()
        if cache.count >= 32 {
            cache = cache.filter { $0.value.expires > current }
            if cache.count >= 32 { cache.removeAll(keepingCapacity: true) }
        }
        cache[key] = (tokens, current.advanced(by: cacheTTL))
    }

    private static func fetchCapacity(url: URL, apiKey: String, session: URLSession) async -> Int? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(AnthropicStreamClient.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let host = url.host, SSETransport.isRoutingGateway(host) {
            request.setValue(SSETransport.routingSessionID, forHTTPHeaderField: SSETransport.routingSessionHeader)
        }
        guard let (data, response) = try? await session.data(for: request),
              !Task.isCancelled,
              let http = response as? HTTPURLResponse else {
            return nil
        }
        guard (200...299).contains(http.statusCode) else {
            return unsupportedHTTPStatuses.contains(http.statusCode) ? fallbackMaxOutputTokens : nil
        }
        struct ModelInfo: Decodable { let max_tokens: Int? }
        guard let tokens = (try? JSONDecoder().decode(ModelInfo.self, from: data))?.max_tokens,
              tokens > 0 else {
            return nil
        }
        return tokens
    }

    static func modelURL(baseURL: String, model: String) throws -> URL {
        let messagesURL = try SSETransport.endpoint(baseURL: baseURL, path: "/v1/messages")
        guard var components = URLComponents(url: messagesURL, resolvingAgainstBaseURL: false),
              components.percentEncodedPath.hasSuffix("/v1/messages") else {
            throw LLMError(.invalidBaseURL(baseURL))
        }
        let modelID = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelID.isEmpty else { throw LLMError(.missingModel) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encodedModel = modelID.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw LLMError(.outputCapacityUnavailable())
        }
        components.percentEncodedPath = String(components.percentEncodedPath.dropLast("/v1/messages".count)) + "/v1/models/" + encodedModel
        guard let url = components.url else { throw LLMError(.invalidBaseURL(baseURL)) }
        return url
    }
}

private struct AnthropicCacheControl: Encodable {
    let type: String
    static let ephemeral = AnthropicCacheControl(type: "ephemeral")
}

private enum AnthropicSystemContent: Encodable {
    case plain(String)
    case cachedText(String)

    private struct Block: Encodable {
        let type = "text"
        let text: String
        let cache_control = AnthropicCacheControl.ephemeral
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .plain(let text):
            var container = encoder.singleValueContainer()
            try container.encode(text)
        case .cachedText(let text):
            var container = encoder.unkeyedContainer()
            try container.encode(Block(text: text))
        }
    }
}

private struct AnthropicUserContent: Encodable {
    struct ImagePart: Encodable {
        struct Source: Encodable {
            let type = "base64"
            let media_type: String
            let data: String
        }
        let type = "image"
        let source: Source
    }

    struct TextPart: Encodable {
        let type = "text"
        let text: String
        let cache_control: AnthropicCacheControl?
    }

    let text: String
    let image: CapturedImage?
    let cacheControl: Bool

    func encode(to encoder: Encoder) throws {
        let marker: AnthropicCacheControl? = cacheControl ? .ephemeral : nil
        guard let image else {
            if let marker {
                var container = encoder.unkeyedContainer()
                try container.encode(TextPart(text: text, cache_control: marker))
                return
            }
            var container = encoder.singleValueContainer()
            try container.encode(text)
            return
        }
        let payload = image.visionPayload
        var container = encoder.unkeyedContainer()
        try container.encode(ImagePart(source: .init(media_type: payload.mediaType, data: payload.base64Encoded)))
        try container.encode(TextPart(text: text, cache_control: marker))
    }
}

struct AnthropicStreamDecoder: SSEStreamDecoding {
    private struct Payload: Decodable {
        struct ContentBlock: Decodable { var type: String? }
        struct Message: Decodable {
            var stop_reason: String?
            var content: [ContentBlock]?
        }
        struct Delta: Decodable {
            var type, text, thinking, stop_reason: String?
        }

        var type: String?
        var message: Message?
        var content_block: ContentBlock?
        var delta: Delta?
        var stop_reason: String?
        var error: ProviderErrorBody.Inner?
    }

    func step(for event: SSEEvent) throws -> SSEEventStep {
        guard let data = event.data.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return .ignore }
        let stopDisposition = SSEStopDisposition.classify(
            payload.delta?.stop_reason ?? payload.message?.stop_reason ?? payload.stop_reason
        )

        switch payload.type {
        case "message_stop":
            return SSEEventStep(stopDisposition: stopDisposition, isFinished: true)
        case "error":
            throw LLMError(.provider(payload.error?.message ?? "未知错误"))
        case "message_start":
            let blockTypes = (payload.message?.content ?? []).compactMap { $0.type?.lowercased() }
            let hasThinking = blockTypes.contains { $0 == "thinking" || $0 == "redacted_thinking" }
            let toolType = blockTypes.first { $0 == "tool_use" || $0 == "server_tool_use" || $0 == "mcp_tool_use" }
            return SSEEventStep(hasThinking: hasThinking, stopDisposition: stopDisposition ?? toolType.map(SSEStopDisposition.unsupported))
        case "content_block_start":
            switch payload.content_block?.type?.lowercased() {
            case "thinking", "redacted_thinking":
                return SSEEventStep(hasThinking: true, stopDisposition: stopDisposition)
            case "tool_use", "server_tool_use", "mcp_tool_use":
                return SSEEventStep(stopDisposition: stopDisposition ?? .unsupported(payload.content_block?.type ?? "tool_use"))
            default:
                return SSEEventStep(stopDisposition: stopDisposition)
            }
        case "content_block_delta":
            switch payload.delta?.type?.lowercased() {
            case "text_delta":
                return SSEEventStep(text: payload.delta?.text, stopDisposition: stopDisposition)
            case "thinking_delta", "signature_delta":
                return SSEEventStep(hasThinking: true, stopDisposition: stopDisposition)
            case "input_json_delta":
                return SSEEventStep(stopDisposition: stopDisposition ?? .unsupported("tool_use"))
            default:
                return SSEEventStep(stopDisposition: stopDisposition)
            }
        default:
            return SSEEventStep(stopDisposition: stopDisposition)
        }
    }
}
