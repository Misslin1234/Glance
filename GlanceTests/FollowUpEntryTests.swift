import XCTest
@testable import Glance

/// 追问入口准入（工单 #60）：仅文本取词与输入翻译产生的完整成功、非空内置解释提供
/// 「继续问」；呈现（按钮是否出现）与点击执行共享同一判定，旧面板迟到入口拒绝。
@MainActor
final class FollowUpEntryTests: XCTestCase {
    // MARK: - 准入矩阵

    func testAdmissionCoversOnlyCompleteBuiltInTextExplanations() {
        for origin in [TranslationSession.Origin.capturedText, .input] {
            XCTAssertTrue(
                PanelPresentation.canFollowUp(phase: makePhase(origin: origin)),
                "\(origin) 的内置解释提供追问入口"
            )
        }
        XCTAssertFalse(
            PanelPresentation.canFollowUp(phase: makePhase(origin: .screenshot, image: makeTestImage())),
            "截图取词的图片会话不提供追问"
        )
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(action: .translate)), "普通翻译不提供追问")
        let custom = HintAction.custom(CustomActionConfig(name: "总结", prompt: "Summarize the text."))
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(action: custom)), "自定义动作不提供追问")
    }

    func testAdmissionRequiresCompleteSuccessfulNonEmptyExplanation() {
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(content: .streaming)), "流式中不提供")
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(content: .detectingLanguage)))
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(content: .cancelled)), "主动停止后不提供")
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(content: .failed("网络不可达"))), "失败不提供")
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(content: .tooLong)), "超长不发送也不提供")
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(content: .languageUnrecognized)))
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(translation: "")), "空解释不提供")
        XCTAssertFalse(PanelPresentation.canFollowUp(phase: makePhase(translation: "   \n ")), "纯空白不算完整解释")
    }

    /// 呈现与准入共享：结果操作区只在准入时出现「继续问」。
    func testFollowUpButtonAppearsOnlyForAdmittedPhases() {
        let admitted = PanelPresentation(input: PanelPresentationInput(phase: makePhase()))
        let button = try? XCTUnwrap(admitted.resultActions.followUp)
        XCTAssertEqual(button?.title, "继续问")
        XCTAssertEqual(button?.accessibilityLabel, "继续问")

        let rejected = PanelPresentation(input: PanelPresentationInput(phase: makePhase(action: .translate)))
        XCTAssertNil(rejected.resultActions.followUp)
    }

    // MARK: - 点击执行

    /// 点击通过执行 interface 交接起点：原始解释的语义快照按值带走，
    /// 起点不持有 API Key（类型本身没有该字段）。
    func testExecuteHandsOverSeedFromCurrentPhase() async throws {
        let fixture = EntryFixture()
        await fixture.complete()

        XCTAssertTrue(fixture.module.execute(.followUp))
        let seed = try XCTUnwrap(fixture.seeds.first)
        XCTAssertEqual(seed.originalText, "def f():\n    return 1")
        XCTAssertEqual(seed.initialExplanation, "这是一个通俗解释。")
        XCTAssertEqual(seed.resultID, fixture.session.phase?.resultID)
        XCTAssertEqual(seed.targetLanguage, .japanese)
        XCTAssertEqual(seed.sourceLanguage, .english)
        XCTAssertEqual(seed.providerProfileID, fixture.session.phase?.providerProfileID)
        XCTAssertEqual(seed.providerProfileName, "日常解释")
        XCTAssertEqual(seed.glossary.map(\.source), ["hotkey"])
    }

    /// 旧面板迟到入口拒绝：执行 module 失效或会话已停，都不能创建错误起点。
    func testInvalidatedModuleAndStoppedSessionRejectLateEntry() async throws {
        let fixture = EntryFixture()
        await fixture.complete()
        fixture.module.invalidate()
        XCTAssertFalse(fixture.module.execute(.followUp))
        XCTAssertTrue(fixture.seeds.isEmpty, "失效的执行 module 不交接起点")

        let live = EntryFixture()
        await live.complete()
        XCTAssertTrue(live.module.execute(.followUp))
        live.session.stop()
        XCTAssertFalse(live.module.execute(.followUp), "会话已停不交接起点")
        XCTAssertEqual(live.seeds.count, 1)
    }

    /// 非准入相位点击同样拒绝（共享准入，双重保险）。
    func testExecuteRejectsNonExplainAndIncompletePhases() async throws {
        let fixture = EntryFixture(action: .translate)
        await fixture.complete()
        XCTAssertFalse(fixture.module.execute(.followUp))
        XCTAssertTrue(fixture.seeds.isEmpty)
    }

    // MARK: - 输入构造

    private func makePhase(
        content: TranslationSession.Phase.Content = .done,
        original: String = "def f():\n    return 1",
        translation: String = "f 是一个函数，返回 1。",
        action: HintAction = .explain,
        targetLanguage: TargetLanguage = .simplifiedChinese,
        providerProfileID: UUID? = UUID(),
        providerProfileName: String = "日常解释",
        sourceLanguage: SourceLanguage? = nil,
        origin: TranslationSession.Origin = .capturedText,
        image: CapturedImage? = nil
    ) -> TranslationSession.Phase {
        TranslationSession.Phase(
            original: original,
            image: image,
            action: action,
            targetLanguage: targetLanguage,
            providerProfileID: providerProfileID,
            providerProfileName: providerProfileName,
            sourceLanguage: sourceLanguage,
            detectedLanguage: nil,
            automaticallySelectTargetLanguage: false,
            origin: origin,
            content: content,
            translation: translation
        )
    }
}

