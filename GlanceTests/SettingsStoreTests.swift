import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Glance

@MainActor
class SettingsStoreTestCase: XCTestCase {
    let suiteName = "SettingsStoreTests"
    let keychainService = "dev.lin.Glance.tests.settings"

    var defaults: UserDefaults!
    var keychain: KeychainStorage!
    /// 测试创建的 per-profile Keychain account（工单 #53）：保留调用面兼容。
    var profileAccountsToClean: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        keychain = .inMemory()
        profileAccountsToClean = []
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        keychain = nil
        try await super.tearDown()
    }

    /// 保存方案草稿并登记其 Keychain account 供 tearDown 清理。
    @discardableResult
    func save(_ store: SettingsStore, _ draft: ProviderProfileDraft) -> SettingsStore.ProviderSaveError? {
        profileAccountsToClean.append("provider.\(draft.id.uuidString.lowercased()).apiKey")
        return store.saveProviderDraft(draft)
    }

    /// 登记 store 现有全部方案的 Keychain account（init 迁移创建的也在内）。
    func track(_ store: SettingsStore) {
        for profile in store.providerProfiles {
            profileAccountsToClean.append("provider.\(profile.id.uuidString.lowercased()).apiKey")
        }
    }
}

@MainActor
final class SettingsStoreTests: SettingsStoreTestCase {
    /// 无任何存储时：GLM 预置 + 简体中文 + 空 API Key。
    func testFreshInstallUsesGLMPresets() {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        let profile = store.defaultProviderProfile
        XCTAssertEqual(profile.apiProtocol, .openAI)
        XCTAssertEqual(profile.baseURL, "https://open.bigmodel.cn/api/paas/v4")
        XCTAssertEqual(profile.model, "glm-4.6")
        XCTAssertEqual(store.targetLanguage, .simplifiedChinese)
        XCTAssertTrue(store.automaticallySelectTargetLanguage, "新安装默认自动选择翻译方向")
        XCTAssertEqual(store.translationTargetMode, .automatic)
        XCTAssertEqual(store.apiKey(for: profile.id), "")
        XCTAssertEqual(store.providerProfiles.count, 1)
        XCTAssertEqual(store.defaultProviderProfile.name, "默认")
        XCTAssertEqual(store.settings.providerProfileID, store.defaultProviderProfileID)
        XCTAssertEqual(store.inputHotkey, .inputStandard)
        XCTAssertTrue(store.inputHotkeyEnabled)
        XCTAssertEqual(store.readingTextSize, .standard)
        XCTAssertEqual(store.appearanceMode, .system)
        XCTAssertEqual(store.screenshotTranslationMode, .localRecognition, "新安装默认使用本地识字")
        XCTAssertEqual(store.settings.screenshotTranslationMode, .localRecognition)
        XCTAssertTrue(store.prefersLocalSystemTranslation, "新安装默认优先使用本地极速翻译")
        XCTAssertTrue(store.settings.prefersLocalSystemTranslation)
    }

