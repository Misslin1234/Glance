import Foundation

struct OpenAIStreamClient: Sendable {
    let session: URLSession
    let compatibilityCache: GatewayCompatibilityCache

    init(
        session: URLSession = SharedNetworkSession.shared,
        compatibilityCache: GatewayCompatibilityCache = .shared
    ) {
        self.session = session
        self.compatibilityCache = compatibilityCache
    }

    func stream(
        makePayload: @escaping @Sendable () throws -> (system: String, messages: [ChatMessage]),
        settings: LLMSettings,
        thinkingPolicy: ThinkingPolicy = .providerDefault,
        mapError: (@Sendable (Error) -> Error)? = nil
    ) -> LLMStream {
        let requested = ThinkingWireSuppression.resolve(for: settings, policy: thinkingPolicy)
        let useSuppression = requested != .none && compatibilityCache.supports(.thinkingSuppression, settings: settings)
        let fallback = compatibilityCache.makeFallback(
            disabling: useSuppression ? [.thinkingSuppression] : [],
            settings: settings,
            makeRequest: { (payload: (system: String, messages: [ChatMessage])) in
                try Self.makeRequest(settings: settings, system: payload.system, messages: payload.messages, thinkingSuppression: .none)
            }
        )
        let initialSuppression = useSuppression ? requested : .none
        return SSETransport.streamText(
            prepare: { try makePayload() },
            makeRequest: { payload in
                try Self.makeRequest(settings: settings, system: payload.system, messages: payload.messages, thinkingSuppression: initialSuppression)
            },
            makeDecoder: { OpenAIStreamDecoder() },
            session: session,
            fallback: fallback,
            mapError: mapError
        )
    }

    static func makeRequest(
        settings: LLMSettings,
        system: String,
        messages: [ChatMessage],
        thinkingSuppression: ThinkingWireSuppression
    ) throws -> URLRequest {
        struct Body: Encodable {
            struct Message: Encodable {
                let role: String
                let content: OpenAIUserContent
            }
            struct ThinkingOption: Encodable { let type: String }

            let model: String
            let stream: Bool
            let messages: [Message]
            let thinking: ThinkingOption?
            let reasoning_effort: String?
            let enable_thinking: Bool?
        }

        let (thinking, reasoningEffort, enableThinking): (Body.ThinkingOption?, String?, Bool?) = switch thinkingSuppression {
        case .none: (nil, nil, nil)
        case .thinkingDisabledObject: (Body.ThinkingOption(type: "disabled"), nil, nil)
        case .reasoningEffort(let effort): (nil, effort, nil)
        case .enableThinkingFalse: (nil, nil, false)
        }
        let encoded = [ChatMessage(role: .system, content: system)] + messages
        return try SSETransport.makeJSONPostRequest(
            settings: settings,
            path: "/chat/completions",
            headers: { [("Authorization", "Bearer \($0)")] },
            body: { model in
                Body(
                    model: model,
                    stream: true,
                    messages: encoded.map { .init(role: $0.role.rawValue, content: .init(text: $0.content, image: $0.image)) },
                    thinking: thinking,
                    reasoning_effort: reasoningEffort,
                    enable_thinking: enableThinking
                )
            }
        )
    }
}

private struct OpenAIUserContent: Encodable {
    struct TextPart: Encodable {
        let type = "text"
        let text: String
    }

    struct ImagePart: Encodable {
        struct ImageURL: Encodable { let url: String }
        let type = "image_url"
        let image_url: ImageURL
    }

    let text: String
    let image: CapturedImage?

    func encode(to encoder: Encoder) throws {
        guard let image else {
            var container = encoder.singleValueContainer()
            try container.encode(text)
            return
        }
        let payload = image.visionPayload
        var container = encoder.unkeyedContainer()
        try container.encode(TextPart(text: text))
        try container.encode(ImagePart(image_url: .init(url: "data:\(payload.mediaType);base64," + payload.base64Encoded)))
    }
}

struct OpenAIStreamDecoder: SSEStreamDecoding {
    private struct ThinkingField: Decodable {
        var hasContent: Bool