/// 入口执行测试的夹具：真实译文会话 + 记录交接起点的执行 module。
@MainActor
private final class EntryFixture {
    let session: TranslationSession
    let module: PanelExecutionModule
    /// 交接记录的持有者：init 期间闭包先于 `module` 就绪， capture 它而不是 self。
    private let recorder = SeedRecorder()
    var seeds: [FollowUpSeed] { recorder.seeds }

    init(original: String = "def f():\n    return 1", action: HintAction = .explain) {
        let port = EntryPort()
        session = TranslationSession(service: port, settings: {
            var settings = LLMSettings()
            settings.providerProfileID = UUID()
            settings.providerProfileName = "日常解释"
            settings.targetLanguage = .japanese
            settings.sourceLanguage = .english
            settings.glossary = [GlossaryEntry(source: "hotkey", translation: "快捷键")]
            return settings
        }, deltaFlushInterval: 0)
        let entry = PanelEntry.text(CapturedText(text: original, method: .accessibility), action: .explain)
        let replacementModule = PanelReplacementModule(access: ClipboardLoanAccess()) { _, _ in .failure(.selectionChanged) }
        module = PanelExecutionModule(
            session: session, replacement: replacementModule,
            replacementState: replacementModule.makeState(entry: entry), stopSpeech: {},
            openFollowUp: { [recorder] seed in recorder.seeds.append(seed) }
        )
        session.translate(original, action: action, sourceLanguage: .english)
    }

    /// 等会话终态，不用固定延时安排交错。
    func complete() async {
        let deadline = ContinuousClock.now + .seconds(5)
        while session.phase?.content != .done, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(session.phase?.content, .done)
    }
}

/// 交接起点的记录盒（供 init 期间的闭包 capture）。
@MainActor
private final class SeedRecorder {
    var seeds: [FollowUpSeed] = []
}

/// 入口测试的端口替身：一句固定解释即结束。
private final class EntryPort: TranslationPort, @unchecked Sendable {
    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        LLMStream { continuation in
            Task { @MainActor in
                continuation.yield(.text("这是一个通俗解释。"))
                continuation.finish()
            }
        }
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        LLMStream { $0.finish() }
    }
}
