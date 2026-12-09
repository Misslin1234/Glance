import XCTest
@testable import Glance

@MainActor
class ProviderEditorTestCase: XCTestCase {
    var store: SettingsStore!
    var editor: ProviderEditorState!
    var service: TestPort!
    var suite: String!

    override func setUp() async throws {
        try await super.setUp()
        suite = "dev.lin.Glance.tests.editor.\(UUID())"
        store = SettingsStore(
            defaults: UserDefaults(suiteName: suite)!,
            keychainService: suite,
            persistDebounce: 0,
            keychain: .inMemory()
        )
        var initial = store.draft(for: store.defaultProviderProfile.id)!
        initial.name = "日常解释"
        initial.apiKey = "test-key"
        XCTAssertNil(store.saveProviderDraft(initial))
        service = TestPort()
        editor = ProviderEditorState(store: store, service: service)
    }

    override func tearDown() async throws {
        editor.stopTest()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    final class TestPort: TranslationPort, @unchecked Sendable {
        private let lock = NSLock()
        private var model: String?
        private var outputCapacity: Int?
        var hangs = false
        var failure: Error?
        var lastModel: String? {
            lock.lock()
            defer { lock.unlock() }
            return model
        }
        var lastOutputCapacity: Int? {
            lock.lock()
            defer { lock.unlock() }
            return outputCapacity
        }
        func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
            lock.lock()
            model = settings.model
            outputCapacity = settings.anthropicMaxOutputTokens
            lock.unlock()
            return LLMStream { continuation in
                if let failure {
                    continuation.finish(throwing: failure)
                    return
                }
                guard !hangs else { return }
                continuation.yield(.text("连接测试成功。"))
                continuation.finish()
            }
        }
        func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
            try stream(text: "", action: .translate, settings: settings)
        }
    }
}

@MainActor
final class ProviderEditorStateTests: ProviderEditorTestCase {
    func testEachDraftSurvivesSwitchingAndDoesNotChangeTranslationSnapshot() {
        let first = editor.selectedID
        let original = store.settings(for: first).model
        var draft = editor.selectedDraft
        draft.model = "edited-first"
        editor.edit(draft)
        editor.add()
        let second = editor.selectedID
        var other = editor.selectedDraft
        other.model = "edited-second"
        editor.edit(other)
        editor.select(first)
        XCTAssertEqual(editor.selectedDraft.model, "edited-first")
        XCTAssertEqual(store.settings(for: first).model, original)
        XCTAssertTrue(editor.isDirty)
        editor.select(second)
        XCTAssertEqual(editor.selectedDraft.model, "edited-second")
        XCTAssertTrue(editor.isDirty(first))
    }

    func testSaveThenUseSavedAsDefaultAppliesSavedDraftIncludingKey() {
        editor.add()
        var draft = editor.selectedDraft
        draft.model = "new-model"
        draft.apiKey = "new-test-key"
        editor.edit(draft)
        XCTAssertTrue(editor.save())
        XCTAssertEqual(editor.feedback?.text, "已保存")
        XCTAssertTrue(editor.useSavedAsDefault())
        XCTAssertEqual(store.defaultProviderProfileID, draft.id)
        XCTAssertEqual(store.settings.model, "new-model")
        XCTAssertEqual(store.settings.apiKey, "new-test-key")
        XCTAssertFalse(editor.isDirty)
        XCTAssertFalse(editor.isNew)
        XCTAssertEqual(editor.feedback?.text, "已设为默认")
    }