        private struct Nested: Decodable {
            var text, thinking, reasoning, content, summary: String?
        }

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if single.decodeNil() {
                hasContent = false
            } else if let text = try? single.decode(String.self) {
                hasContent = !text.isEmpty
            } else if let items = try? single.decode([ThinkingField].self) {
                hasContent = items.contains(where: \.hasContent)
            } else if let nested = try? single.decode(Nested.self) {
                hasContent = [nested.text, nested.thinking, nested.reasoning, nested.content, nested.summary]
                    .compactMap { $0 }.contains { !$0.isEmpty }
            } else {
                hasContent = false
            }
        }
    }

    private struct ContentField: Decodable {
        var text: String?
        var hasThinking = false
        var refusal: String?

        private struct Part: Decodable {
            var type, text, thinking, reasoning, refusal, content: String?
        }

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if single.decodeNil() { return }
            if let plain = try? single.decode(String.self) {
                text = plain
                return
            }
            guard let parts = try? single.decode([Part].self) else { return }
            var collectedText = ""
            var collectedRefusal = ""
            for part in parts {
                switch part.type?.lowercased() {
                case "thinking", "reasoning", "redacted_thinking":
                    let thought = part.thinking ?? part.reasoning ?? part.text ?? part.content ?? ""
                    if !thought.isEmpty || part.type?.lowercased() == "redacted_thinking" { hasThinking = true }
                case "refusal":
                    if let value = part.refusal ?? part.text ?? part.content, !value.isEmpty { collectedRefusal += value }
                case "text", "output_text", nil:
                    if let value = part.text ?? part.content { collectedText += value }
                default:
                    break
                }
            }
            if !collectedText.isEmpty { text = collectedText }
            if !collectedRefusal.isEmpty { refusal = collectedRefusal }
        }
    }

    private struct IgnoredObject: Decodable {}

    private struct Payload: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                var content: ContentField?
                var refusal: String?
                var reasoning_content: ThinkingField?
                var reasoning: ThinkingField?
                var thinking: ThinkingField?
                var tool_calls: [IgnoredObject]?
                var function_call: IgnoredObject?
            }

            var delta: Delta?
            var message: Delta?
            var finish_reason: String?
        }

        var choices: [Choice]?
        var error: ProviderErrorBody.Inner?
    }

    private struct LeadingThinkFilter: Sendable {
        private static let openTag = "<think>"
        private static let closeTag = "</think>"

        private enum State: Sendable {
            case probing(sawThink: Bool, buffer: String)
            case thinking(tail: String)
            case passthrough
        }

        private var state: State = .probing(sawThink: false, buffer: "")

        private static func firstLineIndent(in ws: Substring) -> Substring {
            guard let lastNewline = ws.lastIndex(where: \.isNewline) else { return "" }
            return ws[ws.index(after: lastNewline)...]
        }

        mutating func feed(_ chunk: String) -> (text: String?, hasThinking: Bool) {
            guard !chunk.isEmpty else { return (nil, false) }
            if case .passthrough = state { return (chunk, false) }
            var output = ""
            var hasThinking = false
            var work = chunk
            loop: while true {
                switch state {
                case .probing(let sawThink, let buffered):
                    let combined = buffered + work
                    work = ""
                    let wsEnd = combined.firstIndex(where: { !$0.isWhitespace }) ?? combined.endIndex
                    let ws = combined[..<wsEnd]
                    let rest = combined[wsEnd...]
                    if rest.isEmpty {
                        state = .probing(sawThink: sawThink, buffer: combined)
                        break loop
                    }
                    if rest.prefix(Self.openTag.count).lowercased() == Self.openTag {
                        hasThinking = true
                        work = String(rest.dropFirst(Self.openTag.count))
                        state = .thinking(tail: "")
                    } else if Self.openTag.hasPrefix(rest.lowercased()) {
                        state = .probing(sawThink: sawThink, buffer: combined)
                        break loop
                    } else {
                        output += (sawThink ? Self.firstLineIndent(in: ws) : ws) + rest
                        state = .passthrough
                        break loop
                    }
                case .thinking(let tail):
                    hasThinking = true
                    let combined = tail + work
                    work = ""
                    if let range = combined.range(of: Self.closeTag, options: [.caseInsensitive, .literal]) {
                        work = String(combined[range.upperBound...])
                        state = .probing(sawThink: true, buffer: "")
                    } else {
                        state = .thinking(tail: String(combined.unicodeScalars.suffix(Self.closeTag.count - 1)))
                        break loop
                    }
                case .passthrough:
                    output += work
                    break loop
                }
            }
            return (output.isEmpty ? nil : output, hasThinking)
        }

        mutating func finish() -> SSEEventStep {
            defer { state = .passthrough }
            guard case .probing(let sawThink, let buffer) = state, !buffer.isEmpty else { return .ignore }
            let wsEnd = buffer.firstIndex(where: { !$0.isWhitespace }) ?? buffer.endIndex
            let ws = buffer[..<wsEnd]
            let rest = buffer[wsEnd...]
            if sawThink && rest.isEmpty { return .ignore }
            let flushed = String((sawThink ? Self.firstLineIndent(in: ws) : ws) + rest)
            return flushed.isEmpty ? .ignore : .text(flushed)
        }
    }

    private var thinkFilter = LeadingThinkFilter()

    mutating func step(for event: SSEEvent) throws -> SSEEventStep {
        if event.data == "[DONE]" {
            var finalStep = thinkFilter.finish()
            finalStep.isFinished = true
            return finalStep
        }
        guard let data = event.data.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return .ignore }
        if let message = payload.error?.message { throw LLMError(.provider(message)) }
        guard let choices = payload.choices, !choices.isEmpty else { return .ignore }

        var combinedText = ""
        var hasText = false
        var hasThinking = false
        var combinedRefusal = ""
        var stopDisposition: SSEStopDisposition?
        for choice in choices {
            let delta = choice.delta ?? choice.message
            if let text = delta?.content?.text {
                combinedText += text
                hasText = true
            }
            if delta?.content?.hasThinking == true
                || delta?.reasoning_content?.hasContent == true
                || delta?.reasoning?.hasContent == true
                || delta?.thinking?.hasContent == true {
                hasThinking = true
            }
            if let refusal = [delta?.refusal, delta?.content?.refusal, choice.message?.refusal]
                .compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                combinedRefusal += refusal
            }
            let hasToolCall = delta?.tool_calls?.isEmpty == false || delta?.function_call != nil
            if let candidate = SSEStopDisposition.classify(choice.finish_reason)
                ?? (hasToolCall ? .unsupported("tool_calls") : nil),
               stopDisposition == nil || stopDisposition == .normal {
                stopDisposition = candidate
            }
        }
        let filtered = hasText ? thinkFilter.feed(combinedText) : (text: nil, hasThinking: false)
        return SSEEventStep(
            text: filtered.text,
            hasThinking: hasThinking || filtered.hasThinking,
            refusalDelta: combinedRefusal.isEmpty ? nil : combinedRefusal,
            stopDisposition: stopDisposition
        )
    }

    mutating func finish() throws -> SSEEventStep { thinkFilter.finish() }
}
