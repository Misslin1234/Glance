import Darwin
import Foundation

enum ProviderBaseURLValidationError: Error, Equatable, Sendable {
    case invalidFormat
    case insecureRemoteHTTP
    case disallowedCredentials

    var message: String {
        switch self {
        case .invalidFormat:
            "服务地址无效，请填写以 https:// 开头的完整地址"
        case .insecureRemoteHTTP:
            "公网服务请使用 https://，仅本机或局域网服务可使用 http://"
        case .disallowedCredentials:
            "服务地址不得包含账号密码或片段标识"
        }
    }
}

enum ProviderBaseURLValidator {
    static func validate(_ raw: String) -> Result<URLComponents, ProviderBaseURLValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty else {
            return .failure(.invalidFormat)
        }
        if components.user != nil || components.password != nil || components.fragment != nil {
            return .failure(.disallowedCredentials)
        }
        if scheme == "http" && !isLocalOrLANHost(host) {
            return .failure(.insecureRemoteHTTP)
        }
        return .success(components)
    }

    static func isLocalOrLANHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        var addr4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            let ip = UInt32(bigEndian: addr4.s_addr)
            let first = (ip >> 24) & 0xFF
            let second = (ip >> 16) & 0xFF
            if first == 127 { return true }
            if first == 10 { return true }
            if first == 172 && (16...31).contains(second) { return true }
            if first == 192 && second == 168 { return true }
            if first == 169 && second == 254 { return true }
            return false
        }
        var addr6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            let bytes = withUnsafeBytes(of: addr6) { Array($0) }
            guard bytes.count == 16 else { return false }
            let isLoopback = bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
            let isUniqueLocal = (bytes[0] & 0xFE) == 0xFC
            let isLinkLocal = bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80
            return isLoopback || isUniqueLocal || isLinkLocal
        }
        return false
    }

    static func redactedDisplay(_ raw: String) -> String {
        guard var components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.user != nil || components.password != nil else {
            return raw
        }
        components.user = nil
        components.password = nil
        return components.string ?? "[已隐藏凭证]"
    }
}

struct ProviderProfile: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var apiProtocol: APIProtocol
    var baseURL: String
    var model: String
    var anthropicMaxOutputTokens: Int?

    init(
        id: UUID = UUID(),
        name: String,
        apiProtocol: APIProtocol = .openAI,
        baseURL: String = APIProtocol.openAI.defaultBaseURL,
        model: String = APIProtocol.openAI.defaultModel,
        anthropicMaxOutputTokens: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.apiProtocol = apiProtocol
        self.baseURL = baseURL
        self.model = model
        self.anthropicMaxOutputTokens = anthropicMaxOutputTokens
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedBaseURL: String { baseURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedModel: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }

    var normalized: ProviderProfile {
        ProviderProfile(
            id: id, name: trimmedName, apiProtocol: apiProtocol,
            baseURL: trimmedBaseURL, model: trimmedModel,
            anthropicMaxOutputTokens: anthropicMaxOutputTokens
        )
    }

    var baseURLValidationError: ProviderBaseURLValidationError? {
        guard !trimmedBaseURL.isEmpty else { return nil }
        if case .failure(let error) = ProviderBaseURLValidator.validate(trimmedBaseURL) {
            return error
        }
        return nil
    }

    var hasCompleteConnection: Bool {
        !trimmedName.isEmpty
            && !trimmedBaseURL.isEmpty
            && baseURLValidationError == nil
            && !trimmedModel.isEmpty
            && (apiProtocol != .anthropic || anthropicMaxOutputTokens.map { $0 > 0 } != false)
    }
}

struct ProviderOrigin: Equatable, Hashable, Sendable {
    let scheme: String
    let host: String
    let effectivePort: Int

    init?(baseURL: String) {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let rawScheme = components.scheme?.lowercased(),
              rawScheme == "https" || rawScheme == "http",
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty else {
            return nil
        }
        scheme = rawScheme
        host = rawHost
        effectivePort = components.port ?? (rawScheme == "https" ? 443 : 80)
    }

    static func sharesOrigin(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = ProviderOrigin(baseURL: lhs), let right = ProviderOrigin(baseURL: rhs) else {
            return false
        }
        return left == right
    }
}

struct ProviderProfileDraft: Equatable, Identifiable, Sendable {
    private var base: ProviderProfile
    var anthropicMaxOutputTokensText: String
    var apiKey: String

    init(profile: ProviderProfile, apiKey: String) {
        self.init(copying: profile, id: profile.id, name: profile.name, apiKey: apiKey)
    }

    init(copying source: ProviderProfile, id: UUID = UUID(), name: String, apiKey: String) {
        self.base = ProviderProfile(
            id: id, name: name, apiProtocol: source.apiProtocol,
            baseURL: source.baseURL, model: source.model, anthropicMaxOutputTokens: nil
        )
        self.anthropicMaxOutputTokensText = source.anthropicMaxOutputTokens.map(String.init) ?? ""
        self.apiKey = apiKey
    }

    var id: UUID { get { base.id } set { base.id = newValue } }
    var name: String { get { base.name } set { base.name = newValue } }
    var apiProtocol: APIProtocol { get { base.apiProtocol } set { base.apiProtocol = newValue } }
    var baseURL: String { get { base.baseURL } set { base.baseURL = newValue } }
    var model: String { get { base.model } set { base.model = newValue } }

    var trimmedName: String { base.trimmedName }
    var trimmedBaseURL: String { base.trimmedBaseURL }
    var trimmedModel: String { base.trimmedModel }
    var trimmedAPIKey: String { apiKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    var profile: ProviderProfile {
        var copy = base
        copy.anthropicMaxOutputTokens = anthropicMaxOutputTokens
        return copy
    }

    var anthropicMaxOutputTokens: Int? {
        let text = anthropicMaxOutputTokensText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(text), value > 0 else { return nil }
        return value
    }

    var hasValidAnthropicMaxOutputTokens: Bool {
        apiProtocol != .anthropic
            || anthropicMaxOutputTokensText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || anthropicMaxOutputTokens != nil
    }

    static let invalidAnthropicMaxOutputTokensMessage = "最大输出容量须为正整数（tokens），或留空自动识别"

    var baseURLValidationError: ProviderBaseURLValidationError? { base.baseURLValidationError }
    var hasValidBaseURL: Bool { baseURLValidationError == nil }

    var isComplete: Bool {
        base.hasCompleteConnection && hasValidAnthropicMaxOutputTokens && !trimmedAPIKey.isEmpty
    }
}