    func testIndependentDefaultSelectionRequiresSavedDraftAndKeepsOrdinarySaveSeparate() {
        let originalDefault = store.defaultProviderProfileID
        editor.add()
        let newID = editor.selectedID
        XCTAssertFalse(editor.canUseSavedAsDefault)
        XCTAssertFalse(editor.useSavedAsDefault())
        XCTAssertTrue(editor.save())
        XCTAssertEqual(store.defaultProviderProfileID, originalDefault, "普通保存不改变默认方案")
        XCTAssertTrue(editor.canUseSavedAsDefault)

        var draft = editor.selectedDraft
        draft.model = "unsaved-model"
        editor.edit(draft)
        let savedModel = store.draft(for: newID)?.model
        XCTAssertFalse(editor.useSavedAsDefault(), "有草稿时不提交或切换默认")
        XCTAssertEqual(store.draft(for: newID)?.model, savedModel)
        XCTAssertEqual(store.defaultProviderProfileID, originalDefault)

        XCTAssertTrue(editor.save())
        XCTAssertTrue(editor.useSavedAsDefault())
        XCTAssertEqual(store.defaultProviderProfileID, newID)
        XCTAssertEqual(store.settings.model, "unsaved-model")
        XCTAssertEqual(editor.feedback?.text, "已设为默认")
        XCTAssertFalse(editor.canUseSavedAsDefault)
    }

    func testRestoreAndDiscardNewLeaveOtherDraftIntact() {
        let first = editor.selectedID
        var draft = editor.selectedDraft
        draft.model = "unsaved-first"
        editor.edit(draft)
        editor.add()
        let added = editor.selectedID
        editor.restore()
        XCTAssertEqual(editor.selectedID, first)
        XCTAssertEqual(editor.selectedDraft.model, "unsaved-first")
        XCTAssertFalse(editor.rows.contains { $0.id == added })
        editor.restore()
        XCTAssertEqual(editor.selectedDraft, store.draft(for: first))
        XCTAssertFalse(editor.isDirty)
    }

    func testNewDraftNamesAreSequentialAndCopySelectedUnsavedDraft() {
        editor.add()
        editor.add()
        editor.add()
        XCTAssertEqual(editor.rows.map(\.name), ["日常解释", "方案 2", "方案 3", "方案 4"])

        var unsavedSource = editor.selectedDraft
        unsavedSource.apiProtocol = .anthropic
        unsavedSource.baseURL = "https://gateway.example.com/v1"
        unsavedSource.model = "claude-custom"
        unsavedSource.anthropicMaxOutputTokensText = "32768"
        unsavedSource.apiKey = "sk-unsaved-gateway"
        editor.edit(unsavedSource)

        editor.add()
        let copied = editor.selectedDraft
        XCTAssertEqual(copied.name, "方案 5")
        XCTAssertEqual(copied.apiProtocol, .anthropic)
        XCTAssertEqual(copied.baseURL, "https://gateway.example.com/v1")
        XCTAssertEqual(copied.model, "claude-custom")
        XCTAssertEqual(copied.anthropicMaxOutputTokensText, "32768")
        XCTAssertEqual(copied.apiKey, "sk-unsaved-gateway")

        var sameOrigin = copied
        sameOrigin.baseURL = "https://GATEWAY.EXAMPLE.COM:443/v2"
        editor.edit(sameOrigin)
        XCTAssertEqual(editor.selectedDraft.apiKey, "sk-unsaved-gateway")

        var crossOrigin = editor.selectedDraft
        crossOrigin.baseURL = "https://other.example.com/v1"
        editor.edit(crossOrigin)
        XCTAssertEqual(editor.selectedDraft.apiKey, "", "从未保存草稿复制的密钥在跨源改地址时同样清空")
    }

    func testLoadingDifferentProtocolPreservesSavedProviderConnection() {
        var saved = store.newProviderDraft()
        saved.name = "自定义 Anthropic"
        saved.apiProtocol = .anthropic
        saved.baseURL = "https://custom.example/v1"
        saved.model = "custom-model"
        saved.apiKey = "other-test-key"
        XCTAssertNil(store.saveProviderDraft(saved))

        editor.select(saved.id)
        XCTAssertEqual(editor.selectedDraft, saved, "加载方案不写入协议默认值")
        editor.selectProtocol(.anthropic)
        XCTAssertEqual(editor.selectedDraft, saved, "重选当前协议不重置自定义连接")
        XCTAssertFalse(editor.isDirty)
    }

