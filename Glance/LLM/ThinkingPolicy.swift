import Foundation
import os

enum ThinkingPolicy: Equatable, Sendable {
    case disabled
    case providerDefault

    static func policy(for action: HintAction, isContextualDictionary: Bool) -> ThinkingPolicy {
        (!isContextualDictionary && action == .translate) ? .disabled : .providerDefault
    }

    static func normalizedModelName(_ rawModel: String) -> String {
        let lowered = rawModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.split(separator: "/").last.map(String.init) ?? lowered
    }
}

enum ThinkingWireSuppression: Equatable, Sendable {
    case none
    case thinkingDisabledObject
    case reasoningEffort(String)
    case enableThinkingFalse

    static func resolve(for settings: LLMSettings, policy: ThinkingPolicy) -> ThinkingWireSuppression {
        guard policy == .disabled else { return .none }
        let model = ThinkingPolicy.normalizedModelName(settings.trimmedModel)
        let host = ProviderOrigin(baseURL: settings.trimmedBaseURL)?.host ?? ""

        if model.hasPrefix("glm-") { return .thinkingDisabledObject }
        if model.hasPrefix("gpt-5") { return .reasoningEffort("minimal") }
        if ["o1", "o3", "o4"].contains(where: { model.hasPrefix($0) }) { return .reasoningEffort("low") }
        if ["qwen", "qwq", "deepseek", "kimi", "minimax"].contains(where: { model.hasPrefix($0) }) {
            return .enableThinkingFalse
        }
        if host.contains("bigmodel") || host == "z.ai" || host.hasSuffix(".z.ai") {
            return .thinkingDisabledObject
        }
        return SSETransport.isRoutingGateway(host) ? .enableThinkingFalse : .none
    }
}

final class GatewayCompatibilityCache: Sendable {
    static let shared = GatewayCompatibilityCache()

    enum Feature: Hashable, Sendable {
        case thinkingSuppression
        case anthropicPromptCaching
    }

    private struct Key: Hashable, Sendable {
        let origin: ProviderOrigin
        let model: String
        let apiProtocol: APIProtocol
        let feature: Feature
    }

    private let unsupported = OSAllocatedUnfairLock<Set<Key>>(initialState: [])

    init() {}

    func supports(_ feature: Feature, settings: LLMSettings) -> Bool {
        guard let key = Self.key(for: feature, settings: settings) else { return true }
        return unsupported.withLock { !$0.contains(key) }
    }

    func markUnsupported(_ feature: Feature, settings: LLMSettings) {
        guard let key = Self.key(for: feature, settings: settings) else { return }
        unsupported.withLock { set in
            if set.count >= 256 { set.removeAll(keepingCapacity: true) }
            set.insert(key)
        }
    }

    func reset() {
        unsupported.withLock { $0.removeAll() }
    }

    func makeFallback<Prepared: Sendable>(
        disabling features: [Feature],
        settings: LLMSettings,
        makeRequest: @escaping @Sendable (Prepared) throws -> URLRequest
    ) -> SSETransport.StreamFallback<Prepared>? {
        guard !features.isEmpty else { return nil }
        return .init(
            makeRequest: makeRequest,
            isRetryableError: { Self.isRetryableError($0) },
            onCommitted: {
                for feature in features { self.markUnsupported(feature, settings: settings) }
            }
        )
    }

    static func isRetryableError(
        _ error: Error,
        isImageUnsupported: @Sendable (String) -> Bool = LLMError.indicatesImageUnsupported
    ) -> Bool {
        guard let llmError = error as? LLMError,
              case .http(let status, let message) = llmError.code,
              status == 400 || status == 422 else {
            return false
        }
        return message.map { !isImageUnsupported($0) } ?? true
    }

    private static func key(for feature: Feature, settings: LLMSettings) -> Key? {
        guard let origin = ProviderOrigin(baseURL: settings.trimmedBaseURL) else { return nil }
        let model = settings.trimmedModel.lowercased()
        guard !model.isEmpty else { return nil }
        return Key(origin: origin, model: model, apiProtocol: settings.apiProtocol, feature: feature)
    }
}
