import AppKit
import XCTest
@testable import Glance

@MainActor
final class PanelExecutionModuleTests: XCTestCase {
    func testResendStopsSpeechBeforeReadingLatestSettings() async {
        let f = ExecutionFixture()
        await f.complete()
        f.settings.value.model = "updated-model"
        f.settings.events = []
        XCTAssertTrue(f.module.execute(.resend))
        XCTAssertEqual(f.settings.events, ["stopSpeech", "settings"])
        await waitUntil { f.port.calls.count == 2 }
        XCTAssertEqual(f.port.calls.last?.settings.model, "updated-model")
        XCTAssertEqual(f.port.calls.last?.text, "original text")
    }

    func testStreamingRejectsEveryResendIntentWithoutStoppingSpeechAndStopKeepsPartialText() async {
        let f = ExecutionFixture(hangs: true)
        await waitUntil { f.session.phase?.translation == "partial" }
        let resultID = f.session.phase?.resultID
        f.settings.events = []
        let intents: [PanelExecutionIntent] = [
            .resend, .changeAction(.explain), .changeProvider(UUID()),
            .correctSource(.english), .detectSource, .targetLanguage(.japanese),
            .automaticTarget, .replaceOriginal, .refineWithCloudLLM, .explainDictionaryInContext,
        ]
        for intent in intents { XCTAssertFalse(f.module.execute(intent), "\(intent)") }
        XCTAssertTrue(f.settings.events.isEmpty)
        XCTAssertEqual(f.session.phase?.resultID, resultID)
        XCTAssertEqual(f.port.calls.count, 1)
        XCTAssertTrue(f.module.execute(.stop))
        XCTAssertEqual(f.settings.events, ["stopSpeech"])
        XCTAssertEqual(f.session.phase?.content, .cancelled)
        XCTAssertEqual(f.session.phase?.translation, "partial")
        XCTAssertFalse(f.module.execute(.stop), "停止不能再次影响朗读")
        XCTAssertEqual(f.settings.events, ["stopSpeech"])
    }

    func testLanguageUnrecognizedAllowsTargetAndSourceCorrectionButNotPlainResend() async {
        for intent: PanelExecutionIntent in [.targetLanguage(.japanese), .correctSource(.english)] {
            let f = ExecutionFixture(original: "123", automatic: true)
            XCTAssertEqual(f.session.phase?.content, .languageUnrecognized)
            XCTAssertFalse(f.module.execute(.resend))
            XCTAssertFalse(f.module.execute(.changeAction(.explain)))
            XCTAssertFalse(f.module.execute(.changeProvider(UUID())))
            f.settings.events = []
            XCTAssertTrue(f.module.execute(intent))
            XCTAssertEqual(f.settings.events, ["stopSpeech", "settings"])
            await waitUntil { f.session.phase?.content == .done }
            XCTAssertEqual(f.port.calls.count, 1)
        }
    }

    func testTooLongAndMissingPhaseRejectWithoutSideEffects() {
        let f = ExecutionFixture(original: String(repeating: "a", count: TranslationSession.maxCharacters + 1))
        f.settings.events = []
        for intent: PanelExecutionIntent in [.resend, .targetLanguage(.english), .stop, .replaceOriginal] {
            XCTAssertFalse(f.module.execute(intent))
        }
        f.session.stop()
        XCTAssertFalse(f.module.execute(.resend))
        XCTAssertTrue(f.settings.events.isEmpty)
        XCTAssertTrue(f.port.calls.isEmpty)
    }

    func testFailedAndStoppedRequestsCanRetry() async {
        for failed in [true, false] {
            let f = ExecutionFixture(hangs: !failed, fails: failed)
            if failed {
                await waitUntil { f.session.phase?.content == .failed("failed") }
            } else {
                await waitUntil { f.session.phase?.translation == "partial" }
                XCTAssertTrue(f.module.execute(.stop))
            }
            f.port.fails = false
            f.port.hangs = false
            f.settings.events = []
            XCTAssertTrue(f.module.execute(.resend))
            XCTAssertEqual(f.settings.events, ["stopSpeech", "settings"])
            await waitUntil { f.session.phase?.content == .done }
        }
    }

