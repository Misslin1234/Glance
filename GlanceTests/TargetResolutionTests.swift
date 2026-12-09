import XCTest
@testable import Glance

/// 目标解析与重发准备（工单 #54，ADR-0015）：通过加深后的 TargetResolution 接口验证
/// 意图 × 上次会话相位 × 设置快照 × 检测/纠正语言 → 具体目标语言、自动模式、门禁状态及失败重试源语言纠正保留。
final class TargetResolutionTests: XCTestCase {
    private let customAction = HintAction.custom(CustomActionConfig(name: "润色", prompt: "Polish"))

    private func detected(_ language: SourceLanguage) -> DetectedLanguage {
        DetectedLanguage(languageCode: language.rawValue, confidence: 0.9, isLowConfidence: false)
    }

    /// 非「译」动作（释 / 自定义）一律非自动；显式目标照用，失败重试沿用上次目标，否则听快照默认；自定义动作清空源语言纠正。
    func testNonTranslateActionsNeverUseAutomaticAndCustomClearsSourceCorrection() {
        let snapshot = LLMSettings(
            automaticallySelectTargetLanguage: true,
            targetLanguage: .simplifiedChinese
        )
        let previousTranslate = TargetResolution.PreviousState(
            action: .translate,
            automaticallySelectTargetLanguage: true,
            targetLanguage: .japanese
        )

        let explainDefault = TargetResolution.resolve(
            intent: .default,
            action: .explain,
            previous: previousTranslate,
            snapshot: snapshot,
            sourceLanguage: .korean,
            detectedLanguage: detected(.simplifiedChinese)
        )
        XCTAssertFalse(explainDefault.usesAutomatic)
        XCTAssertEqual(explainDefault.targetLanguage, .simplifiedChinese)
        XCTAssertEqual(explainDefault.sourceLanguage, .korean, "「释」保留源语言纠正")
        XCTAssertNil(explainDefault.detectedLanguage, "非「译」动作不产出自动方向检测结果")

        let explainExplicit = TargetResolution.resolve(
            intent: .target(.english),
            action: .explain,
            previous: previousTranslate,
            snapshot: snapshot
        )
        XCTAssertFalse(explainExplicit.usesAutomatic)
        XCTAssertEqual(explainExplicit.targetLanguage, .english)

        let explainRetry = TargetResolution.resolve(
            intent: .retry,
            action: .explain,
            previous: TargetResolution.PreviousState(
                action: .explain,
                automaticallySelectTargetLanguage: false,
                targetLanguage: .japanese
            ),
            snapshot: snapshot
        )
        XCTAssertFalse(explainRetry.usesAutomatic)
        XCTAssertEqual(explainRetry.targetLanguage, .japanese, "非「译」动作失败重试沿用上次目标")

        let customPlan = TargetResolution.resolve(
            intent: .default,
            action: customAction,
            previous: previousTranslate,
            snapshot: snapshot,
            sourceLanguage: .korean
        )
        XCTAssertFalse(customPlan.usesAutomatic)
        XCTAssertNil(customPlan.sourceLanguage, "自定义动作不注入源语言纠正")
    }

    /// .default：听快照默认（首译 / 测试会话），自动方向根据中文/非中文映射为英/简中。
    func testDefaultFollowsSnapshotAndMapsAutomaticDirection() {
        let autoSnapshot = LLMSettings(
            automaticallySelectTargetLanguage: true,
            targetLanguage: .japanese
        )
        let autoChinese = TargetResolution.resolve(
            intent: .default,
            snapshot: autoSnapshot,
            detectedLanguage: detected(.simplifiedChinese)
        )
        XCTAssertTrue(autoChinese.usesAutomatic)
        XCTAssertEqual(autoChinese.targetLanguage, .english)
        XCTAssertEqual(autoChinese.content(characterCount: 10), .streaming)

        let autoUnrecognized = TargetResolution.resolve(
            intent: .default,
            snapshot: autoSnapshot,
            detectedLanguage: nil
        )
        XCTAssertTrue(autoUnrecognized.usesAutomatic)
        XCTAssertEqual(autoUnrecognized.targetLanguage, .japanese, "未识别语言时暂保快照默认并进入待选方向")
        XCTAssertEqual(autoUnrecognized.content(characterCount: 10), .languageUnrecognized)

        let fixedSnapshot = LLMSettings(
            automaticallySelectTargetLanguage: false,
            targetLanguage: .japanese
        )
        let fixedPlan = TargetResolution.resolve(
            intent: .default,
            snapshot: fixedSnapshot,
            detectedLanguage: detected(.simplifiedChinese)
        )
        XCTAssertFalse(fixedPlan.usesAutomatic)
        XCTAssertEqual(fixedPlan.targetLanguage, .japanese)
    }

