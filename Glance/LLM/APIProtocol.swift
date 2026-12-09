import Foundation

enum APIProtocol: String, Codable, CaseIterable, Sendable {
    case openAI = "openai"
    case anthropic = "anthropic"

    var displayName: String {
        switch self {
        case .openAI: "OpenAI 兼容"
        case .anthropic: "Anthropic 兼容"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAI: "https://open.bigmodel.cn/api/paas/v4"
        case .anthropic: "https://api.anthropic.com"
        }
    }

    var defaultModel: String {
        switch self {
        case .openAI: "glm-4.6"
        case .anthropic: "claude-sonnet-4-5"
        }
    }
}

struct ChatMessage: Equatable, Sendable {
    enum Role: String, Equatable, Sendable {
        case system, user, assistant
    }

    var role: Role
    var content: String
    var image: CapturedImage? = nil
}