    func testSameActionAndProviderAreRejectedButChangedCustomSnapshotIsAccepted() async {
        let f = ExecutionFixture()
        await f.complete()
        f.settings.events = []
        XCTAssertFalse(f.module.execute(.changeAction(.translate)))
        XCTAssertFalse(f.module.execute(.changeProvider(f.settings.value.providerProfileID!)))
        XCTAssertTrue(f.settings.events.isEmpty)
        let config = CustomActionConfig(name: "总结", prompt: "selected prompt")
        XCTAssertTrue(f.module.execute(.changeAction(.custom(config))))
        await f.complete()
        f.settings.events = []
        XCTAssertFalse(f.module.execute(.changeAction(.custom(config))))
        var edited = config
        edited.prompt = "edited selected prompt"
        f.settings.value.customActions = [.init(id: config.id, name: "后来修改", prompt: "latest settings prompt")]
        XCTAssertTrue(f.module.execute(.changeAction(.custom(edited))))
        await f.complete()
        XCTAssertEqual(f.port.calls.last?.action, .custom(edited), "保留选择时的明确配置，不能只按 ID 去重")
        XCTAssertEqual(f.settings.events, ["stopSpeech", "settings"])
        XCTAssertFalse(f.module.execute(.targetLanguage(.english)), "自定义动作没有语言调整")
        XCTAssertFalse(f.module.execute(.changeAction(.custom(.init(name: "", prompt: "draft")))))
    }

    func testProviderSelectionAndSameTargetPreserveIntent() async {
        let f = ExecutionFixture(original: "hello", automatic: true)
        await f.complete()
        let selected = UUID()
        XCTAssertTrue(f.module.execute(.changeProvider(selected)))
        await f.complete()
        XCTAssertEqual(f.session.phase?.providerProfileID, selected)
        XCTAssertTrue(f.module.execute(.targetLanguage(.simplifiedChinese)))
        await f.complete()
        XCTAssertFalse(f.session.phase!.automaticallySelectTargetLanguage, "同一实际目标也可能切换自动为固定")
        XCTAssertEqual(f.session.phase?.targetLanguage, .simplifiedChinese)
    }

    func testSamePanelCallbacksUseLatestAdmissionAndExplicitTargetSelection() async {
        let f = ExecutionFixture()
        await f.complete()
        let oldMenuModule = f.module
        XCTAssertTrue(f.module.execute(.targetLanguage(.english)))
        f.settings.events = []
        XCTAssertFalse(oldMenuModule.execute(.changeAction(.explain)), "旧菜单不能在新流式请求中穿入")
        XCTAssertTrue(f.settings.events.isEmpty)
        await f.complete()
        XCTAssertTrue(oldMenuModule.execute(.targetLanguage(.simplifiedChinese)))
        await f.complete()
        XCTAssertEqual(f.session.phase?.targetLanguage, .simplifiedChinese)
        XCTAssertTrue(oldMenuModule.execute(.targetLanguage(.japanese)), "同面板完成后旧菜单明确选择仍可用")
        await f.complete()
        XCTAssertEqual(f.session.phase?.targetLanguage, .japanese)
    }

    func testSourceAndAutomaticSelectionsUseExistingSessionSemantics() async {
        let f = ExecutionFixture(original: "hello world")
        await f.complete()
        XCTAssertTrue(f.module.execute(.correctSource(.japanese)))
        await f.complete()
        XCTAssertEqual(f.session.phase?.sourceLanguage, .japanese)
        XCTAssertTrue(f.module.execute(.detectSource))
        await f.complete()
        XCTAssertNil(f.session.phase?.sourceLanguage)
        XCTAssertTrue(f.module.execute(.automaticTarget))
        await f.complete()
        XCTAssertTrue(f.session.phase!.automaticallySelectTargetLanguage)
        XCTAssertTrue(f.module.execute(.changeAction(.explain)))
        await f.complete()
        f.settings.events = []
        XCTAssertFalse(f.module.execute(.automaticTarget), "解释动作没有自动目标入口")
        XCTAssertTrue(f.settings.events.isEmpty)
    }

    func testScreenshotAllowsLanguageAndModeSwitchButRejectsActionAndReplacement() async {
        let f = ExecutionFixture()
        XCTAssertFalse(f.module.execute(.changeScreenshotMode(.vision)), "文本会话不接受切换截图取词方式")
        f.session.translate(image: makeTestImage())
        await f.complete()
        f.settings.events = []
        XCTAssertFalse(f.module.execute(.changeAction(.explain)))
        XCTAssertFalse(f.module.execute(.replaceOriginal))
        XCTAssertFalse(f.module.execute(.changeScreenshotMode(.localRecognition)), "同种取词方式不重发")
        XCTAssertTrue(f.settings.events.isEmpty)
        XCTAssertTrue(f.module.execute(.targetLanguage(.japanese)))
        await f.complete()
        XCTAssertNotNil(f.session.phase?.image)
        XCTAssertEqual(f.session.phase?.targetLanguage, .japanese)
        f.settings.events = []
        XCTAssertTrue(f.module.execute(.changeScreenshotMode(.vision)))
        XCTAssertEqual(f.settings.events, ["stopSpeech", "settings"])
        await f.complete()
        XCTAssertEqual(f.session.phase?.screenshotMode, .vision)
        XCTAssertEqual(f.session.phase?.targetLanguage, .japanese)
    }

