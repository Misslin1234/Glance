import Foundation
import os
import XCTest
@testable import Glance

@MainActor
final class SettingsSessionTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "dev.lin.Glance.settingsSession.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    private func makePersistedStoreWithCountingKeychain() -> (store: SettingsStore, readCount: @Sendable () -> Int) {
        let backing = KeychainStorage.inMemory()
        let seedStore = SettingsStore(defaults: defaults, persistDebounce: 0, keychain: backing)
        var initial = seedStore.draft(for: seedStore.defaultProviderProfile.id) ?? seedStore.newProviderDraft()
        initial.name = "默认"
        initial.baseURL = "https://api.example.com/v1"
        initial.model = "gpt-5"
        initial.apiKey = "sk-persisted-default"
        XCTAssertNil(seedStore.saveProviderDraft(initial))

        let reads = OSAllocatedUnfairLock(initialState: 0)
        let countingKeychain = KeychainStorage(
            read: { service, account in
                reads.withLock { $0 += 1 }
                return backing.read(service: service, account: account)
            },
            write: backing.write
        )
        let coldStore = SettingsStore(defaults: defaults, persistDebounce: 0, keychain: countingKeychain)
        return (coldStore, { reads.withLock { $0 } })
    }

    func testColdInitAndNonServiceSectionsAvoidKeychainReads() {
        let (store, readCount) = makePersistedStoreWithCountingKeychain()
        let session = SettingsSession(store: store, initialSection: .general)

        XCTAssertEqual(readCount(), 0)
        XCTAssertFalse(session.hasLoadedProviderEditor)

        for section: SettingsSection in [.general, .shortcuts, .translation, .actions, .glossary] {
            session.selectedSection = section
        }
        session.stopProviderTest()

        XCTAssertEqual(readCount(), 0)
        XCTAssertFalse(session.hasLoadedProviderEditor)

        let editor = session.providerEditor
        XCTAssertTrue(session.hasLoadedProviderEditor)
        XCTAssertGreaterThan(readCount(), 0)
        XCTAssertTrue(session.providerEditor === editor)
    }

    func testOpenDefaultProviderRoutesToServicesWithoutDiscardingOrSavingDrafts() {
        let (store, _) = makePersistedStoreWithCountingKeychain()
        let session = SettingsSession(store: store, initialSection: .general)
        let defaultID = store.defaultProviderProfile.id

        let editor = session.providerEditor
        var unsavedDefault = editor.selectedDraft
        unsavedDefault.model = "unsaved-default-model"
        editor.edit(unsavedDefault)
        editor.add()
        let addedID = editor.selectedID
        XCTAssertNotEqual(addedID, defaultID)

        session.selectedSection = .translation
        session.openDefaultProvider()

        XCTAssertEqual(session.selectedSection, .services)
        XCTAssertEqual(editor.selectedID, defaultID)
        XCTAssertEqual(editor.selectedDraft.model, "unsaved-default-model")
        XCTAssertNotEqual(store.settings.model, "unsaved-default-model")
    }

    func testOpenProviderSupportsSpecificTargetNilFallbackAndLastSectionRetention() {
        let (store, _) = makePersistedStoreWithCountingKeychain()
        var second = store.newProviderDraft()
        second.name = "备用"
        second.baseURL = "https://backup.example.com/v1"
        second.model = "claude-sonnet"
        second.apiKey = "sk-backup"
        XCTAssertNil(store.saveProviderDraft(second))

        let session = SettingsSession(store: store, initialSection: .general)
        session.openProvider(second.id)

        XCTAssertEqual(session.selectedSection, .services)
        XCTAssertTrue(session.hasLoadedProviderEditor)
        XCTAssertEqual(session.providerEditor.selectedID, second.id)

        var draft = session.providerEditor.selectedDraft
        draft.model = "unsaved-backup-model"
        session.providerEditor.edit(draft)

        session.selectedSection = .shortcuts
        session.stopProviderTest()
        XCTAssertEqual(session.selectedSection, .shortcuts)

        session.openProvider(nil)
        XCTAssertEqual(session.selectedSection, .services)
        XCTAssertEqual(session.providerEditor.selectedID, second.id)
        XCTAssertEqual(session.providerEditor.selectedDraft.model, "unsaved-backup-model")
    }
}
