import Foundation

enum TargetLanguage: String, Codable, CaseIterable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"

    var displayName: String {
        switch self {
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁体中文"
        case .english: "English"
        case .japanese: "日本語"
        }
    }

    var promptPhrase: String {
        switch self {
        case .simplifiedChinese: "Simplified Chinese"
        case .traditionalChinese: "Traditional Chinese"
        case .english: "English"
        case .japanese: "Japanese"
        }
    }

    var quickBarToggleTarget: TargetLanguage {
        self == .simplifiedChinese ? .english : .simplifiedChinese
    }

    var speechLanguageCode: String {
        switch self {
        case .simplifiedChinese: "zh-CN"
        case .traditionalChinese: "zh-TW"
        case .english: "en-US"
        case .japanese: "ja-JP"
        }
    }
}

enum TranslationTargetMode: String, CaseIterable, Sendable {
    case automatic
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"

    var displayName: String {
        targetLanguage?.displayName ?? "自动选择"
    }

    var targetLanguage: TargetLanguage? {
        self == .automatic ? nil : TargetLanguage(rawValue: rawValue)
    }

    static func fixed(_ language: TargetLanguage) -> TranslationTargetMode {
        TranslationTargetMode(rawValue: language.rawValue) ?? .simplifiedChinese
    }
}

enum SourceLanguage: String, Codable, CaseIterable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"

    var displayName: String {
        switch self {
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁体中文"
        case .english: "英语"
        case .japanese: "日语"
        case .korean: "韩语"
        }
    }

    var correctionMenuTitle: String { "原文是\(displayName)" }

    var promptPhrase: String {
        switch self {
        case .simplifiedChinese: "Simplified Chinese"
        case .traditionalChinese: "Traditional Chinese"
        case .english: "English"
        case .japanese: "Japanese"
        case .korean: "Korean"
        }
    }

    var speechLanguageCode: String {
        switch self {
        case .simplifiedChinese: "zh-CN"
        case .traditionalChinese: "zh-TW"
        case .english: "en-US"
        case .japanese: "ja-JP"
        case .korean: "ko-KR"
        }
    }
}

struct DetectedLanguage: Equatable, Sendable {
    var languageCode: String
    var confidence: Double
    var isLowConfidence: Bool
    var wasManuallyCorrected: Bool = false

    var isChinese: Bool {
        languageCode == "zh" || languageCode.hasPrefix("zh-")
    }

    var sourceLanguage: SourceLanguage? {
        if isChinese {
            return languageCode == SourceLanguage.traditionalChinese.rawValue
                ? .traditionalChinese : .simplifiedChinese
        }
        return SourceLanguage(rawValue: languageCode)
    }

    var speechLanguageCode: String {
        sourceLanguage?.speechLanguageCode ?? languageCode
    }

    var displayName: String {
        if let sourceLanguage { return sourceLanguage.displayName }
        let baseCode = languageCode.split(separator: "-").first.map(String.init) ?? languageCode
        return Locale(identifier: "zh_Hans").localizedString(forLanguageCode: baseCode) ?? "其他语言"
    }

    static func corrected(_ language: SourceLanguage) -> DetectedLanguage {
        DetectedLanguage(
            languageCode: language.rawValue,
            confidence: 1,
            isLowConfidence: false,
            wasManuallyCorrected: true
        )
    }
}