    func testInvalidatedModuleCannotAffectNewRequestEvenWhenSessionIsReused() async {
        let f = ExecutionFixture()
        await f.complete()
        let old = f.module
        old.invalidate()
        f.session.translate("new original")
        await f.complete()
        let currentID = f.session.phase?.resultID
        f.settings.events = []
        for intent: PanelExecutionIntent in [
            .resend, .changeAction(.explain), .changeProvider(UUID()), .changeScreenshotMode(.vision),
            .correctSource(.english), .detectSource, .targetLanguage(.japanese), .automaticTarget,
            .stop, .replaceOriginal, .refineWithCloudLLM, .explainDictionaryInContext,
        ] { XCTAssertFalse(old.execute(intent), "\(intent)") }
        XCTAssertTrue(f.settings.events.isEmpty)
        XCTAssertEqual(f.session.phase?.resultID, currentID)
        XCTAssertEqual(f.port.calls.count, 2)
        let current = f.newModule(original: "new original")
        XCTAssertTrue(current.execute(.resend))
        await f.complete()
        XCTAssertEqual(f.port.calls.count, 3)
    }

    func testReplacementAcceptancePrecedesSpeechStopAndLateResultCannotReachNewPanel() async {
        let f = ExecutionFixture()
        await f.complete()
        f.settings.events = []
        XCTAssertTrue(f.module.execute(.replaceOriginal))
        XCTAssertEqual(f.settings.events, ["stopSpeechWithLoan"])
        XCTAssertTrue(f.access.isOccupied)
        XCTAssertFalse(f.module.execute(.replaceOriginal))
        XCTAssertFalse(f.module.execute(.resend))
        XCTAssertFalse(f.module.execute(.targetLanguage(.english)))
        XCTAssertEqual(f.settings.events, ["stopSpeechWithLoan"])
        await waitUntil { f.replacement.pending != nil }
        f.module.invalidate()
        f.session.translate("new original")
        await f.complete()
        let nextState = f.replacementModule.makeState(entry: .text(.init(text: "new original", method: .forced), action: .translate))
        let next = f.newModule(original: "new original", state: nextState)
        f.settings.events = []
        XCTAssertFalse(next.execute(.replaceOriginal), "借用占用不穿入也不排队")
        XCTAssertTrue(f.settings.events.isEmpty)
        XCTAssertTrue(f.access.isOccupied, "关闭执行 module 不撤回已接受替换")
        f.replacement.finish(.success(.verified))
        await waitUntil { !f.access.isOccupied }
        XCTAssertFalse(nextState.isReplaced)
        XCTAssertTrue(next.execute(.replaceOriginal))
        await waitUntil { f.replacement.pending != nil }
        f.replacement.finish(.success(.verified))
        await waitUntil { nextState.isReplaced }
        XCTAssertTrue(next.execute(.resend))
        await f.complete()
        f.settings.events = []
        XCTAssertFalse(next.execute(.replaceOriginal), "成功事实跨重发保留")
        XCTAssertTrue(f.settings.events.isEmpty)
        next.invalidate()
    }

    func testRejectedReplacementDoesNotStopSpeechAndFailureCanRetry() async {
        let f = ExecutionFixture()
        await f.complete()
        let ticket = f.access.acquire(.forcedCapture)!
        f.settings.events = []
        XCTAssertFalse(f.module.execute(.replaceOriginal))
        XCTAssertTrue(f.settings.events.isEmpty)
        f.access.release(ticket)
        XCTAssertTrue(f.module.execute(.replaceOriginal))
        await waitUntil { f.replacement.pending != nil }
        f.replacement.finish(.failure(.selectionChanged))
        await waitUntil { !f.access.isOccupied }
        XCTAssertTrue(f.module.execute(.replaceOriginal))
        await waitUntil { f.replacement.pending != nil }
        f.replacement.finish(.success(.verified))
        await waitUntil { !f.access.isOccupied }
        f.module.invalidate()
    }