    func testExplicitProtocolEditPreservesCustomConnectionAndProfileIdentity() {
        var draft = editor.selectedDraft
        draft.baseURL = "https://custom.example"
        draft.model = "custom-model"
        editor.edit(draft)
        XCTAssertTrue(editor.save())
        let saved = editor.selectedDraft

        editor.selectProtocol(.anthropic)
        var expected = saved
        expected.apiProtocol = .anthropic
        XCTAssertEqual(editor.selectedDraft, expected)
        XCTAssertTrue(editor.isDirty)
        XCTAssertNil(editor.feedback)
        XCTAssertEqual(store.draft(for: saved.id), saved, "协议编辑不能提交翻译配置")
        editor.selectProtocol(.openAI)
        XCTAssertEqual(editor.selectedDraft, saved, "切回不能覆盖自定义字段、身份、名称或密钥")
        XCTAssertFalse(editor.isDirty)
    }

    func testProtocolEditUpdatesOnlyEmptyOrPreviousDefaultFields() {
        let saved = editor.selectedDraft
        for previous in APIProtocol.allCases {
            let next: APIProtocol = previous == .openAI ? .anthropic : .openAI
            for (url, model, expectedURL, expectedModel) in [
                ("", "", next.defaultBaseURL, next.defaultModel),
                (" \t\n", "\n", next.defaultBaseURL, next.defaultModel),
                (previous.defaultBaseURL, previous.defaultModel, next.defaultBaseURL, next.defaultModel),
                ("https://custom.example", previous.defaultModel, "https://custom.example", next.defaultModel),
                (previous.defaultBaseURL, "custom-model", next.defaultBaseURL, "custom-model"),
                ("https://custom.example", "custom-model", "https://custom.example", "custom-model"),
                (" \(previous.defaultBaseURL) ", " \(previous.defaultModel) ",
                 " \(previous.defaultBaseURL) ", " \(previous.defaultModel) "),
            ] {
                var draft = saved
                draft.apiProtocol = previous
                draft.baseURL = url
                draft.model = model
                editor.edit(draft)
                editor.selectProtocol(next)
                var expected = draft
                expected.apiProtocol = next
                expected.baseURL = expectedURL
                expected.model = expectedModel
                XCTAssertEqual(editor.selectedDraft, expected, "\(previous) → \(next): \(url), \(model)")
                XCTAssertEqual(store.draft(for: saved.id), saved)
            }
        }
    }

    func testRepeatedProtocolEditsPreserveFeedbackAndRunningTestUntilActualChange() async throws {
        XCTAssertTrue(editor.save())
        let feedback = editor.feedback
        editor.selectProtocol(editor.selectedDraft.apiProtocol)
        editor.fillProtocolDefaults()
        XCTAssertEqual(editor.feedback, feedback, "重复操作保留提交反馈")
        XCTAssertFalse(editor.isDirty)

        service.hangs = true
        editor.startTest()
        await waitUntil { self.service.lastModel != nil }
        let running = try XCTUnwrap(editor.testSession)
        editor.selectProtocol(editor.selectedDraft.apiProtocol)
        editor.fillProtocolDefaults()
        XCTAssertTrue(editor.testSession === running)
        XCTAssertTrue(running.isStreaming, "没有实际改动不能中断正在测试的草稿")

        editor.selectProtocol(.anthropic)
        XCTAssertEqual(running.phase?.content, .cancelled)
        XCTAssertNil(editor.testSession)
        XCTAssertTrue(editor.isDirty)
        XCTAssertEqual(store.settings.apiProtocol, .openAI)
    }

