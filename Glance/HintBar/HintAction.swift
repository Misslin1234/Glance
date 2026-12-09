import Foundation

struct CustomActionConfig: Equatable, Codable, Sendable, Identifiable {
    var id = UUID()
    var name: String
    var prompt: String

    init(id: UUID = UUID(), name: String, prompt: String) {
        self.id = id
        self.name = name
        self.prompt = prompt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        prompt = try container.decode(String.self, forKey: .prompt)
    }

    var isConfigured: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum HintAction: Equatable, Sendable {
    case translate
    case explain
    case custom(CustomActionConfig)

    var title: String {
        switch self {
        case .translate: "译"
        case .explain: "释"
        case .custom(let config): config.name
        }
    }

    var streamingPlaceholder: String {
        switch self {
        case .translate: "翻译中…"
        case .explain: "解释中…"
        case .custom: "处理中…"
        }
    }

    var copyButtonTitle: String {
        switch self {
        case .translate: "复制译文"
        case .explain, .custom: "复制结果"
        }
    }

    var usesTargetLanguage: Bool {
        if case .custom = self { return false }
        return true
    }
}