    func testNonReplaceableTextCaptureRejectsReplaceOriginalWithoutSideEffects() async {
        let f = ExecutionFixture()
        await f.complete()
        let readOnlyEntry = PanelEntry.text(
            CapturedText(text: "original text", method: .accessibility, isReplaceable: false),
            action: .translate
        )
        let readOnlyState = f.replacementModule.makeState(entry: readOnlyEntry)
        XCTAssertFalse(readOnlyState.canReplaceOriginal)
        let readOnlyModule = PanelExecutionModule(
            session: f.session,
            replacement: f.replacementModule, replacementState: readOnlyState,
            stopSpeech: { f.settings.events.append("stopSpeech") }
        )
        f.settings.events = []
        XCTAssertFalse(readOnlyModule.execute(.replaceOriginal))
        XCTAssertTrue(f.settings.events.isEmpty)
        XCTAssertFalse(f.access.isOccupied)
    }

    func testCombinedDictionaryAndLLMResultRejectsReplaceOriginalWithoutSideEffects() async {
        let f = ExecutionFixture(original: "bank")
        XCTAssertEqual(f.session.phase?.content, .done)
        XCTAssertTrue(f.session.phase?.isPureLocalDictionaryResult == true)
        f.session.explainDictionaryInContext()
        await f.complete()
        XCTAssertNotNil(f.session.phase?.dictionaryEntry)
        XCTAssertFalse(f.session.phase?.isPureLocalDictionaryResult ?? true)
        f.settings.events = []
        XCTAssertFalse(f.module.execute(.replaceOriginal), "词典查词结果带语境解释时禁止替换原文")
        XCTAssertTrue(f.settings.events.isEmpty)
        XCTAssertFalse(f.access.isOccupied)
    }

    func testResendFamilyClearsReplacementErrorWhilePreservingReplacedFact() async {
        let f = ExecutionFixture()
        await f.complete()
        let state = f.replacementModule.makeState(
            entry: .text(.init(text: "original text", method: .forced), action: .translate)
        )
        let module = f.newModule(original: "original text", state: state)

        let resendIntents: [PanelExecutionIntent] = [
            .resend,
            .targetLanguage(.japanese),
            .correctSource(.english),
            .detectSource,
            .automaticTarget,
            .changeProvider(UUID()),
            .changeAction(.explain),
        ]
        for intent in resendIntents {
            if f.session.phase?.action != .translate {
                XCTAssertTrue(module.execute(.changeAction(.translate)))
                await f.complete()
            }
            XCTAssertTrue(module.execute(.replaceOriginal))
            await waitUntil { f.replacement.pending != nil }
            f.replacement.finish(.failure(.selectionChanged))
            await waitUntil { !f.access.isOccupied }
            XCTAssertEqual(state.errorMessage, ReplacementFailure.selectionChanged.message)

            XCTAssertTrue(module.execute(intent), "\(intent)")
            XCTAssertNil(state.errorMessage, "\(intent) 发起新请求时应清除上一次替换失败提示")
            await f.complete()
        }

        if f.session.phase?.action != .translate {
            XCTAssertTrue(module.execute(.changeAction(.translate)))
            await f.complete()
        }
        XCTAssertTrue(module.execute(.replaceOriginal))
        await waitUntil { f.replacement.pending != nil }
        f.replacement.finish(.success(.verified))
        await waitUntil { state.isReplaced }
        XCTAssertTrue(module.execute(.resend))
        await f.complete()
        XCTAssertTrue(state.isReplaced, "成功事实跨重发保留")
    }

    func testRefineWithCloudLLMExecutesOnlyFromCompletedSystemTranslation() async {
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let systemPort = ExecutionSystemPort(statuses: [pair: .installed], translation: "端侧译文")
        let f = ExecutionFixture(original: "hello world", systemEngine: systemPort)
        await f.complete()
        XCTAssertEqual(f.session.phase?.engineSource, .systemTranslation)
        XCTAssertEqual(f.session.phase?.translation, "端侧译文")
        XCTAssertEqual(f.port.calls.count, 0)

        f.settings.events = []
        XCTAssertFalse(f.module.execute(.explainDictionaryInContext))
        XCTAssertTrue(f.settings.events.isEmpty)

        XCTAssertTrue(f.module.execute(.refineWithCloudLLM))
        XCTAssertEqual(f.settings.events, ["stopSpeech", "settings"])
        await waitUntil {
            self.isCloudProvider(f.session.phase?.engineSource) && f.session.phase?.content == .done
        }
        XCTAssertEqual(f.port.calls.count, 1)
        XCTAssertEqual(f.session.phase?.translation, "translation")

        f.settings.events = []
        XCTAssertFalse(f.module.execute(.refineWithCloudLLM))
        XCTAssertTrue(f.settings.events.isEmpty)
    }