    func testFillProtocolDefaultsReplacesCustomFieldsAndClearsTestWithoutSaving() async throws {
        var draft = editor.selectedDraft
        draft.apiProtocol = .anthropic
        draft.baseURL = "https://custom.example"
        draft.model = "custom-model"
        editor.edit(draft)
        XCTAssertTrue(editor.save())
        let saved = editor.selectedDraft
        service.hangs = true
        editor.startTest()
        await waitUntil { self.service.lastModel != nil }
        let running = try XCTUnwrap(editor.testSession)

        editor.fillProtocolDefaults()
        var expected = saved
        expected.baseURL = APIProtocol.anthropic.defaultBaseURL
        expected.model = APIProtocol.anthropic.defaultModel
        XCTAssertEqual(editor.selectedDraft, expected)
        XCTAssertEqual(running.phase?.content, .cancelled)
        XCTAssertNil(editor.testSession)
        XCTAssertTrue(editor.isDirty)
        XCTAssertEqual(store.draft(for: saved.id), saved)
    }

    func testNamePreflightAndSaveAgreeWithoutChangingSavedConfigurationOnFailure() {
        let saved = editor.selectedDraft
        editor.add()
        var draft = editor.selectedDraft
        for (name, error) in [(" \t\n", SettingsStore.ProviderSaveError.emptyName),
                              ("  日常解释\n", .duplicateName)] {
            draft.name = name
            editor.edit(draft)
            XCTAssertEqual(editor.nameValidationMessage, error.message)
            XCTAssertFalse(editor.save())
            XCTAssertEqual(editor.feedback?.text, editor.nameValidationMessage)
            XCTAssertEqual(editor.selectedDraft, draft)
            XCTAssertEqual(store.providerProfiles.count, 1)
            XCTAssertEqual(store.draft(for: saved.id), saved)
            XCTAssertEqual(store.defaultProviderProfileID, saved.id)
        }
    }

    func testNamePreflightTrimsNamesIgnoresCaseAndExcludesCurrentIdentity() {
        var draft = editor.selectedDraft
        draft.name = "  Work  "
        editor.edit(draft)
        XCTAssertNil(editor.nameValidationMessage)
        XCTAssertTrue(editor.save())
        XCTAssertEqual(editor.selectedDraft.name, "Work")
        XCTAssertNil(editor.nameValidationMessage, "已保存且未编辑时没有预检提示")
        draft = editor.selectedDraft
        draft.name = " wOrK "
        editor.edit(draft)
        XCTAssertNil(editor.nameValidationMessage, "自身名称不算重名")

        editor.add()
        draft = editor.selectedDraft
        draft.name = " wOrK\n"
        editor.edit(draft)
        XCTAssertEqual(editor.nameValidationMessage, SettingsStore.ProviderSaveError.duplicateName.message)
        XCTAssertFalse(editor.save())
        XCTAssertEqual(editor.feedback?.text, editor.nameValidationMessage)
    }

    func testUnsavedSameNamesBecomeConflictsOnlyAfterOneDraftIsSaved() {
        let originalDefault = store.defaultProviderProfileID
        editor.add()
        var first = editor.selectedDraft
        first.name = "共享名称"
        editor.edit(first)
        editor.add()
        var second = editor.selectedDraft
        second.name = first.name
        editor.edit(second)
        XCTAssertNil(editor.nameValidationMessage)
        editor.select(first.id)
        XCTAssertNil(editor.nameValidationMessage, "未保存草稿之间不占用名称")
        XCTAssertTrue(editor.save())

        editor.select(second.id)
        XCTAssertEqual(editor.nameValidationMessage, SettingsStore.ProviderSaveError.duplicateName.message)
        XCTAssertFalse(editor.save())
        XCTAssertEqual(editor.feedback?.text, editor.nameValidationMessage)
        XCTAssertEqual(editor.selectedDraft, second)
        XCTAssertNil(store.draft(for: second.id))
        XCTAssertEqual(store.defaultProviderProfileID, originalDefault)
    }