    /// .target：固定该语言，自动关闭（中↔英、菜单选目标）。
    func testExplicitTargetDisablesAutomatic() {
        let snapshot = LLMSettings(
            automaticallySelectTargetLanguage: true,
            targetLanguage: .simplifiedChinese
        )
        let plan = TargetResolution.resolve(
            intent: .target(.japanese),
            snapshot: snapshot,
            detectedLanguage: detected(.simplifiedChinese)
        )
        XCTAssertFalse(plan.usesAutomatic)
        XCTAssertEqual(plan.targetLanguage, .japanese)
        XCTAssertEqual(plan.content(characterCount: 10), .streaming)
    }

    /// .automatic：显式自动（选自动档 / 输入翻译自动档），即使快照关闭自动也按检测语言解析目标。
    func testExplicitAutomaticAndDelayedVisionRecognition() {
        let snapshot = LLMSettings(
            automaticallySelectTargetLanguage: false,
            targetLanguage: .japanese
        )
        let initial = TargetResolution.resolve(intent: .automatic, snapshot: snapshot)
        XCTAssertTrue(initial.usesAutomatic)
        XCTAssertEqual(initial.content(), .languageUnrecognized)

        let recognized = initial.applying(recognizedLanguage: detected(.english))
        XCTAssertEqual(recognized.targetLanguage, .simplifiedChinese)
        XCTAssertEqual(recognized.content(characterCount: 20), .streaming)
        XCTAssertEqual(recognized.content(characterCount: TranslationSession.maxCharacters), .streaming)
        XCTAssertEqual(recognized.content(characterCount: TranslationSession.maxCharacters + 1), .tooLong)
    }

    /// .inherit 的粘性：上次是「译」→ 目标与自动都沿上次（重译 / 纠正 / 换服务）。
    func testInheritSticksToLastTranslate() {
        let fixedSnapshot = LLMSettings(
            automaticallySelectTargetLanguage: false,
            targetLanguage: .simplifiedChinese
        )
        let previousAuto = TargetResolution.PreviousState(
            action: .translate,
            automaticallySelectTargetLanguage: true,
            targetLanguage: .simplifiedChinese
        )
        let stickyAuto = TargetResolution.resolve(
            intent: .inherit,
            previous: previousAuto,
            snapshot: fixedSnapshot,
            detectedLanguage: detected(.traditionalChinese)
        )
        XCTAssertTrue(stickyAuto.usesAutomatic)
        XCTAssertEqual(stickyAuto.targetLanguage, .english)

        let autoSnapshot = LLMSettings(
            automaticallySelectTargetLanguage: true,
            targetLanguage: .simplifiedChinese
        )
        let previousFixed = TargetResolution.PreviousState(
            action: .translate,
            automaticallySelectTargetLanguage: false,
            targetLanguage: .english
        )
        let stickyFixed = TargetResolution.resolve(
            intent: .inherit,
            previous: previousFixed,
            snapshot: autoSnapshot,
            detectedLanguage: detected(.english)
        )
        XCTAssertFalse(stickyFixed.usesAutomatic)
        XCTAssertEqual(stickyFixed.targetLanguage, .english)
    }