    func testExplainDictionaryInContextExecutesOnlyFromCompletedLocalDictionary() async {
        let f = ExecutionFixture(original: "bank")
        XCTAssertEqual(f.session.phase?.engineSource, .localDictionary)
        XCTAssertEqual(f.session.phase?.content, .done)
        XCTAssertEqual(f.port.calls.count, 0)

        f.settings.events = []
        XCTAssertFalse(f.module.execute(.refineWithCloudLLM))
        XCTAssertTrue(f.settings.events.isEmpty)

        XCTAssertTrue(f.module.execute(.explainDictionaryInContext))
        XCTAssertEqual(f.settings.events, ["stopSpeech", "settings"])
        await waitUntil {
            self.isCloudProvider(f.session.phase?.engineSource) && f.session.phase?.content == .done
        }
        XCTAssertEqual(f.port.calls.count, 1)
        XCTAssertNotNil(f.session.phase?.dictionaryEntry)

        f.settings.events = []
        XCTAssertFalse(f.module.execute(.explainDictionaryInContext))
        XCTAssertTrue(f.settings.events.isEmpty)
    }

    func testUnconfiguredCloudBlocksRefineAndExplainWhileConfiguredCloudAllowsDirectionChangeOnDictionaryHit() async {
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let systemPort = ExecutionSystemPort(statuses: [pair: .installed], translation: "端侧译文")
        let unconfiguredFixture = ExecutionFixture(
            original: "hello world",
            systemEngine: systemPort,
            hasConfiguredCloudProvider: false
        )
        await unconfiguredFixture.complete()
        XCTAssertEqual(unconfiguredFixture.session.phase?.engineSource, .systemTranslation)
        let systemPhaseBefore = unconfiguredFixture.session.phase
        unconfiguredFixture.settings.events = []
        XCTAssertFalse(unconfiguredFixture.module.execute(.refineWithCloudLLM))
        XCTAssertEqual(unconfiguredFixture.session.phase, systemPhaseBefore)
        XCTAssertTrue(unconfiguredFixture.settings.events.isEmpty)

        let unconfiguredDictFixture = ExecutionFixture(
            original: "bank",
            hasConfiguredCloudProvider: false
        )
        XCTAssertEqual(unconfiguredDictFixture.session.phase?.engineSource, .localDictionary)
        let dictPhaseBefore = unconfiguredDictFixture.session.phase
        unconfiguredDictFixture.settings.events = []
        XCTAssertFalse(unconfiguredDictFixture.module.execute(.explainDictionaryInContext))
        XCTAssertFalse(unconfiguredDictFixture.module.execute(.targetLanguage(.japanese)))
        XCTAssertEqual(unconfiguredDictFixture.session.phase, dictPhaseBefore)
        XCTAssertTrue(unconfiguredDictFixture.settings.events.isEmpty)

        let configuredDictFixture = ExecutionFixture(original: "bank", hasConfiguredCloudProvider: true)
        XCTAssertEqual(configuredDictFixture.session.phase?.engineSource, .localDictionary)
        XCTAssertTrue(configuredDictFixture.module.execute(.targetLanguage(.japanese)))
        await configuredDictFixture.complete()
        XCTAssertEqual(configuredDictFixture.session.phase?.targetLanguage, .japanese)
        XCTAssertEqual(configuredDictFixture.port.calls.count, 1)
    }

    private func isCloudProvider(_ source: TranslationEngineSource?) -> Bool {
        if case .cloudProvider = source { return true }
        return false
    }
}

@MainActor
private final class ExecutionSettings {
    var value = LLMSettings(providerProfileID: UUID())
    var events: [String] = []
}

@MainActor
private final class ExecutionReplacement {
    var pending: CheckedContinuation<Result<ReplacementOutcome, ReplacementFailure>, Never>?
    func execute(_ captured: CapturedText, _ text: String) async -> Result<ReplacementOutcome, ReplacementFailure> {
        await withCheckedContinuation { pending = $0 }
    }
    func finish(_ result: Result<ReplacementOutcome, ReplacementFailure>) {
        let pending = pending
        self.pending = nil
        pending?.resume(returning: result)
    }
}