    func testNamePreflightUsesSavedNamesWhenAnotherProfileHasUnsavedRename() {
        let firstID = editor.selectedID
        var first = editor.selectedDraft
        first.name = "未保存的改名"
        editor.edit(first)
        editor.add()
        var second = editor.selectedDraft
        second.name = first.name
        editor.edit(second)
        XCTAssertNil(editor.nameValidationMessage, "另一方案未提交的改名不占用名称")
        second.name = "日常解释"
        editor.edit(second)
        XCTAssertEqual(editor.nameValidationMessage, SettingsStore.ProviderSaveError.duplicateName.message)
        XCTAssertFalse(editor.save())
        editor.select(firstID)
        XCTAssertEqual(editor.selectedDraft, first)
    }

    func testValidationFailureKeepsInputAndCurrentDefault() {
        let initial = store.defaultProviderProfileID
        editor.add()
        var draft = editor.selectedDraft
        draft.name = "日常解释"
        editor.edit(draft)
        XCTAssertFalse(editor.save())
        XCTAssertEqual(store.defaultProviderProfileID, initial)
        XCTAssertEqual(editor.selectedDraft, draft)
        XCTAssertTrue(editor.feedback?.isError == true)
        XCTAssertTrue(editor.isNew)
    }

    func testIncompleteActiveDefaultSaveKeepsSavedConnectionAndDirtyDraft() throws {
        let initial = editor.selectedID
        let saved = try XCTUnwrap(store.draft(for: initial))
        var draft = editor.selectedDraft
        draft.model = "unsaved-model"
        draft.apiKey = " \n"
        editor.edit(draft)

        XCTAssertFalse(editor.save())
        XCTAssertEqual(editor.feedback?.text, SettingsStore.ProviderSaveError.incompleteDefault.message)
        XCTAssertTrue(editor.feedback?.isError == true)
        XCTAssertEqual(editor.selectedDraft, draft)
        XCTAssertTrue(editor.isDirty)
        XCTAssertFalse(editor.isNew)
        XCTAssertEqual(store.draft(for: initial), saved)
        XCTAssertEqual(store.defaultProviderProfileID, initial)
    }

    func testEditingClearsSavedFeedbackAndOldTestResult() async {
        editor.add()
        XCTAssertTrue(editor.save())
        XCTAssertNotNil(editor.feedback)
        editor.startTest()
        await waitUntil { self.editor.testSession?.phase?.content == .done }
        XCTAssertNil(editor.feedback)
        var draft = editor.selectedDraft
        draft.model = "changed-after-test"
        editor.edit(draft)
        XCTAssertNil(editor.testSession)
        XCTAssertNil(editor.feedback)
        XCTAssertTrue(editor.isDirty)
    }

    func testTestUsesUnsavedDraftAndDoesNotSaveIt() async {
        let old = store.settings.model
        var draft = editor.selectedDraft
        draft.model = "test-unsaved-model"
        editor.edit(draft)
        editor.startTest()
        await waitUntil { self.editor.testSession?.phase?.content == .done }
        XCTAssertEqual(service.lastModel, "test-unsaved-model")
        XCTAssertEqual(store.settings.model, old)
        XCTAssertTrue(editor.isDirty)
        editor.add()
        XCTAssertNil(editor.testSession, "新增方案不应继承上一方案的测试结果")
    }

