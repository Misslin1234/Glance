import Foundation

enum AutomaticDirectionDefault {
    static let freshInstall = true
    static let snapshotAndLegacy = false
}

enum ScreenshotTranslationMode: String, Codable, CaseIterable, Sendable {
    case localRecognition
    case vision

    var displayName: String {
        switch self {
        case .localRecognition: "本地识字"
        case .vision: "模型看图"
        }
    }
}

struct LLMSettings: Equatable, Sendable {
    var providerProfileID: UUID? = nil
    var providerProfileName: String = "默认"
    var apiProtocol: APIProtocol = .openAI
    var baseURL: String = APIProtocol.openAI.defaultBaseURL
    var model: String = APIProtocol.openAI.defaultModel
    var anthropicMaxOutputTokens: Int? = nil
    var apiKey: String = ""
    var automaticallySelectTargetLanguage = AutomaticDirectionDefault.snapshotAndLegacy
    var targetLanguage: TargetLanguage = .simplifiedChinese
    var screenshotTranslationMode: ScreenshotTranslationMode = .localRecognition
    var prefersLocalSystemTranslation: Bool = true
    var includeSelectionContext: Bool = true
    var sourceLanguage: SourceLanguage? = nil
    var glossary: [GlossaryEntry] = []
    var customActions: [CustomActionConfig] = []

    var trimmedBaseURL: String { baseURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedModel: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedAPIKey: String { apiKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    var hasUsableService: Bool { !trimmedAPIKey.isEmpty }
}
