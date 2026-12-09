import Foundation
import Observation

@MainActor
@Observable
final class SettingsSession {
    var selectedSection: SettingsSection

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private var _providerEditor: ProviderEditorState?

    init(
        store: SettingsStore,
        initialSection: SettingsSection = .services,
        providerEditor: ProviderEditorState? = nil
    ) {
        self.store = store
        self.selectedSection = initialSection
        self._providerEditor = providerEditor
    }

    var hasLoadedProviderEditor: Bool { _providerEditor != nil }

    var providerEditor: ProviderEditorState {
        if let existing = _providerEditor { return existing }
        let created = ProviderEditorState(store: store)
        _providerEditor = created
        return created
    }

    func openDefaultProvider() {
        openProvider(store.defaultProviderProfile.id)
    }

    func openProvider(_ id: UUID?) {
        selectedSection = .services
        if let id {
            providerEditor.select(id)
        }
    }

    func stopProviderTest() {
        _providerEditor?.stopTest()
    }
}