    func testUnsavedAddedDraftKeepsKeyWithinOriginAndClearsAcrossHostSchemeOrPort() async {
        editor.add()
        var sameOrigin = editor.selectedDraft
        XCTAssertEqual(sameOrigin.apiKey, "test-key", "新增草稿默认复制当前方案密钥供同源换模型使用")
        sameOrigin.baseURL = "https://OPEN.BIGMODEL.CN:443/api/coding/v4"
        sameOrigin.model = "  glm-4-plus \n"
        editor.edit(sameOrigin)
        XCTAssertEqual(editor.selectedDraft.apiKey, "test-key", "同源路径、大小写或默认端口归一后保留继承密钥")
        XCTAssertEqual(editor.selectedDraft.model, "  glm-4-plus \n", "编辑期间保留草稿原始输入空白")

        editor.startTest()
        await waitUntil { self.editor.testSession?.phase?.content == .done }
        XCTAssertEqual(service.lastModel, "glm-4-plus", "发起测试时在边界裁剪模型空白")

        editor.restore()
        editor.add()
        XCTAssertEqual(editor.selectedDraft.apiKey, "test-key")
        editor.selectProtocol(.anthropic)
        XCTAssertEqual(editor.selectedDraft.baseURL, APIProtocol.anthropic.defaultBaseURL)
        XCTAssertEqual(editor.selectedDraft.apiKey, "", "新增草稿切换协议改写默认地址时必须清空继承密钥")

        for crossOriginURL in [
            "https://api.deepseek.com/v1",
            "http://open.bigmodel.cn/api/paas/v4",
            "https://open.bigmodel.cn:8443/api/paas/v4",
        ] {
            editor.restore()
            editor.add()
            var draft = editor.selectedDraft
            XCTAssertEqual(draft.apiKey, "test-key")
            draft.baseURL = crossOriginURL
            editor.edit(draft)
            XCTAssertEqual(editor.selectedDraft.apiKey, "", "变更为不同源 \(crossOriginURL) 时必须清空继承密钥")
        }

        editor.restore()
        editor.add()
        var sameWriteback = editor.selectedDraft
        sameWriteback.apiKey = "test-key"
        editor.edit(sameWriteback)
        sameWriteback = editor.selectedDraft
        sameWriteback.baseURL = "https://api.deepseek.com/v1"
        editor.edit(sameWriteback)
        XCTAssertEqual(editor.selectedDraft.apiKey, "", "原值回写不得把继承密钥标记为显式密钥")

        editor.restore()
        editor.add()
        var explicitKey = editor.selectedDraft
        explicitKey.apiKey = "sk-explicit"
        editor.edit(explicitKey)
        explicitKey = editor.selectedDraft
        explicitKey.baseURL = "https://custom-gateway.example/v1"
        editor.edit(explicitKey)
        XCTAssertEqual(editor.selectedDraft.apiKey, "sk-explicit", "改为显式密钥后切地址不再自动清空")

        editor.restore()
        editor.add()
        var crossOriginThenSameKey = editor.selectedDraft
        crossOriginThenSameKey.baseURL = "https://custom-gateway.example/v1"
        editor.edit(crossOriginThenSameKey)
        XCTAssertEqual(editor.selectedDraft.apiKey, "")
        crossOriginThenSameKey = editor.selectedDraft
        crossOriginThenSameKey.apiKey = "test-key"
        editor.edit(crossOriginThenSameKey)
        XCTAssertEqual(editor.selectedDraft.apiKey, "test-key")
        crossOriginThenSameKey = editor.selectedDraft
        crossOriginThenSameKey.baseURL = "https://api.deepseek.com/v1"
        editor.edit(crossOriginThenSameKey)
        XCTAssertEqual(editor.selectedDraft.apiKey, "test-key", "跨源清空后用户重新填写密钥应保留")
    }