    /// .inherit 的换动作重解析：上次不是「译」（释 / 自定义切回「译」）→ 听快照。
    func testInheritAfterActionSwitchFollowsSnapshot() {
        let previousExplain = TargetResolution.PreviousState(
            action: .explain,
            automaticallySelectTargetLanguage: false,
            targetLanguage: .english
        )
        let fixedSnapshot = LLMSettings(
            automaticallySelectTargetLanguage: false,
            targetLanguage: .japanese
        )
        let switchedToFixed = TargetResolution.resolve(
            intent: .inherit,
            action: .translate,
            previous: previousExplain,
            snapshot: fixedSnapshot,
            detectedLanguage: detected(.simplifiedChinese)
        )
        XCTAssertFalse(switchedToFixed.usesAutomatic)
        XCTAssertEqual(switchedToFixed.targetLanguage, .japanese)

        let autoSnapshot = LLMSettings(
            automaticallySelectTargetLanguage: true,
            targetLanguage: .japanese
        )
        let switchedToAuto = TargetResolution.resolve(
            intent: .inherit,
            action: .translate,
            previous: previousExplain,
            snapshot: autoSnapshot,
            detectedLanguage: detected(.simplifiedChinese)
        )
        XCTAssertTrue(switchedToAuto.usesAutomatic)
        XCTAssertEqual(switchedToAuto.targetLanguage, .english)
    }

    /// 重发准备：未完成相位将 .inherit 转为 .retry；已完成相位同样保留用户手动指定的源语言，仅在显式 .automatic 时恢复自动检测。
    func testPrepareResendPreservesManualSourceCorrectionUntilAutomaticReset() {
        let failedPhase = TranslationSession.Phase(
            original: "hello",
            action: .explain,
            targetLanguage: .japanese,
            sourceLanguage: .korean,
            content: .failed("error"),
            translation: ""
        )
        let retryPlan = TargetResolution.prepareResend(from: failedPhase)
        XCTAssertEqual(
            retryPlan,
            TargetResolution.ResendPlan(
                action: .explain,
                intent: .retry,
                sourceLanguage: .korean,
                providerProfileID: nil,
                screenshotMode: .localRecognition
            )
        )

        let donePhase = TranslationSession.Phase(
            original: "hello",
            action: .translate,
            targetLanguage: .simplifiedChinese,
            sourceLanguage: .korean,
            content: .done,
            translation: "你好"
        )
        let normalResend = TargetResolution.prepareResend(from: donePhase)
        XCTAssertEqual(
            normalResend,
            TargetResolution.ResendPlan(
                action: .translate,
                intent: .inherit,
                sourceLanguage: .korean,
                providerProfileID: nil,
                screenshotMode: .localRecognition
            )
        )

        let automaticReset = TargetResolution.prepareResend(from: donePhase, sourceIntent: .automatic)
        XCTAssertEqual(
            automaticReset,
            TargetResolution.ResendPlan(
                action: .translate,
                intent: .inherit,
                sourceLanguage: nil,
                providerProfileID: nil,
                screenshotMode: .localRecognition
            )
        )

        let screenshotPhase = TranslationSession.Phase(
            original: "",
            action: .translate,
            targetLanguage: .simplifiedChinese,
            origin: .screenshot,
            screenshotMode: .vision,
            content: .done,
            translation: "你好"
        )
        XCTAssertNil(
            TargetResolution.prepareResend(from: screenshotPhase, screenshotMode: .vision),
            "截图面板重复选择当前已启用方式不触发重发"
        )
    }

    func testLocalLanguageDetectorKeepsEnglishWhenParagraphQuotesSingleJapaneseOrKoreanWord() {
        let englishWithKana = "In this technical essay we explain how the Japanese particle の works alongside modern layout engines."
        XCTAssertEqual(LocalLanguageDetector.detect(englishWithKana)?.languageCode, SourceLanguage.english.rawValue)

        let englishWithHangul = "This localization guide explains how the Korean greeting 안녕 appears in product onboarding screens."
        XCTAssertEqual(LocalLanguageDetector.detect(englishWithHangul)?.languageCode, SourceLanguage.english.rawValue)

        XCTAssertEqual(LocalLanguageDetector.detect("APIを使う")?.languageCode, SourceLanguage.japanese.rawValue)
        XCTAssertEqual(LocalLanguageDetector.detect("SwiftUI 한글")?.languageCode, SourceLanguage.korean.rawValue)
    }
}
