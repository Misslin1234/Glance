import os
import Security
import XCTest
@testable import Glance

@MainActor
final class SettingsStoreProviderTests: SettingsStoreTestCase {
    func testProviderDraftSaveSwitchAndDeleteKeepsIndependentKeys() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        let originalID = try XCTUnwrap(store.defaultProviderProfileID)
        var defaultDraft = try XCTUnwrap(store.draft(for: originalID))
        defaultDraft.apiKey = "sk-default"
        XCTAssertNil(save(store, defaultDraft))

        var draft = store.newProviderDraft()
        XCTAssertEqual(draft.apiKey, "sk-default", "新增复制当前方案密钥")
        draft.name = "Claude"
        draft.apiProtocol = .anthropic
        draft.baseURL = "https://api.anthropic.com"
        draft.model = "claude-test"
        draft.apiKey = "sk-claude"
        XCTAssertNil(save(store, draft))
        XCTAssertEqual(store.providerProfiles.count, 2)
        XCTAssertEqual(store.settings(for: draft.id).apiKey, "sk-claude")
        XCTAssertEqual(store.settings.providerProfileID, originalID, "保存不偷改默认")

        XCTAssertTrue(store.setDefaultProvider(draft.id))
        XCTAssertEqual(store.settings.model, "claude-test")
        XCTAssertEqual(store.settings.apiKey, "sk-claude")
        XCTAssertFalse(store.deleteProvider(draft.id), "默认方案必须先切走")
        XCTAssertTrue(store.setDefaultProvider(originalID))
        XCTAssertTrue(store.deleteProvider(draft.id))
        XCTAssertNil(store.draft(for: draft.id))
    }

    func testAnthropicOutputCapacityPersistsCopiesAndReachesEveryRequestSnapshot() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var draft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        draft.apiProtocol = .anthropic
        draft.apiKey = "test-capacity-key"
        draft.anthropicMaxOutputTokensText = " 131072\n"
        XCTAssertEqual(store.settings(for: draft).anthropicMaxOutputTokens, 131_072, "测试消费当前草稿")
        XCTAssertNil(store.settings.anthropicMaxOutputTokens, "未保存容量不能污染翻译")
        XCTAssertNil(save(store, draft))
        let snapshot = store.settings
        XCTAssertEqual(snapshot.anthropicMaxOutputTokens, 131_072)
        guard case .ready(let strictSnapshot) = store.strictSettings(for: draft.id) else {
            return XCTFail("完整服务应可用于追问")
        }
        XCTAssertEqual(strictSnapshot.anthropicMaxOutputTokens, 131_072)
        XCTAssertEqual(store.newProviderDraft(copying: draft.id).anthropicMaxOutputTokens, 131_072)

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.defaultProviderProfile.anthropicMaxOutputTokens, 131_072)
        XCTAssertEqual(reloaded.draft(for: draft.id)?.anthropicMaxOutputTokensText, "131072")

        draft.anthropicMaxOutputTokensText = " \n"
        XCTAssertNil(save(store, draft))
        XCTAssertNil(store.settings.anthropicMaxOutputTokens, "清空重新启用自动发现")
        XCTAssertEqual(snapshot.anthropicMaxOutputTokens, 131_072, "已发请求快照不随保存变更")
        let automatic = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertNil(automatic.defaultProviderProfile.anthropicMaxOutputTokens)
    }

    func testLegacyProviderWithoutOutputCapacityLoadsInAutomaticMode() throws {
        let id = UUID()
        let profile: [String: Any] = [
            "id": id.uuidString, "name": "已有服务", "apiProtocol": "anthropic",
            "baseURL": "https://api.example.com", "model": "existing-model",
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: [
            "providerProfiles": [profile], "defaultProviderProfileID": id.uuidString,
        ]), forKey: "llmSettings")
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(store)
        XCTAssertEqual(store.defaultProviderProfile.id, id)
        XCTAssertEqual(store.defaultProviderProfile.model, "existing-model")
        XCTAssertNil(store.defaultProviderProfile.anthropicMaxOutputTokens)
        XCTAssertEqual(store.draft(for: id)?.anthropicMaxOutputTokensText, "")
    }

    func testInvalidAnthropicCapacityRejectsBeforeAnySavedMutation() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var draft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        draft.apiProtocol = .anthropic
        draft.apiKey = "saved-capacity-key"
        draft.anthropicMaxOutputTokensText = "65536"
        XCTAssertNil(save(store, draft))
        let saved = try XCTUnwrap(store.draft(for: draft.id))
        let persisted = defaults.data(forKey: "llmSettings")
        for invalid in ["0", "-1", "1.5", "abc", "+2", "1e5", String(repeating: "9", count: 80)] {
            draft.anthropicMaxOutputTokensText = invalid
            draft.apiKey = "unsaved-key"
            XCTAssertFalse(draft.isComplete, invalid)
            XCTAssertEqual(store.saveProviderDraft(draft), .invalidAnthropicMaxOutputTokens, invalid)
            XCTAssertEqual(store.draft(for: draft.id), saved, invalid)
            XCTAssertEqual(defaults.data(forKey: "llmSettings"), persisted, invalid)
            XCTAssertEqual(store.settings.apiKey, "saved-capacity-key", invalid)
        }
    }

    func testIncompleteProviderDraftIsSavedButNeverUsableOrDefault() {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var draft = store.newProviderDraft()
        draft.name = "草稿"
        draft.apiKey = ""
        XCTAssertNil(save(store, draft))
        XCTAssertFalse(store.usableProviderProfiles.contains(where: { $0.id == draft.id }))
        XCTAssertFalse(store.setDefaultProvider(draft.id))
        XCTAssertNotEqual(store.settings(for: draft.id).providerProfileID, draft.id, "请求回退有效默认方案")
    }

    func testSaveThenSetDefaultImmediatelyReloadsCompleteProviderSnapshot() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var initial = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        initial.apiKey = "sk-original"
        XCTAssertNil(save(store, initial))

        var draft = store.newProviderDraft()
        draft.name = "  工作  "
        draft.apiProtocol = .anthropic
        draft.baseURL = "https://api.unit.test"
        draft.model = "work-model"
        draft.apiKey = "sk-work"
        profileAccountsToClean.append("provider.\(draft.id.uuidString.lowercased()).apiKey")
        XCTAssertNil(store.saveProviderDraft(draft))
        XCTAssertTrue(store.setDefaultProvider(draft.id))

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.defaultProviderProfileID, draft.id)
        XCTAssertEqual(reloaded.settings.providerProfileName, "工作")
        XCTAssertEqual(reloaded.settings.apiProtocol, .anthropic)
        XCTAssertEqual(reloaded.settings.baseURL, "https://api.unit.test")
        XCTAssertEqual(reloaded.settings.model, "work-model")
        XCTAssertEqual(reloaded.settings.apiKey, "sk-work")
        XCTAssertEqual(reloaded.apiKey(for: initial.id), "sk-original")
        XCTAssertEqual(keychain.read(keychainService, "apiKey"), "sk-work")
        let data = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "work-model", "降级读取的旧键同步到新默认")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("sk-work"))
    }

    func testSaveAndSetDefaultEachPublishOneFinalSettingsRecord() throws {
        let recordingDefaults = try XCTUnwrap(ProviderRecordingDefaults(suiteName: suiteName))
        let store = SettingsStore(defaults: recordingDefaults, keychainService: keychainService, keychain: keychain)
        let originalDefaultID = store.defaultProviderProfileID
        var draft = store.newProviderDraft()
        draft.name = "工作"
        draft.model = "work-model"
        draft.apiKey = "sk-work"
        profileAccountsToClean.append("provider.\(draft.id.uuidString.lowercased()).apiKey")
        XCTAssertNil(store.saveProviderDraft(draft))
        XCTAssertTrue(store.setDefaultProvider(draft.id))

        let records = recordingDefaults.records
        XCTAssertEqual(records.count, 2, "普通保存与设为默认分别发布一条完整最终记录")
        let savedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: records[0]) as? [String: Any])
        XCTAssertEqual(savedObject["defaultProviderProfileID"] as? String, originalDefaultID?.uuidString)
        let defaultObject = try XCTUnwrap(JSONSerialization.jsonObject(with: records[1]) as? [String: Any])
        XCTAssertEqual(defaultObject["defaultProviderProfileID"] as? String, draft.id.uuidString)
        XCTAssertEqual(defaultObject["model"] as? String, "work-model")
    }

    func testRejectedSavePreservesExistingProviderAndPersistedSnapshot() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var initial = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        initial.apiKey = "sk-original"
        XCTAssertNil(save(store, initial))
        var saved = store.newProviderDraft()
        saved.name = "工作"
        saved.model = "saved-model"
        saved.apiKey = "sk-saved"
        XCTAssertNil(save(store, saved))
        let originalRecord = defaults.data(forKey: "llmSettings")

        var duplicate = saved
        duplicate.name = "  默认  "
        duplicate.model = "unsaved-model"
        duplicate.apiKey = "sk-unsaved"
        var incompleteDefault = initial
        incompleteDefault.apiKey = " \n"
        var unnamed = saved
        unnamed.name = " \n"
        let rejected: [(ProviderProfileDraft, SettingsStore.ProviderSaveError)] = [
            (duplicate, .duplicateName),
            (incompleteDefault, .incompleteDefault),
            (unnamed, .emptyName),
        ]
        for (draft, error) in rejected {
            XCTAssertEqual(store.saveProviderDraft(draft), error)
            XCTAssertEqual(store.draft(for: saved.id), saved)
            XCTAssertEqual(store.draft(for: initial.id), initial)
            XCTAssertEqual(store.defaultProviderProfileID, initial.id)
            XCTAssertEqual(defaults.data(forKey: "llmSettings"), originalRecord)
            let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
            XCTAssertEqual(reloaded.draft(for: saved.id), saved)
            XCTAssertEqual(reloaded.settings.apiKey, "sk-original")
            XCTAssertEqual(keychain.read(keychainService, "apiKey"), "sk-original")
        }
    }

    func testOrdinarySaveKeepsDefaultAndPublishesOneRecordWhileDefaultMustRemainComplete() throws {
        let recordingDefaults = try XCTUnwrap(ProviderRecordingDefaults(suiteName: suiteName))
        let store = SettingsStore(defaults: recordingDefaults, keychainService: keychainService, keychain: keychain)
        var initial = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        initial.apiKey = "sk-original"
        XCTAssertNil(save(store, initial))
        var incomplete = store.newProviderDraft()
        incomplete.name = "草稿"
        incomplete.apiKey = ""
        XCTAssertNil(save(store, incomplete))
        XCTAssertEqual(recordingDefaults.records.count, 2, "两次普通保存各发布一条最终记录")
        XCTAssertEqual(store.defaultProviderProfileID, initial.id)
        let reloaded = SettingsStore(defaults: recordingDefaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.draft(for: incomplete.id), incomplete)
        XCTAssertFalse(store.setDefaultProvider(incomplete.id))

        initial.apiKey = ""
        XCTAssertEqual(save(store, initial), .incompleteDefault)
        XCTAssertEqual(store.settings.apiKey, "sk-original")
        XCTAssertEqual(recordingDefaults.records.count, 2, "被拒绝的保存不发布记录")
    }

    func testSwitchingSavedDefaultPublishesOneFinalRecordAndPreservesIndependentKeys() throws {
        let recordingDefaults = try XCTUnwrap(ProviderRecordingDefaults(suiteName: suiteName))
        let store = SettingsStore(defaults: recordingDefaults, keychainService: keychainService, keychain: keychain)
        var initial = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        initial.apiKey = "sk-original"
        XCTAssertNil(save(store, initial))
        var other = store.newProviderDraft()
        other.name = "工作"
        other.model = "work-model"
        other.apiKey = "sk-work"
        XCTAssertNil(save(store, other))
        XCTAssertTrue(store.setDefaultProvider(other.id))
        XCTAssertEqual(recordingDefaults.records.count, 3, "两次保存加一次默认切换")
        let reloaded = SettingsStore(defaults: recordingDefaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(reloaded.defaultProviderProfileID, other.id)
        XCTAssertEqual(reloaded.settings.model, "work-model")
        XCTAssertEqual(reloaded.settings.apiKey, "sk-work")
        XCTAssertEqual(reloaded.apiKey(for: initial.id), "sk-original")
        XCTAssertEqual(keychain.read(keychainService, "apiKey"), "sk-work")
    }

    func testProviderNamesMustBeNonemptyAndUnique() {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var draft = store.newProviderDraft()
        draft.name = "   "
        XCTAssertEqual(save(store, draft), .emptyName)
        draft.name = "默认"
        XCTAssertEqual(save(store, draft), .duplicateName)
    }

    func testNonSecretSettingsSurviveRestart() throws {
        let first = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var draft = try XCTUnwrap(first.draft(for: first.defaultProviderProfile.id))
        draft.apiProtocol = .anthropic
        draft.baseURL = "https://api.unit.test"
        draft.model = "my-model"
        draft.apiKey = "sk-restart"
        XCTAssertNil(save(first, draft))
        first.translationTargetMode = .japanese
        XCTAssertTrue(
            String(decoding: defaults.data(forKey: "llmSettings") ?? Data(), as: UTF8.self).contains("api.unit.test")
        )

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(reloaded)
        XCTAssertEqual(reloaded.defaultProviderProfile.apiProtocol, .anthropic)
        XCTAssertEqual(reloaded.defaultProviderProfile.baseURL, "https://api.unit.test")
        XCTAssertEqual(reloaded.defaultProviderProfile.model, "my-model")
        XCTAssertEqual(reloaded.targetLanguage, .japanese)
        XCTAssertFalse(reloaded.automaticallySelectTargetLanguage)
    }

    func testAPIKeyStoredOnlyInKeychain() throws {
        let first = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var draft = try XCTUnwrap(first.draft(for: first.defaultProviderProfile.id))
        draft.model = "has-a-record"
        draft.apiKey = "sk-top-secret"
        XCTAssertNil(save(first, draft))
        XCTAssertEqual(keychain.read(keychainService, "apiKey"), "sk-top-secret", "保存即写（显式提交边界，不等防抖）")

        let persisted = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
        let persistedText = String(decoding: persisted, as: UTF8.self)
        XCTAssertFalse(persistedText.contains("sk-top-secret"), "API Key 不得明文进入 UserDefaults")

        let reloaded = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(reloaded)
        XCTAssertEqual(reloaded.apiKey(for: reloaded.defaultProviderProfile.id), "sk-top-secret")
    }

    func testEmptyAPIKeyRemovesFromKeychain() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var draft = store.newProviderDraft()
        draft.name = "临时"
        draft.apiKey = "sk-temp"
        XCTAssertNil(save(store, draft))
        XCTAssertEqual(
            keychain.read(keychainService, "provider.\(draft.id.uuidString.lowercased()).apiKey"),
            "sk-temp"
        )

        draft.apiKey = ""
        XCTAssertNil(save(store, draft))
        XCTAssertNil(
            keychain.read(keychainService, "provider.\(draft.id.uuidString.lowercased()).apiKey"),
            "空串即删除 per-profile account"
        )
    }

    func testUpgradeMigrationFromLegacyScalarsAndAccount() throws {
        let legacy = #"{"apiProtocol":"anthropic","baseURL":"https://api.anthropic.com","model":"claude-sonnet-4-5"}"#
        defaults.set(Data(legacy.utf8), forKey: "llmSettings")
        _ = keychain.write("sk-legacy", keychainService, "apiKey")

        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(store)
        let profile = store.defaultProviderProfile
        XCTAssertEqual(profile.name, "默认")
        XCTAssertEqual(profile.apiProtocol, .anthropic, "旧 apiProtocol 迁入方案")
        XCTAssertEqual(profile.baseURL, "https://api.anthropic.com", "旧 baseURL 迁入方案")
        XCTAssertEqual(profile.model, "claude-sonnet-4-5", "旧 model 迁入方案")
        XCTAssertEqual(store.apiKey(for: profile.id), "sk-legacy", "旧 account 密钥迁入方案")
        XCTAssertEqual(
            keychain.read(keychainService, "provider.\(profile.id.uuidString.lowercased()).apiKey"),
            "sk-legacy",
            "per-profile account 已建立"
        )
        XCTAssertEqual(store.settings.apiKey, "sk-legacy")

        let persisted = String(decoding: defaults.data(forKey: "llmSettings") ?? Data(), as: UTF8.self)
        XCTAssertTrue(persisted.contains(#""providerProfiles""#), "迁移即时落盘，重启不重复迁移")
    }

    func testDowngradeCompatDerivesLegacyKeysAndSyncsLegacyAccount() throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var draft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        draft.name = "工作"
        draft.apiProtocol = .anthropic
        draft.baseURL = "https://api.anthropic.com"
        draft.model = "claude-test"
        draft.apiKey = "sk-downgrade"
        XCTAssertNil(save(store, draft))

        let data = try XCTUnwrap(defaults.data(forKey: "llmSettings"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["apiProtocol"] as? String, "anthropic", "旧键由默认方案推导")
        XCTAssertEqual(object["baseURL"] as? String, "https://api.anthropic.com")
        XCTAssertEqual(object["model"] as? String, "claude-test")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("sk-downgrade"), "密钥永不进 blob")
        XCTAssertEqual(
            keychain.read(keychainService, "apiKey"),
            "sk-downgrade",
            "旧 account 同步为默认方案密钥"
        )
    }

    func testPartialRecordFallsBackPerField() {
        defaults.set(Data(#"{"model":"legacy-model"}"#.utf8), forKey: "llmSettings")

        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(store.defaultProviderProfile.model, "legacy-model")
        XCTAssertEqual(store.defaultProviderProfile.baseURL, APIProtocol.openAI.defaultBaseURL)
        XCTAssertEqual(store.defaultProviderProfile.apiProtocol, .openAI)
        XCTAssertEqual(store.glossary, [])
        XCTAssertEqual(store.customActions, [])
        XCTAssertEqual(store.appearanceMode, .system, "旧版记录缺少外观字段时仍跟随系统")
        XCTAssertEqual(store.screenshotTranslationMode, .localRecognition, "缺少截图翻译方式键的旧记录默认启用本地识字")
        XCTAssertFalse(store.automaticallySelectTargetLanguage, "任何旧版记录缺少新字段时都按固定目标迁移")
    }

    func testCorruptRecordFieldIsolatesFailureAndPreservesValidSettings() throws {
        defaults.set(Data(#"{"targetLanguage":123,"inputHotkeyEnabled":false,"model":"legacy-model"}"#.utf8), forKey: "llmSettings")

        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(store)
        XCTAssertEqual(store.targetLanguage, .simplifiedChinese, "损坏字段自身回退默认值")
        XCTAssertFalse(store.inputHotkeyEnabled, "同记录中的合法布尔设置必须保留")
        XCTAssertEqual(store.defaultProviderProfile.model, "legacy-model", "兼容旧键中的合法模型配置必须保留")

        let validProfileID = UUID()
        let validActionID = UUID()
        let validGlossaryID = UUID()
        let mixedBlob: [String: Any] = [
            "providerProfiles": [
                [
                    "id": validProfileID.uuidString,
                    "name": "保留方案",
                    "apiProtocol": "anthropic",
                    "baseURL": "https://api.anthropic.com",
                    "model": "claude-sonnet-4-5",
                ],
                ["id": "not-a-uuid", "name": 999],
            ],
            "defaultProviderProfileID": validProfileID.uuidString,
            "appearanceMode": "dark",
            "readingTextSize": "invalid-size",
            "customActions": [
                ["id": validActionID.uuidString, "name": "保留动作", "prompt": "Explain simply."],
                ["id": 42],
            ],
            "glossary": [
                ["id": validGlossaryID.uuidString, "source": "hotkey", "translation": "快捷键", "target": "zh-Hans"],
                "corrupt-entry",
            ],
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: mixedBlob), forKey: "llmSettings")

        let isolated = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(isolated)
        XCTAssertEqual(isolated.providerProfiles.map(\.id), [validProfileID])
        XCTAssertEqual(isolated.providerProfiles.map(\.name), ["保留方案"])
        XCTAssertEqual(isolated.appearanceMode, .dark)
        XCTAssertEqual(isolated.readingTextSize, .standard, "损坏枚举回退默认值而不影响兄弟字段")
        XCTAssertEqual(isolated.customActions.map(\.name), ["保留动作"])
        XCTAssertEqual(isolated.glossary.map(\.source), ["hotkey"])
    }

    func testCorruptDefaultProfilePromotionDoesNotLeakLegacyKeyCrossOrigin() throws {
        let corruptDefaultID = UUID()
        let incompleteID = UUID()
        let usableID = UUID()
        let secondaryID = UUID()
        for id in [corruptDefaultID, incompleteID, usableID, secondaryID] {
            profileAccountsToClean.append("provider.\(id.uuidString.lowercased()).apiKey")
        }

        let corruptAccount = "provider.\(corruptDefaultID.uuidString.lowercased()).apiKey"
        let usableAccount = "provider.\(usableID.uuidString.lowercased()).apiKey"
        _ = keychain.write("sk-corrupt-orphan", keychainService, corruptAccount)
        _ = keychain.write("sk-usable", keychainService, usableAccount)
        _ = keychain.write("sk-secret-A", keychainService, "apiKey")
        let promotionBlob: [String: Any] = [
            "defaultProviderProfileID": corruptDefaultID.uuidString,
            "apiProtocol": "openai",
            "baseURL": "https://api.openai.com/v1",
            "model": "gpt-4o",
            "providerProfiles": [
                [
                    "id": corruptDefaultID.uuidString,
                    "name": 999,
                    "baseURL": "https://api.openai.com/v1",
                ],
                [
                    "id": incompleteID.uuidString,
                    "name": "IncompleteDraft",
                    "apiProtocol": "openai",
                    "baseURL": "https://draft.example/v1",
                    "model": "",
                ],
                [
                    "id": usableID.uuidString,
                    "name": "UsableBackup",
                    "apiProtocol": "anthropic",
                    "baseURL": "https://api.anthropic.com",
                    "model": "claude-sonnet-4-5",
                ],
            ],
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: promotionBlob), forKey: "llmSettings")

        let promoted = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(promoted)
        XCTAssertEqual(promoted.defaultProviderProfileID, usableID, "默认方案损坏时优先提升首个完整可用的幸存方案")
        XCTAssertEqual(promoted.defaultProviderProfile.id, usableID)
        XCTAssertEqual(promoted.apiKey(for: incompleteID), "")
        XCTAssertEqual(promoted.apiKey(for: usableID), "sk-usable")
        XCTAssertNil(keychain.read(keychainService, corruptAccount), "应清理已丢弃损坏默认方案的孤儿密钥")
        XCTAssertEqual(keychain.read(keychainService, "apiKey"), "sk-usable")

        _ = keychain.write("sk-corrupt-orphan-2", keychainService, corruptAccount)
        _ = keychain.write("sk-secret-A", keychainService, "apiKey")
        let blob: [String: Any] = [
            "defaultProviderProfileID": corruptDefaultID.uuidString,
            "apiProtocol": "openai",
            "baseURL": "https://api.openai.com/v1",
            "model": "gpt-4o",
            "providerProfiles": [
                [
                    "id": corruptDefaultID.uuidString,
                    "name": 999,
                    "baseURL": "https://api.openai.com/v1",
                ],
                [
                    "id": secondaryID.uuidString,
                    "name": "Other",
                    "apiProtocol": "openai",
                    "baseURL": "https://other.example/v1",
                    "model": "other-model",
                ],
            ],
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: blob), forKey: "llmSettings")

        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(store)
        XCTAssertEqual(store.defaultProviderProfile.id, secondaryID)
        XCTAssertEqual(store.apiKey(for: secondaryID), "", "损坏默认方案被丢弃而提升跨源方案时不得复制旧默认密钥")
        XCTAssertNil(keychain.read(keychainService, corruptAccount))
        XCTAssertNil(
            keychain.read(keychainService, "provider.\(secondaryID.uuidString.lowercased()).apiKey")
        )
        XCTAssertNil(keychain.read(keychainService, "apiKey"))

        let matchingID = UUID()
        profileAccountsToClean.append("provider.\(matchingID.uuidString.lowercased()).apiKey")
        _ = keychain.write("sk-same-origin", keychainService, "apiKey")
        defaults.set(try JSONSerialization.data(withJSONObject: [
            "defaultProviderProfileID": matchingID.uuidString,
            "baseURL": "https://api.openai.com:443/chat/completions",
            "providerProfiles": [[
                "id": matchingID.uuidString,
                "name": "SameOrigin",
                "apiProtocol": "openai",
                "baseURL": "https://api.openai.com/v1",
                "model": "gpt-4o",
            ]],
        ]), forKey: "llmSettings")
        let backfilled = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(backfilled)
        XCTAssertEqual(backfilled.apiKey(for: matchingID), "sk-same-origin")
    }

    func testBoundaryWhitespaceTrimsSavedProfilesSnapshotsAndProtocolRequests() async throws {
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        var unsaved = store.newProviderDraft()
        unsaved.name = "  测试草稿 \n"
        unsaved.baseURL = "  https://api.unit.test/v1 \n"
        unsaved.model = "  gpt-4o-mini \n"
        unsaved.apiKey = "  sk-draft-key \n"
        XCTAssertEqual(unsaved.baseURL, "  https://api.unit.test/v1 \n", "输入期间保留草稿原始空白")
        XCTAssertEqual(unsaved.model, "  gpt-4o-mini \n")
        XCTAssertEqual(unsaved.apiKey, "  sk-draft-key \n")

        let draftSnapshot = store.settings(for: unsaved)
        XCTAssertEqual(draftSnapshot.providerProfileName, "测试草稿")
        XCTAssertEqual(draftSnapshot.baseURL, "https://api.unit.test/v1")
        XCTAssertEqual(draftSnapshot.model, "gpt-4o-mini")
        XCTAssertEqual(draftSnapshot.apiKey, "sk-draft-key")

        XCTAssertNil(save(store, unsaved))
        XCTAssertTrue(store.setDefaultProvider(unsaved.id))
        let savedProfile = try XCTUnwrap(store.providerProfiles.first { $0.id == unsaved.id })
        XCTAssertEqual(savedProfile.name, "测试草稿")
        XCTAssertEqual(savedProfile.baseURL, "https://api.unit.test/v1")
        XCTAssertEqual(savedProfile.model, "gpt-4o-mini")
        XCTAssertEqual(store.apiKey(for: unsaved.id), "sk-draft-key")

        let savedSnapshot = store.settings(for: unsaved.id)
        XCTAssertEqual(savedSnapshot.baseURL, "https://api.unit.test/v1")
        XCTAssertEqual(savedSnapshot.model, "gpt-4o-mini")
        XCTAssertEqual(savedSnapshot.apiKey, "sk-draft-key")

        guard case .ready(let strictSnapshot) = store.strictSettings(for: unsaved.id) else {
            return XCTFail("已保存完整方案应通过严格读取")
        }
        XCTAssertEqual(strictSnapshot.providerProfileName, "测试草稿")
        XCTAssertEqual(strictSnapshot.baseURL, "https://api.unit.test/v1")
        XCTAssertEqual(strictSnapshot.model, "gpt-4o-mini")
        XCTAssertEqual(strictSnapshot.apiKey, "sk-draft-key")

        var padded = LLMSettings(anthropicMaxOutputTokens: 4096)
        padded.baseURL = "  https://api.unit.test \n"
        padded.model = "  model-trimmed \n"
        padded.apiKey = "  sk-header-trimmed \n"

        let openAIReq = try OpenAIStreamClient.makeRequest(settings: padded, system: "sys", user: "hi")
        XCTAssertEqual(openAIReq.url?.absoluteString, "https://api.unit.test/chat/completions")
        XCTAssertEqual(openAIReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-header-trimmed")
        let openAIBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(openAIReq.httpBody)) as? [String: Any])
        XCTAssertEqual(openAIBody["model"] as? String, "model-trimmed")

        let anthropicReq = try AnthropicStreamClient.makeRequest(settings: padded, system: "sys", user: "hi")
        XCTAssertEqual(anthropicReq.url?.absoluteString, "https://api.unit.test/v1/messages")
        XCTAssertEqual(anthropicReq.value(forHTTPHeaderField: "x-api-key"), "sk-header-trimmed")
        let anthropicBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(anthropicReq.httpBody)) as? [String: Any])
        XCTAssertEqual(anthropicBody["model"] as? String, "model-trimmed")

        var blankKey = padded
        blankKey.apiKey = "  \n\t "
        XCTAssertThrowsError(try OpenAIStreamClient.makeRequest(settings: blankKey, system: "sys", user: "hi")) { error in
            XCTAssertEqual((error as? LLMError)?.code, .missingAPIKey)
        }
        XCTAssertThrowsError(try AnthropicStreamClient.makeRequest(settings: blankKey, system: "sys", user: "hi")) { error in
            XCTAssertEqual((error as? LLMError)?.code, .missingAPIKey)
        }

        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200, chunks: [Data(#"{"max_tokens":64000}"#.utf8)]))
        var paddedAuto = LLMSettings(anthropicMaxOutputTokens: nil)
        paddedAuto.apiProtocol = .anthropic
        paddedAuto.baseURL = "  https://api.unit.test \n"
        paddedAuto.model = "  claude-sonnet-4-5 \n"
        paddedAuto.apiKey = "  sk-capacity-trimmed \n"
        let capacitySession = URLProtocolStub.makeSession()
        defer { capacitySession.invalidateAndCancel() }
        let capacity = AnthropicOutputCapacity()
        _ = try await capacity.resolveImmediately(settings: paddedAuto, session: capacitySession)
        await capacity.awaitPendingRefreshes()
        let resolvedTokens = try await capacity.resolveImmediately(settings: paddedAuto, session: capacitySession)
        XCTAssertEqual(resolvedTokens, 64_000)
        XCTAssertEqual(recorder.all.first?.url?.absoluteString, "https://api.unit.test/v1/models/claude-sonnet-4-5")
        XCTAssertEqual(recorder.all.first?.value(forHTTPHeaderField: "x-api-key"), "sk-capacity-trimmed")
    }

    func testCorruptOrMissingSettingsRecordDoesNotBindLegacyKeyToDefaultProvider() throws {
        let keychain = KeychainStorage.inMemory(initial: ["\(keychainService):apiKey": "sk-third-party-secret"])
        let corruptRaw = Data("{corrupt-json".utf8)
        defaults.set(corruptRaw, forKey: "llmSettings")

        let recovered = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(recovered.defaultProviderProfile.baseURL, APIProtocol.openAI.defaultBaseURL)
        XCTAssertEqual(recovered.settings.apiKey, "", "损坏设置重置为默认服务时不得跨源绑定旧钥匙串密钥")
        XCTAssertEqual(defaults.data(forKey: SettingsStore.corruptRecordBackupKey), corruptRaw, "覆盖前备份原始损坏字节")

        let freshDefaults = try XCTUnwrap(UserDefaults(suiteName: "\(suiteName).fresh"))
        defer { freshDefaults.removePersistentDomain(forName: "\(suiteName).fresh") }
        let freshStore = SettingsStore(defaults: freshDefaults, keychainService: keychainService, keychain: keychain)
        XCTAssertEqual(freshStore.settings.apiKey, "", "缺失设置记录时不得把残留旧密钥绑定到默认服务")
    }

    func testKeychainWriteFailureRejectsSaveWithoutMutatingPersistedState() throws {
        let failingKeychain = KeychainStorage(
            read: { _, _ in nil },
            write: { _, _, _ in errSecAuthFailed }
        )
        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: failingKeychain)
        var draft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        draft.baseURL = "https://api.unit.test"
        draft.model = "unit-model"
        draft.apiKey = "sk-unsaved"
        let persistedBefore = defaults.data(forKey: "llmSettings")

        let error = store.saveProviderDraft(draft)
        XCTAssertEqual(error, .keychainWriteFailed(errSecAuthFailed))
        XCTAssertEqual(store.settings.apiKey, "")
        XCTAssertEqual(store.defaultProviderProfile.baseURL, APIProtocol.openAI.defaultBaseURL)
        XCTAssertEqual(defaults.data(forKey: "llmSettings"), persistedBefore)
    }

    func testDeleteProviderPublishesSingleRecord() throws {
        let recordingDefaults = try XCTUnwrap(ProviderRecordingDefaults(suiteName: suiteName))
        let store = SettingsStore(defaults: recordingDefaults, keychainService: keychainService, keychain: .inMemory())
        var initial = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        initial.apiKey = "sk-default"
        XCTAssertNil(store.saveProviderDraft(initial))
        var extra = store.newProviderDraft()
        extra.name = "备用"
        extra.apiKey = "sk-extra"
        XCTAssertNil(store.saveProviderDraft(extra))
        let countBeforeDelete = recordingDefaults.records.count

        XCTAssertTrue(store.deleteProvider(extra.id))
        XCTAssertEqual(recordingDefaults.records.count, countBeforeDelete + 1, "删除方案应只落盘一次")
    }

    func testProviderOriginRejectsInvalidStringsAndBackfillRequiresExplicitLegacyBaseURL() throws {
        XCTAssertFalse(ProviderOrigin.sharesOrigin("", ""))
        XCTAssertFalse(ProviderOrigin.sharesOrigin("not-a-url", "not-a-url"))
        XCTAssertTrue(ProviderOrigin.sharesOrigin("https://API.OpenAI.com:443/v1", "https://api.openai.com/chat"))

        let existingID = UUID()
        profileAccountsToClean.append("provider.\(existingID.uuidString.lowercased()).apiKey")
        _ = keychain.write("sk-orphan-legacy", keychainService, "apiKey")
        defaults.set(try JSONSerialization.data(withJSONObject: [
            "defaultProviderProfileID": existingID.uuidString,
            "providerProfiles": [[
                "id": existingID.uuidString,
                "name": "OpenAI",
                "apiProtocol": "openai",
                "baseURL": APIProtocol.openAI.defaultBaseURL,
                "model": "gpt-4o",
            ]],
        ]), forKey: "llmSettings")

        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(store)
        XCTAssertEqual(store.apiKey(for: existingID), "", "旧记录未显式携带 baseURL 时不得凭默认值回填旧密钥")
    }

    func testKeychainReadFailureDoesNotDeleteSecretOrRerouteDefaultProvider() throws {
        struct MockState: Sendable {
            var locked = true
            var secrets: [String: String]
            var writes: [(String, String)] = []
        }
        let primaryID = UUID()
        let secondaryID = UUID()
        let state = OSAllocatedUnfairLock(initialState: MockState(secrets: [
            "provider.\(primaryID.uuidString.lowercased()).apiKey": "sk-primary",
            "provider.\(secondaryID.uuidString.lowercased()).apiKey": "sk-secondary",
        ]))
        let controllableKeychain = KeychainStorage(
            readResult: { _, account in
                state.withLock { s in
                    if s.locked { return .failed(errSecAuthFailed) }
                    return s.secrets[account].map(KeychainReadResult.found) ?? .notFound
                }
            },
            write: { value, _, account in
                state.withLock { s in
                    s.writes.append((account, value))
                    s.secrets[account] = value.isEmpty ? nil : value
                }
                return errSecSuccess
            }
        )
        let blob: [String: Any] = [
            "defaultProviderProfileID": secondaryID.uuidString,
            "providerProfiles": [
                ["id": primaryID.uuidString, "name": "Primary", "apiProtocol": "openai", "baseURL": "https://primary.example/v1", "model": "m1"],
                ["id": secondaryID.uuidString, "name": "Secondary", "apiProtocol": "openai", "baseURL": "https://secondary.example/v1", "model": "m2"],
            ],
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: blob), forKey: "llmSettings")

        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: controllableKeychain)
        track(store)

        // 1. 默认方案密钥不可读时，绝不能静默切换到 providerProfiles[0]（Primary）
        XCTAssertEqual(store.defaultProviderProfile.id, secondaryID)
        XCTAssertEqual(store.settings.providerProfileID, secondaryID)
        XCTAssertEqual(store.settings.baseURL, "https://secondary.example/v1")
        XCTAssertEqual(store.settings.apiKey, "")
        XCTAssertEqual(store.strictSettings(for: nil), .connectionIncomplete)

        // 2. Keychain 读取失败期间编辑非默认方案元数据，不得以空字符串覆盖删除其真实 Key
        var editedPrimary = try XCTUnwrap(store.draft(for: primaryID))
        XCTAssertEqual(editedPrimary.apiKey, "")
        editedPrimary.model = "m1-updated"
        XCTAssertNil(store.saveProviderDraft(editedPrimary))
        XCTAssertEqual(state.withLock { $0.secrets["provider.\(primaryID.uuidString.lowercased()).apiKey"] }, "sk-primary")
        XCTAssertTrue(state.withLock { $0.writes.isEmpty }, "未读取成功的 Keychain 项不得被空串写入删除")

        // 3. Keychain 解锁后自动重试恢复读取，无需重启 App
        state.withLock { $0.locked = false }
        XCTAssertEqual(store.apiKey(for: secondaryID), "sk-secondary")
        XCTAssertEqual(store.apiKey(for: primaryID), "sk-primary")
        XCTAssertEqual(store.settings.apiKey, "sk-secondary")
    }

    func testBaseURLValidationAllowsLocalAndLANHTTPWhileBlockingPublicHTTPAndRedirects() throws {
        for allowed in [
            "https://api.openai.com/v1",
            "http://localhost:11434/v1",
            "http://127.0.0.1:1234/v1",
            "http://192.168.1.50:8000/v1",
            "http://10.0.0.8:8000/v1",
            "http://172.16.4.2:8000/v1",
            "http://gpu-box.local:8000/v1",
            "http://[::1]:11434/v1",
        ] {
            XCTAssertNoThrow(try SSETransport.endpoint(baseURL: allowed, path: "/v1/chat/completions"), allowed)
        }

        for rejectedPublicHTTP in [
            "http://api.openai.com/v1",
            "http://192.168.evil.com/v1",
            "http://172.32.0.1:8000/v1",
        ] {
            let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
            track(store)
            var draft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
            draft.baseURL = rejectedPublicHTTP
            draft.apiKey = "sk-test"
            XCTAssertEqual(store.saveProviderDraft(draft), .invalidBaseURL(.insecureRemoteHTTP), rejectedPublicHTTP)
        }

        let store = SettingsStore(defaults: defaults, keychainService: keychainService, keychain: keychain)
        track(store)
        var credDraft = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        credDraft.baseURL = "https://user:pass@api.openai.com/v1"
        credDraft.apiKey = "sk-test"
        XCTAssertEqual(store.saveProviderDraft(credDraft), .invalidBaseURL(.disallowedCredentials))

        XCTAssertTrue(SharedNetworkSession.shouldAllowSameOriginRedirect(
            originalURL: URL(string: "https://api.example.com/v1/chat"),
            nextURL: URL(string: "https://api.example.com:443/v2/chat")
        ))
        XCTAssertFalse(SharedNetworkSession.shouldAllowSameOriginRedirect(
            originalURL: URL(string: "https://api.example.com/v1/chat"),
            nextURL: URL(string: "https://evil.example.com/v1/chat")
        ))
        XCTAssertFalse(SharedNetworkSession.shouldAllowSameOriginRedirect(
            originalURL: URL(string: "https://api.example.com/v1/chat"),
            nextURL: URL(string: "http://api.example.com/v1/chat")
        ))
        XCTAssertTrue(SharedNetworkSession.shouldAllowHTTPSDownloadRedirect(
            originalURL: URL(string: "https://github.com/org/repo/releases/download/1.0/a.zip"),
            nextURL: URL(string: "https://objects.githubusercontent.com/a.zip")
        ))
        XCTAssertFalse(SharedNetworkSession.shouldAllowHTTPSDownloadRedirect(
            originalURL: URL(string: "https://github.com/org/repo/releases/download/1.0/a.zip"),
            nextURL: URL(string: "http://objects.githubusercontent.com/a.zip")
        ))
    }
}

private final class ProviderRecordingDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var storedRecords: [Data] = []

    var records: [Data] { lock.withLock { storedRecords } }

    override func set(_ value: Any?, forKey defaultName: String) {
        super.set(value, forKey: defaultName)
        if defaultName == "llmSettings", let data = value as? Data {
            lock.withLock { storedRecords.append(data) }
        }
    }
}
