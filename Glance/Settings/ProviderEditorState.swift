import Foundation
import Observation

@MainActor
@Observable
final class ProviderEditorState {
    struct Feedback: Equatable {
        var text: String
        var isError = false
    }

    private struct DraftEntry {
        var draft: ProviderProfileDraft
        var inheritedKeyBaseURL: String?
    }

    let store: SettingsStore
    private var entries: [UUID: DraftEntry] = [:]
    private var newIDs: [UUID] = []
    private let service: any TranslationPort
    private(set) var selectedID: UUID
    private(set) var feedback: Feedback?
    private(set) var testSession: TranslationSession?

    init(store: SettingsStore, service: any TranslationPort = TranslationService()) {
        self.store = store
        self.service = service
        selectedID = store.defaultProviderProfile.id
        ensureEntry(for: selectedID)
    }

    var selectedDraft: ProviderProfileDraft {
        entries[selectedID]?.draft
            ?? store.draft(for: selectedID)
            ?? store.draft(for: store.defaultProviderProfile.id)
            ?? ProviderProfileDraft(profile: store.defaultProviderProfile, apiKey: "")
    }

    var rows: [ProviderProfileDraft] {
        store.providerProfiles.compactMap { entries[$0.id]?.draft ?? store.draft(for: $0.id) }
            + newIDs.compactMap { entries[$0]?.draft }
    }

    func isDirty(_ id: UUID) -> Bool {
        guard let draft = entries[id]?.draft else { return false }
        return draft != store.draft(for: id)
    }

    var isDirty: Bool { isDirty(selectedID) }
    var isNew: Bool { store.draft(for: selectedID) == nil }
    var nameValidationMessage: String? {
        guard isDirty || isNew else { return nil }
        return store.providerNameError(for: selectedDraft)?.message
    }
    var baseURLValidationMessage: String? {
        selectedDraft.baseURLValidationError?.message
    }
    var outputCapacityValidationMessage: String? {
        selectedDraft.hasValidAnthropicMaxOutputTokens ? nil : ProviderProfileDraft.invalidAnthropicMaxOutputTokensMessage
    }
    var canDelete: Bool {
        isNew || (selectedID != store.defaultProviderProfileID && store.providerProfiles.count > 1)
    }
    var canUseSavedAsDefault: Bool {
        !isNew && !isDirty && selectedDraft.isComplete && selectedID != store.defaultProviderProfileID
    }

    @discardableResult
    func useSavedAsDefault() -> Bool {
        guard canUseSavedAsDefault, store.setDefaultProvider(selectedID) else { return false }
        feedback = Feedback(text: "已设为默认")
        return true
    }

    func edit(_ incoming: ProviderProfileDraft) {
        guard incoming.id == selectedID, incoming != selectedDraft else { return }
        var draft = incoming
        var inheritedKeyBaseURL = entries[selectedID]?.inheritedKeyBaseURL
        if draft.apiKey != selectedDraft.apiKey {
            inheritedKeyBaseURL = nil
        } else if let inheritedBaseURL = inheritedKeyBaseURL,
                  !ProviderOrigin.sharesOrigin(draft.baseURL, inheritedBaseURL) {
            draft.apiKey = ""
            inheritedKeyBaseURL = nil
        }
        entries[selectedID] = DraftEntry(draft: draft, inheritedKeyBaseURL: inheritedKeyBaseURL)
        clearTransientState()
    }

    func selectProtocol(_ value: APIProtocol) {
        var draft = selectedDraft
        let previous = draft.apiProtocol
        guard value != previous else { return }
        if draft.trimmedBaseURL.isEmpty || draft.baseURL == previous.defaultBaseURL {
            draft.baseURL = value.defaultBaseURL
        }
        if draft.trimmedModel.isEmpty || draft.model == previous.defaultModel {
            draft.model = value.defaultModel
        }
        draft.apiProtocol = value
        edit(draft)
    }

    func fillProtocolDefaults() {
        var draft = selectedDraft
        draft.baseURL = draft.apiProtocol.defaultBaseURL
        draft.model = draft.apiProtocol.defaultModel
        edit(draft)
    }

    func select(_ id: UUID) {
        guard id != selectedID else { return }
        ensureEntry(for: id)
        guard entries[id] != nil else { return }
        clearTransientState()
        selectedID = id
    }

    func add() {
        clearTransientState()
        let draft = store.newProviderDraft(copying: selectedDraft, excludingNames: rows.map(\.trimmedName))
        entries[draft.id] = DraftEntry(
            draft: draft,
            inheritedKeyBaseURL: draft.trimmedAPIKey.isEmpty ? nil : draft.baseURL
        )
        newIDs.append(draft.id)
        selectedID = draft.id
    }

    @discardableResult
    func save() -> Bool {
        if let error = store.saveProviderDraft(selectedDraft) {
            feedback = Feedback(text: error.message, isError: true)
            return false
        }
        if let saved = store.draft(for: selectedID) {
            entries[selectedID] = DraftEntry(draft: saved)
        }
        newIDs.removeAll { $0 == selectedID }
        feedback = Feedback(text: "已保存")
        return true
    }

    func restore() {
        clearTransientState()
        let id = selectedID
        if let saved = store.draft(for: id) {
            entries[id] = DraftEntry(draft: saved)
        } else {
            entries.removeValue(forKey: id)
            newIDs.removeAll { $0 == id }
            selectDefaultProfile()
        }
    }

    @discardableResult
    func deleteSelected() -> Bool {
        guard canDelete else { return false }
        if isNew {
            restore()
            return true
        }
        let id = selectedID
        guard store.deleteProvider(id) else { return false }
        clearTransientState()
        entries.removeValue(forKey: id)
        selectDefaultProfile()
        return true
    }

    func startTest() {
        if let baseURLError = selectedDraft.baseURLValidationError {
            feedback = Feedback(text: baseURLError.message, isError: true)
            return
        }
        guard selectedDraft.hasValidAnthropicMaxOutputTokens else {
            feedback = Feedback(text: ProviderProfileDraft.invalidAnthropicMaxOutputTokensMessage, isError: true)
            return
        }
        guard selectedDraft.isComplete else { return }
        clearTransientState()
        let snapshot = store.settings(for: selectedDraft)
        let session = TranslationSession(service: service, settings: { snapshot })
        testSession = session
        session.translate(TranslationService.sampleText, mode: .cloudProviderTest)
    }

    func stopTest() { testSession?.cancel() }

    private func ensureEntry(for id: UUID) {
        if entries[id] == nil, let saved = store.draft(for: id) {
            entries[id] = DraftEntry(draft: saved)
        }
    }

    private func selectDefaultProfile() {
        selectedID = store.defaultProviderProfile.id
        ensureEntry(for: selectedID)
    }

    private func clearTransientState() {
        testSession?.cancel()
        testSession = nil
        feedback = nil
    }
}
