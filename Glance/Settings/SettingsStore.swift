import AppKit
import Foundation
import Observation
import os
import Security

@MainActor
@Observable
final class SettingsStore {
    private static let logger = Logger(subsystem: "dev.lin.Glance", category: "SettingsStore")
    private static let recordKey = "llmSettings"
    static let corruptRecordBackupKey = "llmSettings.corruptBackup"
    private static let apiKeyAccount = "apiKey"
    private static let providerAPIKeyPrefix = "provider."
    nonisolated static let currentSchemaVersion = 1
    static let customActionLimit = 3

    private let defaults: UserDefaults
    private let keychainService: String
    private let persistDebounce: TimeInterval
    private let keychain: KeychainStorage
    private var persistTask: Task<Void, Never>?
    private var terminateObserver: NSObjectProtocol?
    private var isLoadingPersistedValues = true
    @ObservationIgnored private var isCommittingProviderChanges = false
    @ObservationIgnored var onDefaultProviderDidChange: (() -> Void)?
    @ObservationIgnored var onProvidersDidChange: (() -> Void)?
    @ObservationIgnored private var providerAPIKeys: [UUID: String] = [:]
    @ObservationIgnored private var failedKeychainReadProfileIDs: Set<UUID> = []
    @ObservationIgnored private var hasLoadedKeychain = false
    @ObservationIgnored private var pendingLegacyBaseURL: String?

    private(set) var providerProfiles: [ProviderProfile] = [] { didSet { persistIfReady() } }
    private(set) var defaultProviderProfileID: UUID? = nil { didSet { persistIfReady() } }
    var automaticallySelectTargetLanguage = AutomaticDirectionDefault.freshInstall { didSet { persistIfReady() } }
    var targetLanguage: TargetLanguage = LLMSettings().targetLanguage { didSet { persistIfReady() } }
    var screenshotTranslationMode: ScreenshotTranslationMode = .localRecognition { didSet { persistIfReady() } }
    var prefersLocalSystemTranslation = true { didSet { persistIfReady() } }
    var includeSelectionContext = true { didSet { persistIfReady() } }
    var excludedBundleIDs: [String] = [] { didSet { persistIfReady() } }
    var translationTargetMode: TranslationTargetMode {
        get { automaticallySelectTargetLanguage ? .automatic : .fixed(targetLanguage) }
        set {
            if let target = newValue.targetLanguage { targetLanguage = target }
            automaticallySelectTargetLanguage = newValue == .automatic
        }
    }
    var hotkey: Hotkey = .standard { didSet { persistIfReady() } }
    var screenshotHotkey: Hotkey = .screenshotStandard { didSet { persistIfReady() } }
    var inputHotkey: Hotkey = .inputStandard { didSet { persistIfReady() } }
    var inputHotkeyEnabled = true { didSet { persistIfReady() } }
    var readingTextSize: ReadingTextSize = .standard { didSet { persistIfReady() } }
    var appearanceMode: AppAppearanceMode = .system { didSet { persistIfReady() } }
    var customActions: [CustomActionConfig] = [] { didSet { schedulePersistIfReady() } }
    var glossary: [GlossaryEntry] = [] { didSet { schedulePersistIfReady() } }

