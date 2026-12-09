import Foundation

struct SettingsRecord: Codable {
    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case providerProfiles, defaultProviderProfileID, automaticallySelectTargetLanguage
        case targetLanguage, screenshotTranslationMode, prefersLocalSystemTranslation
        case includeSelectionContext, excludedBundleIDs
        case hotkey, screenshotHotkey, inputHotkey, inputHotkeyEnabled
        case readingTextSize, appearanceMode, customActions, glossary
        case apiProtocol, baseURL, model
    }
    enum LegacyKey: String, CodingKey { case customAction }

    var schemaVersion: Int = SettingsStore.currentSchemaVersion
    var providerProfiles: [ProviderProfile]
    var defaultProviderProfileID: UUID?
    var automaticallySelectTargetLanguage: Bool
    var targetLanguage: TargetLanguage
    var screenshotTranslationMode: ScreenshotTranslationMode
    var prefersLocalSystemTranslation: Bool
    var includeSelectionContext: Bool
    var excludedBundleIDs: [String]
    var hotkey: Hotkey
    var screenshotHotkey: Hotkey
    var inputHotkey: Hotkey
    var inputHotkeyEnabled: Bool
    var readingTextSize: ReadingTextSize
    var appearanceMode: AppAppearanceMode
    var customActions: [CustomActionConfig]
    var glossary: [GlossaryEntry]
    var apiProtocol: APIProtocol
    var baseURL: String
    var model: String

    var hasAutomaticTargetKey = true
    var hasLegacyCustomActionKey = false
    var legacyCustomAction: CustomActionConfig? = nil
    var explicitLegacyBaseURL: String? = nil

    init(
        schemaVersion: Int = SettingsStore.currentSchemaVersion,
        providerProfiles: [ProviderProfile],
        defaultProviderProfileID: UUID?,
        automaticallySelectTargetLanguage: Bool,
        targetLanguage: TargetLanguage,
        screenshotTranslationMode: ScreenshotTranslationMode,
        prefersLocalSystemTranslation: Bool,
        includeSelectionContext: Bool,
        excludedBundleIDs: [String],
        hotkey: Hotkey,
        screenshotHotkey: Hotkey,
        inputHotkey: Hotkey,
        inputHotkeyEnabled: Bool,
        readingTextSize: ReadingTextSize,
        appearanceMode: AppAppearanceMode,
        customActions: [CustomActionConfig],
        glossary: [GlossaryEntry],
        apiProtocol: APIProtocol,
        baseURL: String,
        model: String
    ) {
        self.schemaVersion = schemaVersion
        self.providerProfiles = providerProfiles
        self.defaultProviderProfileID = defaultProviderProfileID
        self.automaticallySelectTargetLanguage = automaticallySelectTargetLanguage
        self.targetLanguage = targetLanguage
        self.screenshotTranslationMode = screenshotTranslationMode
        self.prefersLocalSystemTranslation = prefersLocalSystemTranslation
        self.includeSelectionContext = includeSelectionContext
        self.excludedBundleIDs = excludedBundleIDs
        self.hotkey = hotkey
        self.screenshotHotkey = screenshotHotkey
        self.inputHotkey = inputHotkey
        self.inputHotkeyEnabled = inputHotkeyEnabled
        self.readingTextSize = readingTextSize
        self.appearanceMode = appearanceMode
        self.customActions = customActions
        self.glossary = glossary
        self.apiProtocol = apiProtocol
        self.baseURL = baseURL
        self.model = model
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKey.self)
        let base = LLMSettings()
        schemaVersion = c.lenient(.schemaVersion, default: SettingsStore.currentSchemaVersion)
        providerProfiles = c.lossyArray(.providerProfiles)
        defaultProviderProfileID = c.lenientOptional(.defaultProviderProfileID)
        hasAutomaticTargetKey = c.contains(.automaticallySelectTargetLanguage)
        automaticallySelectTargetLanguage = c.lenient(.automaticallySelectTargetLanguage, default: AutomaticDirectionDefault.freshInstall)
        targetLanguage = c.lenient(.targetLanguage, default: base.targetLanguage)
        screenshotTranslationMode = c.lenient(.screenshotTranslationMode, default: .localRecognition)
        prefersLocalSystemTranslation = c.lenient(.prefersLocalSystemTranslation, default: true)
        includeSelectionContext = c.lenient(.includeSelectionContext, default: true)
        excludedBundleIDs = c.lossyArray(.excludedBundleIDs)
        hotkey = c.lenient(.hotkey, default: .standard)
        screenshotHotkey = c.lenient(.screenshotHotkey, default: .screenshotStandard)
        inputHotkey = c.lenient(.inputHotkey, default: .inputStandard)
        inputHotkeyEnabled = c.lenient(.inputHotkeyEnabled, default: true)
        readingTextSize = c.lenient(.readingTextSize, default: .standard)
        appearanceMode = c.lenient(.appearanceMode, default: .system)
        customActions = c.lossyArray(.customActions)
        glossary = c.lossyArray(.glossary)
        hasLegacyCustomActionKey = !c.contains(.customActions) && legacy.contains(.customAction)
        legacyCustomAction = hasLegacyCustomActionKey ? legacy.lenientOptional(.customAction) : nil
        let rawBaseURL: String? = c.lenientOptional(.baseURL)
        let trimmedBaseURL = rawBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        explicitLegacyBaseURL = trimmedBaseURL?.isEmpty == false ? trimmedBaseURL : nil
        apiProtocol = c.lenient(.apiProtocol, default: base.apiProtocol)
        baseURL = explicitLegacyBaseURL ?? base.baseURL
        model = c.lenient(.model, default: base.model)
    }
}

private struct LossyElement<Element: Decodable>: Decodable {
    let value: Element?
    init(from decoder: Decoder) { value = try? Element(from: decoder) }
}

private extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ key: Key, default fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }

    func lenientOptional<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    func lossyArray<T: Decodable>(_ key: Key) -> [T] {
        ((try? decodeIfPresent([LossyElement<T>].self, forKey: key)) ?? nil)?.compactMap(\.value) ?? []
    }
}

enum StrictProviderSettings: Equatable {
    case ready(LLMSettings)
    case serviceUnavailable
    case connectionIncomplete
}