    func testPrefersLocalSystemTranslationPersistsImmediatelyAndDefaultsTrueForLegacyRecords() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 10, keychain: keychain)
        XCTAssertTrue(store.prefersLocalSystemTranslation)
        for enabled in [false, true] {
            store.prefersLocalSystemTranslation = enabled
            let data = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["prefersLocalSystemTranslation"] as? Bool, enabled)
            XCTAssertEqual(store.settings.prefersLocalSystemTranslation, enabled)
            let draft = store.newProviderDraft()
            XCTAssertEqual(store.settings(for: draft).prefersLocalSystemTranslation, enabled)
            let restored = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
            XCTAssertEqual(restored.prefersLocalSystemTranslation, enabled)
            XCTAssertEqual(restored.settings.prefersLocalSystemTranslation, enabled)
        }

        defaults.set(Data(#"{"model":"legacy-model"}"#.utf8), forKey: "llmSettings")
        let legacy = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertTrue(legacy.prefersLocalSystemTranslation, "旧记录缺省字段默认开启本地极速翻译")
        XCTAssertTrue(legacy.settings.prefersLocalSystemTranslation)
    }

    func testScreenshotTranslationModePersistsImmediatelyAndPropagatesToSettings() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 10, keychain: keychain)
        XCTAssertEqual(store.screenshotTranslationMode, .localRecognition)
        for mode in [ScreenshotTranslationMode.vision, .localRecognition] {
            store.screenshotTranslationMode = mode
            let data = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["screenshotTranslationMode"] as? String, mode.rawValue)
            XCTAssertEqual(store.settings.screenshotTranslationMode, mode)
            let draft = store.newProviderDraft()
            XCTAssertEqual(store.settings(for: draft).screenshotTranslationMode, mode)
            let restored = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
            XCTAssertEqual(restored.screenshotTranslationMode, mode)
            XCTAssertEqual(restored.settings.screenshotTranslationMode, mode)
        }
    }

    func testAppearanceChoicesPersistImmediatelyAcrossRestart() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        for mode in AppAppearanceMode.allCases {
            store.appearanceMode = mode
            let data = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["appearanceMode"] as? String, mode.rawValue)
            let restored = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
            XCTAssertEqual(restored.appearanceMode, mode)
        }
    }

    /// settings 快照与方案字段一致（含自定义动作，工单 #31：快照是配置的唯一通路）。
    func testSnapshotReflectsAllFields() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var draft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        draft.model = "snap-model"
        draft.apiKey = "sk-snap"
        XCTAssertNil(save(store, draft))
        store.customActions = [CustomActionConfig(name: "语法检查", prompt: "Check the grammar of the text.")]
        let snapshot = store.settings
        let profile = store.defaultProviderProfile
        XCTAssertEqual(snapshot.model, "snap-model")
        XCTAssertEqual(snapshot.apiKey, "sk-snap")
        XCTAssertEqual(snapshot.apiProtocol, profile.apiProtocol)
        XCTAssertEqual(snapshot.automaticallySelectTargetLanguage, store.automaticallySelectTargetLanguage)
        XCTAssertEqual(snapshot.targetLanguage, store.targetLanguage)
        XCTAssertEqual(snapshot.baseURL, profile.baseURL)
        XCTAssertEqual(snapshot.customActions, store.customActions, "自定义动作随快照携带，不再走旁路闭包")
    }

    /// 旧版面板高度设置不再生效，下一次写设置时从 blob 移除。
    func testLegacyPanelHeightIsIgnoredAndRemoved() throws {
        defaults.set(Data(#"{"panelMaxHeight":640,"model":"legacy-model"}"#.utf8), forKey: "llmSettings")
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(store.defaultProviderProfile.model, "legacy-model")
        store.targetLanguage = .english
        let data = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["panelMaxHeight"])
    }

    /// 兜底热键默认 ⌥⌘G，改键后重启保留。
    func testHotkeyDefaultsAndPersists() {
        let first = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(first.hotkey, .standard)

        let remapped = Hotkey(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(controlKey | shiftKey))
        first.hotkey = remapped

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.hotkey, remapped)
    }

    /// 截图取词热键（工单 #28）：默认 ⌥⌘S，改键后重启保留；旧格式缺省落默认值。
    func testScreenshotHotkeyDefaultsPersistsAndLegacyFallsBack() {
        let first = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(first.screenshotHotkey, .screenshotStandard)

        let remapped = Hotkey(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(cmdKey | shiftKey))
        first.screenshotHotkey = remapped

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.screenshotHotkey, remapped)

        // 旧格式 blob（无 screenshotHotkey）：缺省字段落登记默认值
        defaults.set(Data(#"{"model":"legacy-model"}"#.utf8), forKey: "llmSettings")
        let legacy = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(legacy.screenshotHotkey, .screenshotStandard)
    }

    /// 自定义动作（工单 #40）：增改删后重启保留；删除即从磁盘消失。
    func testCustomActionsRoundTripAddEditRemove() async throws {
        let first = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 0.05, keychain: keychain)
        XCTAssertEqual(first.customActions, [], "默认无自定义动作")

        first.addCustomAction()
        first.addCustomAction()
        first.customActions[0].name = "解释报错"
        first.customActions[0].prompt = "Explain the error message."
        first.customActions[1].name = "地道英文"
        first.customActions[1].prompt = "Rewrite in idiomatic English."
        await waitUntil {
            self.defaults.data(forKey: "llmSettings").map { String(decoding: $0, as: UTF8.self).contains("解释报错") } ?? false
        }

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.customActions.count, 2, "重启保留全部条目")
        XCTAssertEqual(reloaded.customActions[0].name, "解释报错")
        XCTAssertEqual(reloaded.customActions[1].prompt, "Rewrite in idiomatic English.")
        XCTAssertTrue(reloaded.customActions.allSatisfy(\.isConfigured))

        reloaded.removeCustomAction(reloaded.customActions[0].id)
        await waitUntil {
            !(self.defaults.data(forKey: "llmSettings").map { String(decoding: $0, as: UTF8.self).contains("解释报错") } ?? true)
        }
        let removed = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(removed.customActions.map(\.name), ["地道英文"], "删除后重启只剩未删条目")
        XCTAssertEqual(removed.settings.customActions.count, 1, "settings 快照携带自定义动作")
    }

    /// 上限三个（工单 #40）：已满三条时添加是 no-op；删一条后可再加。
    func testAddCustomActionCapsAtThree() async throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 0.05, keychain: keychain)
        for index in 0..<SettingsStore.customActionLimit {
            store.addCustomAction()
            store.customActions[index].name = "动作\(index)"
            store.customActions[index].prompt = "Prompt \(index)."
        }
        XCTAssertEqual(store.customActions.count, SettingsStore.customActionLimit)

        store.addCustomAction()
        XCTAssertEqual(store.customActions.count, SettingsStore.customActionLimit, "第四条不加")
        await waitUntil {
            self.defaults.data(forKey: "llmSettings").map { String(decoding: $0, as: UTF8.self).contains("动作2") } ?? false
        }

        store.removeCustomAction(store.customActions[0].id)
        store.addCustomAction()
        XCTAssertEqual(store.customActions.count, SettingsStore.customActionLimit, "删一补一")
    }

    /// 清空两字段即移除该行（工单 #40 评审）：与旧版单槽位「清空归 nil」同语义——
    /// 全空草稿不占提示条键位，也不能留在数组里占上限名额。
    func testClearingBothFieldsRemovesCustomAction() async throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 0.05, keychain: keychain)
        store.addCustomAction()
        store.addCustomAction()
        store.customActions[0].name = "解释报错"
        store.customActions[0].prompt = "Explain the error."
        store.customActions[1].name = "地道英文"
        store.customActions[1].prompt = "Rewrite idiomatically."

        // 模拟视图侧逐字清空：先清空名称（半截草稿保留），再清空提示词（全空 → 移除）
        var clearing = store.customActions[0]
        clearing.name = ""
        store.updateCustomAction(clearing)
        XCTAssertEqual(store.customActions.count, 2, "半截草稿仍保留")

        clearing.prompt = "  "
        store.updateCustomAction(clearing)
        XCTAssertEqual(store.customActions.map(\.name), ["地道英文"], "两字段全空即移除")

        await waitUntil {
            !(self.defaults.data(forKey: "llmSettings").map { String(decoding: $0, as: UTF8.self).contains("Explain the error.") } ?? true)
        }
        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.customActions.count, 1, "移除后重启不复活")
    }

    /// 自定义动作草稿（只填一半）保留但不生效——输入框不因未配置而被清空，语义沿用术语表。
    func testCustomActionDraftKeptButNotConfigured() async throws {
        let first = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 0.05, keychain: keychain)
        first.addCustomAction()
        first.customActions[0].name = "润色"
        await waitUntil {
            self.defaults.data(forKey: "llmSettings").map { String(decoding: $0, as: UTF8.self).contains("润色") } ?? false
        }

        XCTAssertEqual(first.customActions[0].name, "润色", "草稿不丢")
        XCTAssertFalse(first.customActions[0].isConfigured, "只填名称不算已配置")

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.customActions.map(\.name), ["润色"], "草稿重启保留")
        XCTAssertFalse(reloaded.customActions[0].isConfigured)
    }

    /// 旧版单槽位 `customAction` 键（工单 #40）：升级后迁成数组首项、原样生效（提示条行为不变）；
    /// 迁完落盘写新键、旧键消失，重启不再重复迁移。
    func testLegacySingleSlotCustomActionMigratesToFirstItem() throws {
        let legacy = #"{"model":"glm-4.6","customAction":{"name":"润色","prompt":"Polish the text."}}"#
        defaults.set(Data(legacy.utf8), forKey: "llmSettings")

        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(store.customActions.count, 1, "旧配置迁成数组唯一一项")
        XCTAssertEqual(store.customActions[0].name, "润色")
        XCTAssertEqual(store.customActions[0].prompt, "Polish the text.")
        XCTAssertTrue(store.customActions[0].isConfigured, "迁移后照常出键")
        XCTAssertEqual(store.settings.customActions, store.customActions, "快照随迁")

        // 迁移的落盘在 init 里同步完成：blob 已写新键、旧键消失。
        let persisted = String(decoding: defaults.data(forKey: "llmSettings") ?? Data(), as: UTF8.self)
        XCTAssertTrue(persisted.contains(#""customActions""#), "迁移后写新键")
        XCTAssertFalse(persisted.contains(#""customAction""#), "旧键随 blob 重写消失")
        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.customActions.map(\.name), ["润色"], "重启不丢、不重复迁移")
    }

    /// 术语表（工单 #25）：默认空表；增改删后重启保留；草稿行保留但不生效；快照携带。
    func testGlossaryRoundTripAddEditRemove() async throws {
        let first = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 0.05, keychain: keychain)
        XCTAssertEqual(first.glossary, [], "默认空表")

        first.addGlossaryEntry()
        first.addGlossaryEntry()
        XCTAssertEqual(first.glossary.map(\.target), [.language(.simplifiedChinese), .language(.simplifiedChinese)])
        first.glossary[0].source = "hotkey"
        first.glossary[0].translation = "快捷键"
        first.glossary[1].source = "draft-only"
        await waitUntil {
            self.defaults.data(forKey: "llmSettings").map { String(decoding: $0, as: UTF8.self).contains("快捷键") } ?? false
        }

        let edited = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(edited.glossary.count, 2, "重启保留全部条目（含草稿）")
        XCTAssertTrue(edited.glossary[0].isConfigured, "填满两字段即生效")
        XCTAssertFalse(edited.glossary[1].isConfigured, "半截草稿保留但不生效")

        edited.removeGlossaryEntry(edited.glossary[0].id)
        await waitUntil {
            !(self.defaults.data(forKey: "llmSettings").map { String(decoding: $0, as: UTF8.self).contains("快捷键") } ?? true)
        }
        let removed = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(removed.glossary.map(\.source), ["draft-only"], "删除后重启只剩未删条目")
        XCTAssertEqual(removed.settings.glossary.count, 1, "settings 快照携带术语表")
    }

    func testGlossaryTargetSelectionPersists() async throws {
        let first = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 0.05, keychain: keychain)
        first.targetLanguage = .english
        first.addGlossaryEntry()
        XCTAssertEqual(first.glossary[0].target, .language(.english), "新条目沿用当前目标语言")
        first.glossary[0].source = "Glance"
        first.glossary[0].translation = "Glance"
        first.glossary[0].target = .allLanguages
        await waitUntil {
            self.defaults.data(forKey: "llmSettings").map { String(decoding: $0, as: UTF8.self).contains(#""target":"all""#) } ?? false
        }

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.glossary[0].target, .allLanguages)
        XCTAssertTrue(reloaded.glossary[0].isConfigured)
    }

    /// 自由文本字段的防抖（工单 #19，工单 #53 起经术语表驱动）：窗口内多次改动合并为一次 flush。
    func testTextEditsAreCoalescedBeforeFlush() async throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 0.5, keychain: keychain)
        store.addGlossaryEntry()
        store.glossary[0].source = "a.test"
        store.glossary[0].translation = "甲"
        store.glossary[0].source = "b.test"

        // 防抖窗口内：不得出现任何落盘（同步实现会在第一次赋值后就写下记录）
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(defaults.data(forKey: "llmSettings"), "窗口内不得逐次落盘")

        await waitUntil { self.defaults.data(forKey: "llmSettings") != nil }
        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.glossary[0].source, "b.test", "flush 的是最后一次值")
    }

    /// 离散选择（目标语言 / 兜底热键）保持即时落盘，不过防抖窗口。
    func testStructuralSettingsPersistImmediately() {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 10, keychain: keychain)
        store.targetLanguage = .english
        XCTAssertNotNil(defaults.data(forKey: "llmSettings"), "离散选择即时落盘")
        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.targetLanguage, .english)
    }

    func testWillTerminateFlushesPendingDebouncedEdits() async throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, persistDebounce: 60, keychain: keychain)
        var draft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        draft.apiKey = "sk-pending"
        XCTAssertNil(save(store, draft))
        store.addGlossaryEntry()
        store.glossary[0].source = "pending.test"
        XCTAssertNotNil(defaults.data(forKey: "llmSettings"), "方案保存即时落盘（显式提交边界）")
        XCTAssertFalse(
            defaults.data(forKey: "llmSettings").map { String(decoding: $0, as: UTF8.self).contains("pending.test") } ?? true,
            "防抖窗口内的术语表修改不得提前落盘"
        )

        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        await waitUntil { self.defaults.data(forKey: "llmSettings") != nil }

        let persisted = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
        // JSONEncoder 默认把 / 转义成 \/，断言用不含斜杠的子串。
        XCTAssertTrue(String(decoding: persisted, as: UTF8.self).contains("pending.test"), "窗口内的文本修改须落盘")
        XCTAssertEqual(keychain.read(keychainService, "apiKey"), "sk-pending")
    }

    func testDebouncedCollectionsPersistWithoutKeychainWritesWhileProviderCommitsWriteKeychain() async throws {
        struct KeychainWrite: Equatable, Sendable {
            let value: String
            let service: String
            let account: String
        }
        final class WriteLog: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [KeychainWrite] = []
            func append(_ write: KeychainWrite) { lock.withLock { entries.append(write) } }
            func takeAll() -> [KeychainWrite] {
                lock.withLock {
                    defer { entries.removeAll() }
                    return entries
                }
            }
            var current: [KeychainWrite] { lock.withLock { entries } }
        }
        let log = WriteLog()
        let backing: KeychainStorage = keychain
        let recordingKeychain = KeychainStorage(
            read: backing.read,
            write: { value, service, account in
                log.append(KeychainWrite(value: value, service: service, account: account))
                return backing.write(value, service: service, account: account)
            }
        )
        let store = SettingsStore(
            defaults: defaults,
            keychainService: keychainService,
            persistDebounce: 0.05,
            keychain: recordingKeychain
        )
        track(store)
        XCTAssertTrue(log.current.isEmpty)

        store.addGlossaryEntry()
        store.glossary[0].source = "term"
        store.glossary[0].translation = "术语"
        store.addCustomAction()
        store.customActions[0].name = "润色"
        store.customActions[0].prompt = "Polish the text."

        await waitUntil {
            guard let data = self.defaults.data(forKey: "llmSettings") else { return false }
            let json = String(decoding: data, as: UTF8.self)
            return json.contains("术语") && json.contains("Polish the text.")
        }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(log.current.isEmpty, "防抖落盘只写 UserDefaults JSON，不得触发 Keychain IPC")

        var defaultDraft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        defaultDraft.apiKey = "sk-default"
        XCTAssertNil(save(store, defaultDraft))
        let defaultAccount = "provider.\(defaultDraft.id.uuidString.lowercased()).apiKey"
        XCTAssertEqual(
            log.takeAll(),
            [
                KeychainWrite(value: "sk-default", service: keychainService, account: defaultAccount),
                KeychainWrite(value: "sk-default", service: keychainService, account: "apiKey"),
            ]
        )

        var backupDraft = store.newProviderDraft()
        backupDraft.name = "备用"
        backupDraft.apiKey = "sk-backup"
        XCTAssertNil(save(store, backupDraft))
        let backupAccount = "provider.\(backupDraft.id.uuidString.lowercased()).apiKey"
        XCTAssertEqual(
            log.takeAll(),
            [KeychainWrite(value: "sk-backup", service: keychainService, account: backupAccount)],
            "保存非默认方案只写该方案自己的 Keychain 账户"
        )

        XCTAssertTrue(store.setDefaultProvider(backupDraft.id))
        XCTAssertEqual(
            log.takeAll(),
            [KeychainWrite(value: "sk-backup", service: keychainService, account: "apiKey")],
            "切换默认方案只同步旧 apiKey 账户，不重写各方案独立账户"
        )
        XCTAssertEqual(keychain.read(keychainService, "apiKey"), "sk-backup")
    }

    /// 旧版术语无 target：归到升级时的目标语言，并立即落盘，避免下次启动重复迁移。
    /// 同 blob 里的旧版单槽位自定义动作也一并迁移（工单 #40）。
    func testLegacyRecordMigratesGlossaryToCurrentTargetLanguage() {
        let legacy = #"{"apiProtocol":"anthropic","baseURL":"https://api.anthropic.com","model":"claude-sonnet-4-5","targetLanguage":"ja","hotkey":{"keyCode":5,"modifiers":2304},"customAction":{"name":"润色","prompt":"polish"},"glossary":[{"id":"BA187D9E-2B9A-4E62-9B62-2E3F0B5E6F9A","source":"hotkey","translation":"快捷键"}]}"#
        defaults.set(Data(legacy.utf8), forKey: "llmSettings")

        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(store.defaultProviderProfile.apiProtocol, .anthropic)
        XCTAssertEqual(store.defaultProviderProfile.baseURL, "https://api.anthropic.com")
        XCTAssertEqual(store.defaultProviderProfile.model, "claude-sonnet-4-5")
        XCTAssertEqual(store.targetLanguage, .japanese)
        XCTAssertFalse(store.automaticallySelectTargetLanguage, "旧记录保留原固定目标语言")
        XCTAssertEqual(store.hotkey, .standard)
        XCTAssertEqual(store.customActions.map(\.name), ["润色"], "旧单槽位键迁成数组首项")
        XCTAssertEqual(store.glossary.map(\.source), ["hotkey"])
        XCTAssertEqual(store.glossary.map(\.translation), ["快捷键"])
        XCTAssertEqual(store.glossary.map(\.target), [.language(.japanese)])
        let persisted = String(decoding: defaults.data(forKey: "llmSettings") ?? Data(), as: UTF8.self)
        XCTAssertTrue(persisted.contains(#""target":"ja""#))
        XCTAssertTrue(persisted.contains(#""customActions""#), "旧 customAction 键迁成 customActions 数组")
        XCTAssertFalse(persisted.contains(#""customAction":""#), "旧键随 blob 重写消失")
        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.glossary.map(\.target), [.language(.japanese)])
        XCTAssertEqual(reloaded.customActions.map(\.name), ["润色"])
    }

    /// 移除个人解释要求后，旧字段（即使类型异常）不能使其他配置丢失；正常保存不再写出它。
    func testLegacyExplanationPreferencesAreIgnoredWithoutLosingSettings() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(store)
        var draft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        draft.model = "saved-legacy-model"
        draft.apiKey = "test-key"
        XCTAssertNil(save(store, draft))
        store.readingTextSize = ReadingTextSize(pointOffset: 2)
        store.glossary = [GlossaryEntry(source: "hotkey", translation: "快捷键")]
        store.addCustomAction()
        store.appearanceMode = .dark // 即时档保存所有当前设置
        let expectedSettings = store.settings
        let data = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        let obsoleteValues: [Any] = ["先给生活例子。", ["unexpected": true]]
        for obsoleteValue in obsoleteValues {
            var legacy = original
            legacy["explainInstructions"] = obsoleteValue
            defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "llmSettings")

            let restored = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
            XCTAssertEqual(restored.settings, expectedSettings, "旧解释要求不能影响服务、语言、术语或动作")
            XCTAssertEqual(restored.readingTextSize, ReadingTextSize(pointOffset: 2))
            XCTAssertEqual(restored.appearanceMode, .dark)

            restored.readingTextSize = ReadingTextSize(pointOffset: -1)
            let rewrittenData = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
            let rewritten = try XCTUnwrap(JSONSerialization.jsonObject(with: rewrittenData) as? [String: Any])
            XCTAssertNil(rewritten["explainInstructions"])
            let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
            XCTAssertEqual(reloaded.settings, expectedSettings)
            XCTAssertEqual(reloaded.readingTextSize, ReadingTextSize(pointOffset: -1))
        }
    }

    func testReadingTextSizePersistsNumericOffsetClampsBoundsAndMigratesLegacyStrings() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(store)

        store.readingTextSize = ReadingTextSize(pointOffset: 4)
        let persistedData = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
        let persistedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: persistedData) as? [String: Any])
        XCTAssertEqual(persistedObject["readingTextSize"] as? Int, 4)

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(reloaded)
        XCTAssertEqual(reloaded.readingTextSize, ReadingTextSize(pointOffset: 4))

        let clampCases: [(Int, Int)] = [(-99, -2), (-2, -2), (0, 0), (8, 8), (99, 8)]
        for (raw, expected) in clampCases {
            var payload = persistedObject
            payload["readingTextSize"] = raw
            defaults.set(try JSONSerialization.data(withJSONObject: payload), forKey: "llmSettings")
            let restored = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
            track(restored)
            XCTAssertEqual(restored.readingTextSize, ReadingTextSize(pointOffset: expected))
        }

        let legacyCases: [(String, Int)] = [("small", -1), ("standard", 0), ("large", 2)]
        for (raw, expected) in legacyCases {
            var payload = persistedObject
            payload["readingTextSize"] = raw
            defaults.set(try JSONSerialization.data(withJSONObject: payload), forKey: "llmSettings")
            let restored = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
            track(restored)
            XCTAssertEqual(restored.readingTextSize, ReadingTextSize(pointOffset: expected))
        }

        XCTAssertThrowsError(try JSONDecoder().decode(ReadingTextSize.self, from: Data(#""invalid-size""#.utf8))) { error in
            guard case DecodingError.dataCorrupted = error else {
                XCTFail("Expected dataCorrupted error, got \(error)")
                return
            }
        }
    }

    /// 写侧格式锁定（工单 #29，工单 #53 起兼容旧键为推导值）：落盘 blob 的键集合与既有格式一致；
    /// 空的自定义动作数组照写（工单 #40 起为普通登记行），API Key 永远不出现（键序本就无序，只锁键集合）。
    func testPersistedBlobKeepsExistingKeySet() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        store.targetLanguage = .english // 即时档同步落盘

        let data = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(
            Set(object.keys),
            ["schemaVersion", "apiProtocol", "baseURL", "model", "providerProfiles", "defaultProviderProfileID", "automaticallySelectTargetLanguage", "targetLanguage", "screenshotTranslationMode", "prefersLocalSystemTranslation", "includeSelectionContext", "excludedBundleIDs", "hotkey", "screenshotHotkey", "inputHotkey", "inputHotkeyEnabled", "readingTextSize", "appearanceMode", "customActions", "glossary"],
            "服务方案进入记录；机密不进记录"
        )
        XCTAssertEqual(object["schemaVersion"] as? Int, SettingsStore.currentSchemaVersion)
        XCTAssertEqual(object["apiProtocol"] as? String, "openai", "兼容旧键由默认方案推导")
        XCTAssertEqual(object["targetLanguage"] as? String, "en")
        XCTAssertEqual(object["screenshotTranslationMode"] as? String, "localRecognition")
        XCTAssertEqual(object["prefersLocalSystemTranslation"] as? Bool, true)
        XCTAssertEqual(object["automaticallySelectTargetLanguage"] as? Bool, true)
    }

    func testOnProvidersDidChangeFiresOnSaveAndDelete() {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var changes = 0
        store.onProvidersDidChange = { changes += 1 }

        let profile = ProviderProfile(
            name: "测试方案",
            apiProtocol: .openAI,
            baseURL: "https://api.example.com/v1",
            model: "gpt-4o-mini"
        )
        let draft = ProviderProfileDraft(copying: profile, id: profile.id, name: profile.name, apiKey: "sk-change-test")
        XCTAssertNil(store.saveProviderDraft(draft))
        XCTAssertEqual(changes, 1)

        XCTAssertTrue(store.deleteProvider(draft.id))
        XCTAssertEqual(changes, 2)
    }
}