    init(
        defaults: UserDefaults = .standard,
        keychainService: String = "dev.lin.Glance.llm",
        persistDebounce: TimeInterval = 0.3,
        keychain: KeychainStorage = .live
    ) {
        self.defaults = defaults
        self.keychainService = keychainService
        self.persistDebounce = persistDebounce
        self.keychain = keychain

        let rawData = defaults.data(forKey: Self.recordKey)
        let hadPersistedRecord = rawData != nil
        var record: SettingsRecord?
        if let rawData {
            if let decoded = try? JSONDecoder().decode(SettingsRecord.self, from: rawData) {
                record = decoded
                apply(decoded)
            } else {
                defaults.set(rawData, forKey: Self.corruptRecordBackupKey)
                Self.logger.error("Persisted llmSettings record failed JSON decoding; raw bytes backed up before reset.")
            }
        }

        let needsAutomaticTargetMigration = hadPersistedRecord && !(record?.hasAutomaticTargetKey ?? false)
        if needsAutomaticTargetMigration {
            automaticallySelectTargetLanguage = AutomaticDirectionDefault.snapshotAndLegacy
        }
        if let legacyCustomAction = record?.legacyCustomAction {
            customActions = [legacyCustomAction]
        }
        let needsGlossaryMigration = glossary.contains { $0.target == nil }
        if needsGlossaryMigration {
            glossary = glossary.map { entry in
                var migrated = entry
                if migrated.target == nil { migrated.target = .language(targetLanguage) }
                return migrated
            }
        }

        let needsProviderMigration = bootstrapProviders(from: record, hadPersistedRecord: hadPersistedRecord)
        isLoadingPersistedValues = false
        if needsGlossaryMigration || (record?.hasLegacyCustomActionKey ?? false) || needsProviderMigration || needsAutomaticTargetMigration {
            persist()
        }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushPendingPersist() }
        }
    }

    isolated deinit {
        persistTask?.cancel()
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
    }

    var settings: LLMSettings { settings(for: nil) }

    func settings(for requestedProfileID: UUID?) -> LLMSettings {
        let profile = requestedProfileID.flatMap { providerProfile(id: $0) } ?? defaultProviderProfile
        return makeSettings(profile: profile, apiKey: trimmedAPIKey(for: profile.id))
    }

    func settings(for draft: ProviderProfileDraft) -> LLMSettings {
        makeSettings(profile: draft.profile, apiKey: draft.trimmedAPIKey)
    }

    var defaultProviderProfile: ProviderProfile {
        defaultProviderProfileID.flatMap { id in providerProfiles.first(where: { $0.id == id }) } ?? providerProfiles[0]
    }

    func strictSettings(for requestedProfileID: UUID?) -> StrictProviderSettings {
        let profile: ProviderProfile
        if let requestedProfileID, let found = providerProfiles.first(where: { $0.id == requestedProfileID }) {
            profile = found
        } else if requestedProfileID == nil {
            profile = defaultProviderProfile
        } else {
            return .serviceUnavailable
        }
        let apiKey = trimmedAPIKey(for: profile.id)
        guard profile.hasCompleteConnection, !apiKey.isEmpty else { return .connectionIncomplete }
        return .ready(LLMSettings(
            providerProfileID: profile.id,
            providerProfileName: profile.trimmedName,
            apiProtocol: profile.apiProtocol,
            baseURL: profile.trimmedBaseURL,
            model: profile.trimmedModel,
            anthropicMaxOutputTokens: profile.anthropicMaxOutputTokens,
            apiKey: apiKey
        ))
    }

    var usableProviderProfiles: [ProviderProfile] { providerProfiles.filter(isUsable) }

    func apiKey(for profileID: UUID) -> String {
        ensureKeychainLoaded()
        return providerAPIKeys[profileID] ?? ""
    }

    func draft(for profileID: UUID) -> ProviderProfileDraft? {
        ensureKeychainLoaded()
        return providerProfiles.first(where: { $0.id == profileID }).map {
            ProviderProfileDraft(profile: $0, apiKey: providerAPIKeys[$0.id] ?? "")
        }
    }

    func newProviderDraft(copying profileID: UUID? = nil) -> ProviderProfileDraft {
        let source = profileID.flatMap(draft(for:)) ?? draft(for: defaultProviderProfile.id)!
        return newProviderDraft(copying: source)
    }

    func newProviderDraft(copying source: ProviderProfileDraft) -> ProviderProfileDraft {
        newProviderDraft(copying: source, excludingNames: EmptyCollection())
    }

    func newProviderDraft(
        copying source: ProviderProfileDraft,
        excludingNames: some Sequence<String>
    ) -> ProviderProfileDraft {
        var taken = Set(providerProfiles.map { $0.trimmedName.lowercased() })
        for name in excludingNames {
            taken.insert(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        var suffix = providerProfiles.count + 1
        while taken.contains("方案 \(suffix)".lowercased()) { suffix += 1 }
        return ProviderProfileDraft(copying: source.profile, name: "方案 \(suffix)", apiKey: source.apiKey)
    }

    enum ProviderSaveError: Equatable {
        case emptyName, duplicateName, incompleteDefault, invalidAnthropicMaxOutputTokens
        case invalidBaseURL(ProviderBaseURLValidationError)
        case keychainWriteFailed(OSStatus)

        var message: String {
            switch self {
            case .emptyName: "名称不能为空"
            case .duplicateName: "名称不能与其他方案重复"
            case .incompleteDefault: "默认方案必须填写服务地址、模型名称和 API Key"
            case .invalidAnthropicMaxOutputTokens: ProviderProfileDraft.invalidAnthropicMaxOutputTokensMessage
            case .invalidBaseURL(let error): error.message
            case .keychainWriteFailed: "无法将 API Key 保存到系统钥匙串，请检查钥匙串权限后重试。"
            }
        }
    }

    func providerNameError(for draft: ProviderProfileDraft) -> ProviderSaveError? {
        let name = draft.trimmedName
        guard !name.isEmpty else { return .emptyName }
        guard !providerProfiles.contains(where: {
            $0.id != draft.id && $0.trimmedName.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else { return .duplicateName }
        return nil
    }

    @discardableResult
    func saveProviderDraft(_ draft: ProviderProfileDraft) -> ProviderSaveError? {
        ensureKeychainLoaded()
        guard draft.hasValidAnthropicMaxOutputTokens else { return .invalidAnthropicMaxOutputTokens }
        if let error = providerNameError(for: draft) { return error }
        if let baseURLError = draft.baseURLValidationError { return .invalidBaseURL(baseURLError) }
        if draft.id == defaultProviderProfileID && !draft.isComplete { return .incompleteDefault }

        let previousDefault = defaultProviderProfile
        let previousDefaultUsable = isUsable(previousDefault)
        let profile = draft.profile.normalized
        let trimmedKey = draft.trimmedAPIKey
        let preserveUnreadableKeychainEntry = failedKeychainReadProfileIDs.contains(profile.id) && trimmedKey.isEmpty
        if !preserveUnreadableKeychainEntry {
            let status = writeKeychain(trimmedKey, account: Self.providerAPIKeyAccount(profile.id), context: "save provider apiKey into Keychain")
            guard status == errSecSuccess else { return .keychainWriteFailed(status) }
            failedKeychainReadProfileIDs.remove(profile.id)

            if profile.id == defaultProviderProfileID {
                writeKeychain(trimmedKey, account: Self.apiKeyAccount, context: "sync legacy apiKey mirror on save")
            }
        }
        commitProviderChanges {
            if let index = providerProfiles.firstIndex(where: { $0.id == draft.id }) {
                providerProfiles[index] = profile
            } else {
                providerProfiles.append(profile)
            }
            if !preserveUnreadableKeychainEntry {
                providerAPIKeys[profile.id] = trimmedKey
            }
        }
        if profile.id == defaultProviderProfileID,
           !previousDefaultUsable || !ProviderOrigin.sharesOrigin(previousDefault.baseURL, profile.baseURL) {
            onDefaultProviderDidChange?()
        }
        onProvidersDidChange?()
        return nil
    }

    @discardableResult
    func setDefaultProvider(_ profileID: UUID) -> Bool {
        ensureKeychainLoaded()
        guard providerProfile(id: profileID) != nil else { return false }
        let changed = defaultProviderProfileID != profileID
        commitProviderChanges { defaultProviderProfileID = profileID }
        if !failedKeychainReadProfileIDs.contains(profileID) {
            writeKeychain(providerAPIKeys[profileID] ?? "", account: Self.apiKeyAccount, context: "sync legacy apiKey mirror on default switch")
        }
        if changed { onDefaultProviderDidChange?() }
        return true
    }

    @discardableResult
    func deleteProvider(_ profileID: UUID) -> Bool {
        ensureKeychainLoaded()
        guard providerProfiles.count > 1, profileID != defaultProviderProfileID,
              providerProfiles.contains(where: { $0.id == profileID }) else { return false }
        let status = deleteKeychain(account: Self.providerAPIKeyAccount(profileID), context: "delete removed provider Keychain entry")
        guard status == errSecSuccess else { return false }
        commitProviderChanges {
            providerProfiles.removeAll { $0.id == profileID }
            providerAPIKeys[profileID] = nil
            failedKeychainReadProfileIDs.remove(profileID)
        }
        onProvidersDidChange?()
        return true
    }

    @discardableResult
    func addExcludedBundleID(_ raw: String) -> Bool {
        guard let normalized = CapturePrivacyPolicy.normalizeBundleID(raw) else { return false }
        guard !CapturePrivacyPolicy.isBuiltInExcluded(normalized) else { return false }
        let lowered = normalized.lowercased()
        guard !excludedBundleIDs.contains(where: { $0.lowercased() == lowered }) else { return false }
        excludedBundleIDs.append(normalized)
        return true
    }

    func removeExcludedBundleID(_ bundleID: String) {
        let lowered = bundleID.lowercased()
        excludedBundleIDs.removeAll { $0.lowercased() == lowered }
    }

    func addCustomAction() {
        guard customActions.count < Self.customActionLimit else { return }
        customActions.append(CustomActionConfig(name: "", prompt: ""))
    }

    func removeCustomAction(_ id: UUID) { customActions.removeAll { $0.id == id } }

    func updateCustomAction(_ updated: CustomActionConfig) {
        if updated.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && updated.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            removeCustomAction(updated.id)
            return
        }
        if let index = customActions.firstIndex(where: { $0.id == updated.id }) {
            customActions[index] = updated
        }
    }

    func addGlossaryEntry() {
        glossary.append(GlossaryEntry(source: "", translation: "", target: .language(targetLanguage)))
    }

    func removeGlossaryEntry(_ id: UUID) { glossary.removeAll { $0.id == id } }

    private func apply(_ record: SettingsRecord) {
        providerProfiles = record.providerProfiles
        defaultProviderProfileID = record.defaultProviderProfileID
        automaticallySelectTargetLanguage = record.automaticallySelectTargetLanguage
        targetLanguage = record.targetLanguage
        screenshotTranslationMode = record.screenshotTranslationMode
        prefersLocalSystemTranslation = record.prefersLocalSystemTranslation
        includeSelectionContext = record.includeSelectionContext
        excludedBundleIDs = record.excludedBundleIDs
        hotkey = record.hotkey
        screenshotHotkey = record.screenshotHotkey
        inputHotkey = record.inputHotkey
        inputHotkeyEnabled = record.inputHotkeyEnabled
        readingTextSize = record.readingTextSize
        appearanceMode = record.appearanceMode
        customActions = record.customActions
        glossary = record.glossary
    }

    private func bootstrapProviders(from record: SettingsRecord?, hadPersistedRecord: Bool) -> Bool {
        if hadPersistedRecord,
           !providerProfiles.isEmpty,
           let defaultID = defaultProviderProfileID,
           providerProfiles.contains(where: { $0.id == defaultID }) {
            pendingLegacyBaseURL = record?.explicitLegacyBaseURL
            hasLoadedKeychain = false
            return false
        }

        hasLoadedKeychain = true
        let legacyAccountKey = keychain.read(service: keychainService, account: Self.apiKeyAccount) ?? ""
        if providerProfiles.isEmpty {
            let defaults = LLMSettings()
            let profile = ProviderProfile(
                name: "默认",
                apiProtocol: record?.apiProtocol ?? defaults.apiProtocol,
                baseURL: record?.baseURL ?? defaults.baseURL,
                model: record?.model ?? defaults.model
            )
            providerProfiles = [profile]
            defaultProviderProfileID = profile.id
            let canMigrateLegacyKey = !legacyAccountKey.isEmpty
                && record?.explicitLegacyBaseURL.map { ProviderOrigin.sharesOrigin(profile.baseURL, $0) } == true
            if canMigrateLegacyKey {
                providerAPIKeys[profile.id] = legacyAccountKey
                writeKeychain(legacyAccountKey, account: Self.providerAPIKeyAccount(profile.id), context: "migrate legacy apiKey into provider profile")
            } else {
                providerAPIKeys[profile.id] = ""
            }
            return hadPersistedRecord || canMigrateLegacyKey
        }

        for profile in providerProfiles {
            loadKeychainEntry(for: profile.id)
        }
        let matchingDefault = defaultProviderProfileID.flatMap { id in providerProfiles.first(where: { $0.id == id }) }
        guard let matchingDefault else {
            let staleDefaultID = defaultProviderProfileID
            let promoted = usableProviderProfiles.first ?? providerProfiles[0]
            defaultProviderProfileID = promoted.id
            if let staleDefaultID {
                _ = deleteKeychain(account: Self.providerAPIKeyAccount(staleDefaultID), context: "delete stale default provider Keychain entry")
            }
            if !failedKeychainReadProfileIDs.contains(promoted.id) {
                writeKeychain(providerAPIKeys[promoted.id] ?? "", account: Self.apiKeyAccount, context: "sync promoted default apiKey mirror")
            }
            return true
        }

        if !failedKeychainReadProfileIDs.contains(matchingDefault.id),
           providerAPIKeys[matchingDefault.id, default: ""].isEmpty,
           !legacyAccountKey.isEmpty,
           let explicitLegacyBaseURL = record?.explicitLegacyBaseURL,
           ProviderOrigin.sharesOrigin(matchingDefault.baseURL, explicitLegacyBaseURL) {
            providerAPIKeys[matchingDefault.id] = legacyAccountKey
            writeKeychain(legacyAccountKey, account: Self.providerAPIKeyAccount(matchingDefault.id), context: "backfill default provider apiKey from legacy account")
            return true
        }
        return false
    }

    private func loadKeychainEntry(for profileID: UUID) {
        switch keychain.readResult(service: keychainService, account: Self.providerAPIKeyAccount(profileID)) {
        case .found(let value):
            providerAPIKeys[profileID] = value
            failedKeychainReadProfileIDs.remove(profileID)
        case .notFound:
            providerAPIKeys[profileID] = ""
            failedKeychainReadProfileIDs.remove(profileID)
        case .failed:
            failedKeychainReadProfileIDs.insert(profileID)
        }
    }

    private func ensureKeychainLoaded() {
        let targets: [ProviderProfile]
        if !hasLoadedKeychain {
            hasLoadedKeychain = true
            targets = providerProfiles
        } else if !failedKeychainReadProfileIDs.isEmpty {
            targets = providerProfiles.filter { failedKeychainReadProfileIDs.contains($0.id) }
        } else {
            return
        }
        for profile in targets {
            loadKeychainEntry(for: profile.id)
        }
        if let matchingDefault = defaultProviderProfileID.flatMap({ id in providerProfiles.first(where: { $0.id == id }) }),
           !failedKeychainReadProfileIDs.contains(matchingDefault.id),
           providerAPIKeys[matchingDefault.id, default: ""].isEmpty,
           let explicitLegacyBaseURL = pendingLegacyBaseURL,
           ProviderOrigin.sharesOrigin(matchingDefault.baseURL, explicitLegacyBaseURL) {
            switch keychain.readResult(service: keychainService, account: Self.apiKeyAccount) {
            case .found(let legacyAccountKey) where !legacyAccountKey.isEmpty:
                providerAPIKeys[matchingDefault.id] = legacyAccountKey
                writeKeychain(legacyAccountKey, account: Self.providerAPIKeyAccount(matchingDefault.id), context: "backfill default provider apiKey from legacy account")
                pendingLegacyBaseURL = nil
            case .notFound, .found:
                pendingLegacyBaseURL = nil
            case .failed:
                break
            }
        } else if pendingLegacyBaseURL != nil,
                  defaultProviderProfileID.map({ !failedKeychainReadProfileIDs.contains($0) }) ?? true {
            pendingLegacyBaseURL = nil
        }
    }

    private func makeSettings(profile: ProviderProfile, apiKey: String) -> LLMSettings {
        LLMSettings(
            providerProfileID: profile.id,
            providerProfileName: profile.trimmedName,
            apiProtocol: profile.apiProtocol,
            baseURL: profile.trimmedBaseURL,
            model: profile.trimmedModel,
            anthropicMaxOutputTokens: profile.anthropicMaxOutputTokens,
            apiKey: apiKey,
            automaticallySelectTargetLanguage: automaticallySelectTargetLanguage,
            targetLanguage: targetLanguage,
            screenshotTranslationMode: screenshotTranslationMode,
            prefersLocalSystemTranslation: prefersLocalSystemTranslation,
            includeSelectionContext: includeSelectionContext,
            glossary: glossary,
            customActions: customActions
        )
    }

    private func isUsable(_ profile: ProviderProfile) -> Bool {
        profile.hasCompleteConnection
            && !failedKeychainReadProfileIDs.contains(profile.id)
            && !trimmedAPIKey(for: profile.id).isEmpty
    }

    private func trimmedAPIKey(for profileID: UUID) -> String {
        ensureKeychainLoaded()
        return (providerAPIKeys[profileID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func providerProfile(id requestedID: UUID?) -> ProviderProfile? {
        guard let requestedID,
              let profile = providerProfiles.first(where: { $0.id == requestedID }),
              isUsable(profile) else { return nil }
        return profile
    }

    private static func providerAPIKeyAccount(_ id: UUID) -> String {
        providerAPIKeyPrefix + id.uuidString.lowercased() + ".apiKey"
    }

    @discardableResult
    private func writeKeychain(_ value: String, account: String, context: String) -> OSStatus {
        let status = keychain.write(value, service: keychainService, account: account)
        if status != errSecSuccess {
            Self.logger.error("Failed to \(context, privacy: .public) (OSStatus \(status)).")
        }
        return status
    }

    @discardableResult
    private func deleteKeychain(account: String, context: String) -> OSStatus {
        let status = keychain.delete(service: keychainService, account: account)
        if status != errSecSuccess {
            Self.logger.error("Failed to \(context, privacy: .public) (OSStatus \(status)).")
        }
        return status
    }

    private func commitProviderChanges(_ changes: () -> Void) {
        isCommittingProviderChanges = true
        changes()
        isCommittingProviderChanges = false
        persist()
    }

    private func persistIfReady() {
        guard !isLoadingPersistedValues, !isCommittingProviderChanges else { return }
        persist()
    }

    private func schedulePersistIfReady() {
        guard !isLoadingPersistedValues, !isCommittingProviderChanges else { return }
        persistTask?.cancel()
        let delay = persistDebounce
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay * 1000))
            guard !Task.isCancelled, let self else { return }
            self.persistTask = nil
            self.persist()
        }
    }

    private func flushPendingPersist() {
        guard persistTask != nil else { return }
        persist()
    }

    private func persist() {
        persistTask?.cancel()
        persistTask = nil
        let legacy = defaultProviderProfile
        let payload = SettingsRecord(
            schemaVersion: Self.currentSchemaVersion,
            providerProfiles: providerProfiles,
            defaultProviderProfileID: defaultProviderProfileID,
            automaticallySelectTargetLanguage: automaticallySelectTargetLanguage,
            targetLanguage: targetLanguage,
            screenshotTranslationMode: screenshotTranslationMode,
            prefersLocalSystemTranslation: prefersLocalSystemTranslation,
            includeSelectionContext: includeSelectionContext,
            excludedBundleIDs: excludedBundleIDs,
            hotkey: hotkey,
            screenshotHotkey: screenshotHotkey,
            inputHotkey: inputHotkey,
            inputHotkeyEnabled: inputHotkeyEnabled,
            readingTextSize: readingTextSize,
            appearanceMode: appearanceMode,
            customActions: customActions,
            glossary: glossary,
            apiProtocol: legacy.apiProtocol,
            baseURL: legacy.baseURL,
            model: legacy.model
        )
        do {
            let data = try JSONEncoder().encode(payload)
            defaults.set(data, forKey: Self.recordKey)
        } catch {
            Self.logger.error("Failed to encode llmSettings: \(error.localizedDescription, privacy: .public)")
        }
    }
}