@MainActor
private final class ExecutionFixture {
    let settings = ExecutionSettings()
    let port = ExecutionPort()
    let access = ClipboardLoanAccess()
    let replacement = ExecutionReplacement()
    let session: TranslationSession
    let replacementModule: PanelReplacementModule
    let module: PanelExecutionModule

    init(
        original: String = "original text",
        automatic: Bool = false,
        hangs: Bool = false,
        fails: Bool = false,
        systemEngine: any SystemTranslationPort = SystemTranslationEngine.disabled,
        hasConfiguredCloudProvider: Bool = true
    ) {
        settings.value.automaticallySelectTargetLanguage = automatic
        port.hangs = hangs
        port.fails = fails
        let settings = settings
        let access = access
        session = TranslationSession(
            engine: TranslationEngine(cloud: port, systemEngine: systemEngine),
            settingsForProvider: { id in
                settings.events.append("settings")
                var snapshot = settings.value
                if let id { snapshot.providerProfileID = id }
                return snapshot
            },
            recognizeImageText: { _ in .text("screenshot text") },
            deltaFlushInterval: 0
        )
        replacementModule = PanelReplacementModule(access: access, execute: replacement.execute)
        let entry = PanelEntry.text(.init(text: original, method: .forced), action: .translate)
        module = PanelExecutionModule(
            session: session,
            replacement: replacementModule,
            replacementState: replacementModule.makeState(entry: entry),
            hasConfiguredCloudProvider: { hasConfiguredCloudProvider },
            stopSpeech: {
                settings.events.append(access.isOccupied ? "stopSpeechWithLoan" : "stopSpeech")
            }
        )
        session.translate(original)
    }

    func complete() async {
        // 等会话终态，不用固定延时安排交错；交错由意图与可控替换 adapter 驱动。
        let deadline = ContinuousClock.now + .seconds(5)
        while session.phase?.content != .done, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(session.phase?.content, .done)
    }

    func newModule(original: String, state: PanelReplacementState? = nil) -> PanelExecutionModule {
        let entry = PanelEntry.text(.init(text: original, method: .forced), action: .translate)
        return PanelExecutionModule(session: session, replacement: replacementModule,
            replacementState: state ?? replacementModule.makeState(entry: entry), stopSpeech: { [settings, access] in
                settings.events.append(access.isOccupied ? "stopSpeechWithLoan" : "stopSpeech")
            })
    }
}

private final class ExecutionPort: TranslationPort, @unchecked Sendable {
    struct Call { let text: String; let action: HintAction; let settings: LLMSettings }
    private let lock = NSLock()
    private var records: [Call] = []
    private var shouldHang = false
    private var shouldFail = false
    var hangs: Bool {
        get { lock.withLock { shouldHang } }
        set { lock.withLock { shouldHang = newValue } }
    }
    var fails: Bool {
        get { lock.withLock { shouldFail } }
        set { lock.withLock { shouldFail = newValue } }
    }
    var calls: [Call] { lock.withLock { records } }
    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        lock.withLock { records.append(Call(text: text, action: action, settings: settings)) }
        let fails = fails, hangs = hangs
        return LLMStream { continuation in
            if fails { continuation.finish(throwing: LLMError(.network("failed"))); return }
            continuation.yield(.text(hangs ? "partial" : "translation"))
            if !hangs { continuation.finish() }
        }
    }
    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        try stream(text: "", action: .translate, settings: settings)
    }
}

private final class ExecutionSystemPort: SystemTranslationPort {
    private let statuses: [SystemLanguagePair: SystemTranslationPairStatus]
    private let translation: String

    init(statuses: [SystemLanguagePair: SystemTranslationPairStatus], translation: String) {
        self.statuses = statuses
        self.translation = translation
    }

    func cachedStatus(for pair: SystemLanguagePair) -> SystemTranslationPairStatus? {
        statuses[pair] ?? .unsupported
    }

    func status(for pair: SystemLanguagePair) async -> SystemTranslationPairStatus {
        statuses[pair] ?? .unsupported
    }

    func warmAvailabilityCache() async {}

    func refreshPair(_ pair: SystemLanguagePair) async -> SystemTranslationPairStatus {
        statuses[pair] ?? .unsupported
    }

    func translate(
        _ text: String,
        pair: SystemLanguagePair,
        protectMarkdownCode: Bool
    ) async throws -> SystemTranslationResult {
        SystemTranslationResult(
            text: translation,
            sourceCode: pair.sourceCode,
            targetCode: pair.targetCode,
            elapsedMilliseconds: 2
        )
    }
}