    func testProviderProfileDraftIsPureValueAndMutationOrderIndependent() {
        let source = store.defaultProviderProfile
        let base = ProviderProfileDraft(copying: source, name: "副本", apiKey: "test-key")

        var urlThenKey = base
        urlThenKey.baseURL = "https://api.deepseek.com/v1"
        urlThenKey.apiKey = "sk-explicit"

        var keyThenURL = base
        keyThenURL.apiKey = "sk-explicit"
        keyThenURL.baseURL = "https://api.deepseek.com/v1"
        XCTAssertEqual(urlThenKey, keyThenURL)
        XCTAssertEqual(urlThenKey.apiKey, "sk-explicit")

        var roundTripURL = base
        roundTripURL.baseURL = "https://api.deepseek.com/v1"
        roundTripURL.baseURL = source.baseURL
        XCTAssertEqual(roundTripURL, base, "草稿值类型修改地址不得产生隐式清空副作用")

        editor.add()
        var editURLThenKey = editor.selectedDraft
        editURLThenKey.baseURL = "https://api.deepseek.com/v1"
        editURLThenKey.apiKey = "sk-explicit"
        editor.edit(editURLThenKey)
        let savedURLThenKey = editor.selectedDraft

        editor.restore()
        editor.add()
        var editKeyThenURL = editor.selectedDraft
        editKeyThenURL.apiKey = "sk-explicit"
        editKeyThenURL.baseURL = "https://api.deepseek.com/v1"
        editor.edit(editKeyThenURL)
        var savedKeyThenURL = editor.selectedDraft
        savedKeyThenURL.id = savedURLThenKey.id
        savedKeyThenURL.name = savedURLThenKey.name
        XCTAssertEqual(savedURLThenKey, savedKeyThenURL)
        XCTAssertEqual(savedURLThenKey.apiKey, "sk-explicit")

        editor.restore()
        editor.add()
        XCTAssertTrue(editor.save())
        var savedCrossOrigin = editor.selectedDraft
        savedCrossOrigin.baseURL = "https://api.deepseek.com/v1"
        editor.edit(savedCrossOrigin)
        XCTAssertEqual(editor.selectedDraft.apiKey, "test-key", "已保存方案改地址不得按未提交继承草稿清空密钥")
    }

    func testOutputCapacityDraftValidationAndTestUseCurrentValueWithoutSaving() async {
        editor.selectProtocol(.anthropic)
        var draft = editor.selectedDraft
        for invalid in ["0", "-1", "1.5", "abc", String(repeating: "9", count: 80)] {
            draft.anthropicMaxOutputTokensText = invalid
            editor.edit(draft)
            XCTAssertEqual(editor.outputCapacityValidationMessage, ProviderProfileDraft.invalidAnthropicMaxOutputTokensMessage)
            XCTAssertFalse(editor.selectedDraft.isComplete)
            editor.startTest()
            XCTAssertNil(editor.testSession)
            XCTAssertNil(service.lastModel, "非法容量不能发起测试")
            XCTAssertFalse(editor.save())
            XCTAssertEqual(editor.selectedDraft.anthropicMaxOutputTokensText, invalid, "拒绝时保留草稿")
            XCTAssertNil(store.settings.anthropicMaxOutputTokens)
        }
        draft.anthropicMaxOutputTokensText = "65536"
        editor.edit(draft)
        XCTAssertNil(editor.outputCapacityValidationMessage)
        editor.startTest()
        await waitUntil { self.editor.testSession?.phase?.content == .done }
        XCTAssertEqual(service.lastOutputCapacity, 65_536)
        XCTAssertNil(store.settings.anthropicMaxOutputTokens, "测试不提交容量")
        XCTAssertTrue(editor.save())
        XCTAssertEqual(store.settings.anthropicMaxOutputTokens, 65_536)
        editor.selectProtocol(.openAI)
        editor.selectProtocol(.anthropic)
        XCTAssertEqual(editor.selectedDraft.anthropicMaxOutputTokensText, "65536", "来回切协议保留填写值")
        draft = editor.selectedDraft
        draft.anthropicMaxOutputTokensText = ""
        editor.edit(draft)
        editor.startTest()
        await waitUntil { self.editor.testSession?.phase?.content == .done }
        XCTAssertNil(service.lastOutputCapacity, "空容量草稿启用自动发现")
        XCTAssertEqual(store.settings.anthropicMaxOutputTokens, 65_536)
    }

    func testDeleteProtectsDefaultAndReturnsToDefaultAfterSavedDeletion() {
        let first = editor.selectedID
        XCTAssertFalse(editor.canDelete)
        XCTAssertFalse(editor.deleteSelected())
        editor.add()
        let second = editor.selectedID
        XCTAssertTrue(editor.save())
        XCTAssertTrue(editor.canDelete)
        XCTAssertTrue(editor.deleteSelected())
        XCTAssertEqual(editor.selectedID, first)
        XCTAssertNil(store.draft(for: second))
    }
}
