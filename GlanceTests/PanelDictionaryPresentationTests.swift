import AppKit
import SwiftUI
import XCTest
@testable import Glance

@MainActor
class PanelPresentationTestCase: XCTestCase {
    func makePhase(
        content: TranslationSession.Phase.Content = .done,
        original: String = "hello",
        translation: String = "你好",
        action: HintAction = .translate,
        targetLanguage: TargetLanguage = .simplifiedChinese,
        engineSource: TranslationEngineSource? = nil,
        providerProfileID: UUID? = nil,
        providerProfileName: String = "默认",
        sourceLanguage: SourceLanguage? = nil,
        detectedLanguage: DetectedLanguage? = nil,
        automaticallySelectTargetLanguage: Bool = false,
        origin: TranslationSession.Origin = .capturedText,
        screenshotMode: ScreenshotTranslationMode = .localRecognition,
        recognizedCharacterCount: Int? = nil,
        image: CapturedImage? = nil,
        isThinking: Bool = false
    ) -> TranslationSession.Phase {
        TranslationSession.Phase(
            original: original,
            image: image,
            action: action,
            targetLanguage: targetLanguage,
            engineSource: engineSource,
            providerProfileID: providerProfileID,
            providerProfileName: providerProfileName,
            sourceLanguage: sourceLanguage,
            detectedLanguage: detectedLanguage,
            automaticallySelectTargetLanguage: automaticallySelectTargetLanguage,
            origin: origin,
            screenshotMode: screenshotMode,
            recognizedCharacterCount: recognizedCharacterCount,
            content: content,
            translation: translation,
            isThinking: isThinking
        )
    }

    func presentation(
        phase: TranslationSession.Phase,
        customActions: [CustomActionConfig] = [],
        providerProfiles: [ProviderProfile] = [],
        isCopied: Bool = false,
        isFavorited: Bool = false,
        speakingID: String? = nil,
        replacement: PanelReplacementStatus = .idle,
        replacementErrorMessage: String? = nil,
        favoriteErrorMessage: String? = nil,
        canReplaceOriginal: Bool = false,
        originalExpanded: Bool = false,
        systemTranslationStatus: SystemTranslationPairStatus? = nil,
        systemLanguagePair: SystemLanguagePair? = nil
    ) -> PanelPresentation {
        PanelPresentation(
            input: PanelPresentationInput(
                phase: phase,
                customActions: customActions,
                providerProfiles: providerProfiles,
                isCopied: isCopied,
                isFavorited: isFavorited,
                speakingID: speakingID,
                replacement: replacement,
                replacementErrorMessage: replacementErrorMessage,
                favoriteErrorMessage: favoriteErrorMessage,
                canReplaceOriginal: canReplaceOriginal,
                originalExpanded: originalExpanded,
                systemTranslationStatus: systemTranslationStatus,
                systemLanguagePair: systemLanguagePair
            )
        )
    }

    func makeImage() -> CapturedImage {
        CapturedImage(pngData: Data([0x89, 0x50]), pixelSize: CGSize(width: 10, height: 10))
    }
}

@MainActor
final class PanelDictionaryPresentationTests: PanelPresentationTestCase {
    func testDictionaryProjectionHidesOriginalAreaAndTogglesEnglishDefinitions() {
        let entry = LocalDictionary.Entry(
            headword: "went",
            phonetic: "went",
            tags: ["牛津核心", "柯林斯 ★★★★★", "中考", "高考"],
            chineseDefinitions: ["v. 去；走"],
            englishDefinitions: ["v. move from one place to another"],
            inflection: LocalDictionary.Inflection(lemma: "go", relation: "过去式", note: "went 是 go 的过去式")
        )
        var phase = makePhase(content: .done, original: "went", translation: "", engineSource: .localDictionary)
        phase.dictionaryEntry = entry

        let collapsed = PanelPresentation(input: PanelPresentationInput(phase: phase, englishDefinitionsExpanded: false))
        XCTAssertFalse(collapsed.showsOriginalArea, "单字词典命中隐藏重复原文行")
        XCTAssertFalse(collapsed.isEnglishDefinitionsExpanded)

        let expanded = PanelPresentation(input: PanelPresentationInput(phase: phase, englishDefinitionsExpanded: true))
        XCTAssertTrue(expanded.isEnglishDefinitionsExpanded)
    }

    func testPureLocalDictionaryResultAllowsCopySpeakFavoriteAndBlocksReplaceAndFollowUp() {
        let entry = LocalDictionary.Entry(
            headword: "apple",
            phonetic: "ˈæp.əl",
            tags: ["中考"],
            chineseDefinitions: ["n. 苹果"],
            englishDefinitions: ["n. a round fruit"],
            inflection: nil
        )
        for action in [HintAction.translate, .explain] {
            var phase = makePhase(
                content: .done, original: "apple", translation: "",
                action: action, engineSource: .localDictionary,
                detectedLanguage: DetectedLanguage(languageCode: "en", confidence: 0.3, isLowConfidence: true),
                origin: .capturedText
            )
            phase.dictionaryEntry = entry

            XCTAssertTrue(phase.isPureLocalDictionaryResult)
            XCTAssertTrue(PanelPresentation.canCopy(phase: phase))
            XCTAssertFalse(PanelPresentation.canChangeDirection(phase: phase))
            XCTAssertFalse(PanelPresentation.canReplaceOriginal(phase: phase, canReplaceSource: true))
            XCTAssertFalse(PanelPresentation.canFollowUp(phase: phase))
            XCTAssertFalse(PanelPresentation.canExecute(.replaceOriginal, phase: phase, canReplaceSource: true))
            XCTAssertFalse(PanelPresentation.canExecute(.followUp, phase: phase, canReplaceSource: true))
            XCTAssertFalse(PanelPresentation.canExecute(.targetLanguage(.english), phase: phase))
            XCTAssertFalse(PanelPresentation.canExecute(.correctSource(.japanese), phase: phase))
            XCTAssertFalse(PanelPresentation.canExecute(.automaticTarget, phase: phase))

            let rendered = presentation(phase: phase, canReplaceOriginal: true)
            XCTAssertTrue(rendered.resultActions.isEnabled)
            XCTAssertTrue(rendered.resultActions.isFavoriteEnabled)
            XCTAssertNil(rendered.resultActions.replace)
            XCTAssertNil(rendered.resultActions.followUp)
            XCTAssertEqual(rendered.directionArea?.canChangeDirection, false)
            XCTAssertEqual(rendered.directionArea?.showsLowConfidenceWarning, false)
        }
    }

    func testUnconfiguredLocalDictionaryMissExposesOpenSettingsAction() throws {
        for reason in [LocalDictionary.UnconfiguredMissReason.unrecordedWord, .unsupportedInput] {
            var phase = makePhase(content: .failed(reason.message), translation: "")
            phase.failureOffersSettings = true
            let status = try XCTUnwrap(presentation(phase: phase).statusMessages.first)
            XCTAssertEqual(status.text, reason.message)
            XCTAssertTrue(status.offersSettings)
        }

        var missingKeyPhase = makePhase(content: .failed(LLMError(.missingAPIKey).localizedDescription), translation: "")
        missingKeyPhase.failureOffersSettings = true
        XCTAssertEqual(presentation(phase: missingKeyPhase).statusMessages.first?.offersSettings, true)

        let networkPhase = makePhase(content: .failed("网络不可达"), translation: "")
        XCTAssertEqual(presentation(phase: networkPhase).statusMessages.first?.offersSettings, false)
    }

    func testHybridDictionaryAndLLMContextualExplanationPresentationAcrossStates() {
        let entry = LocalDictionary.Entry(
            headword: "bank",
            phonetic: "bæŋk",
            tags: ["中考", "高考"],
            chineseDefinitions: ["n. 银行；河岸"],
            englishDefinitions: ["n. sloping land beside a body of water"],
            inflection: nil
        )

        var pureLocalPhase = makePhase(content: .done, original: "bank", translation: "", targetLanguage: .japanese, engineSource: .localDictionary)
        pureLocalPhase.dictionaryEntry = entry
        let pureLocal = presentation(phase: pureLocalPhase)
        XCTAssertTrue(pureLocalPhase.hasDictionaryResult)
        XCTAssertEqual(pureLocalPhase.copyableText, entry.formattedSummary)
        XCTAssertEqual(pureLocalPhase.speakableOutputText, entry.formattedSummary)
        XCTAssertEqual(pureLocalPhase.speakableOutputLanguageCode, "zh-CN")
        XCTAssertEqual(pureLocal.resultActions.speakLanguageCode, "zh-CN")
        XCTAssertFalse(pureLocal.translationArea.showsLowerSection)
        XCTAssertNil(pureLocal.translationArea.sectionTitle)

        var waitingPhase = makePhase(
            content: .streaming, original: "bank", translation: "",
            targetLanguage: .japanese, providerProfileID: UUID(), providerProfileName: "OpenAI"
        )
        waitingPhase.dictionaryEntry = entry
        let waiting = presentation(phase: waitingPhase)
        XCTAssertEqual(waiting.resultActions.speakLanguageCode, "zh-CN")
        XCTAssertTrue(waiting.translationArea.showsLowerSection)
        XCTAssertEqual(waiting.translationArea.sectionTitle, "语境解释")
        XCTAssertEqual(waiting.translationArea.streamingState, .streaming)
        XCTAssertEqual(waiting.translationArea.placeholderText, "正在结合语境解释…")
        XCTAssertTrue(waiting.showsStopButton)
        XCTAssertTrue(waiting.resendingBlocked)

        var thinkingPhase = waitingPhase
        thinkingPhase.isThinking = true
        XCTAssertEqual(presentation(phase: thinkingPhase).translationArea.placeholderText, "正在思考…")

        var streamingPhase = waitingPhase
        streamingPhase.translation = "この文脈では「川岸」を指す"
        let streaming = presentation(phase: streamingPhase)
        XCTAssertEqual(streaming.resultActions.speakLanguageCode, "ja-JP")
        XCTAssertTrue(streaming.translationArea.showsLowerSection)
        XCTAssertEqual(streaming.translationArea.streamingState, .streaming)
        XCTAssertNil(streaming.translationArea.placeholderText)

        var doneTranslatePhase = streamingPhase
        doneTranslatePhase.content = .done
        doneTranslatePhase.translation = "この文脈では「川岸」を指し、overflow と共起しやすい。"
        let doneTranslate = presentation(phase: doneTranslatePhase, canReplaceOriginal: true)
        XCTAssertEqual(doneTranslatePhase.copyableText, "\(entry.formattedSummary)\n\nこの文脈では「川岸」を指し、overflow と共起しやすい。")
        XCTAssertEqual(doneTranslatePhase.speakableOutputText, "この文脈では「川岸」を指し、overflow と共起しやすい。")
        XCTAssertEqual(doneTranslate.resultActions.speakLanguageCode, "ja-JP")
        XCTAssertTrue(doneTranslate.translationArea.showsLowerSection)
        XCTAssertEqual(doneTranslate.translationArea.streamingState, .settled)
        XCTAssertTrue(doneTranslate.translationArea.isTextSelectionEnabled)
        XCTAssertTrue(doneTranslate.resultActions.isEnabled)
        XCTAssertTrue(doneTranslate.resultActions.isFavoriteEnabled)
        XCTAssertNil(doneTranslate.resultActions.replace)
        XCTAssertFalse(PanelPresentation.canReplaceOriginal(phase: doneTranslatePhase, canReplaceSource: true))

        var doneExplainPhase = doneTranslatePhase
        doneExplainPhase.action = .explain
        XCTAssertNotNil(presentation(phase: doneExplainPhase).resultActions.followUp)

        var emptyFailedPhase = waitingPhase
        emptyFailedPhase.content = .failed("网络连接中断")
        emptyFailedPhase.translation = ""
        let emptyFailed = presentation(phase: emptyFailedPhase)
        XCTAssertEqual(emptyFailedPhase.copyableText, entry.formattedSummary)
        XCTAssertEqual(emptyFailed.resultActions.speakLanguageCode, "zh-CN")
        var whitespacePhase = emptyFailedPhase
        whitespacePhase.targetLanguage = .english
        whitespacePhase.translation = "   \n"
        XCTAssertEqual(presentation(phase: whitespacePhase).resultActions.speakLanguageCode, "zh-CN")
        XCTAssertTrue(PanelPresentation.canCopy(phase: emptyFailedPhase))
        XCTAssertTrue(emptyFailed.translationArea.showsLowerSection)
        XCTAssertFalse(emptyFailed.translationArea.isTextSelectionEnabled)
        XCTAssertTrue(emptyFailed.resultActions.isEnabled)
        XCTAssertEqual(emptyFailed.statusMessages.map(\.kind), [.failed])
        XCTAssertFalse(emptyFailed.resendingBlocked)
        XCTAssertTrue(emptyFailed.isFailed)

        var failedPhase = waitingPhase
        failedPhase.content = .failed("网络连接中断")
        failedPhase.translation = "半截语境解释"
        let failed = presentation(phase: failedPhase)
        XCTAssertEqual(failedPhase.copyableText, "\(entry.formattedSummary)\n\n半截语境解释")
        XCTAssertTrue(failed.translationArea.isTextSelectionEnabled)
        XCTAssertEqual(failed.statusMessages.map(\.kind), [.failed])
        XCTAssertTrue(failed.isFailed)
    }

    func testDictionaryEnglishDefinitionsToggleUpdatesAccessibilityAcrossMotionModes() async throws {
        for reduceMotion in [false, true] {
            let hostedSession = TranslationSession(service: DictionaryOnlyStubPort(), settings: { LLMSettings(apiKey: "") })
            hostedSession.translate("apple", action: .translate)
            let entry = try XCTUnwrap(hostedSession.phase?.dictionaryEntry)
            let englishDefinition = try XCTUnwrap(entry.englishDefinitions.first)
            XCTAssertFalse(englishDefinition.isEmpty)

            let sizing = PanelSizingModule()
            let speech = PanelSpeechController()
            let panelEntry = PanelEntry.text(CapturedText(text: "apple", method: .accessibility), action: .translate)
            let replacement = PanelReplacementModule(access: ClipboardLoanAccess()) { _, _ in .failure(.selectionChanged) }
            let replacementState = replacement.makeState(entry: panelEntry)
            let actionState = PanelActionState(replacement: replacementState)
            let execution = PanelExecutionModule(
                session: hostedSession, replacement: replacement, replacementState: replacementState,
                stopSpeech: { speech.stop() }
            )
            let host = NSHostingView(
                rootView: TranslationPanelView(
                    session: hostedSession, actionState: actionState, speech: speech,
                    execution: execution, sizing: sizing, environment: PanelViewEnvironment(),
                    actions: .empty, reduceMotionOverride: reduceMotion
                )
                .frame(width: PanelSizing.initialWidth, height: PanelSizing.defaultMaxHeight)
            )
            let window = NSWindow(
                contentRect: NSRect(x: 120, y: 120, width: PanelSizing.initialWidth, height: PanelSizing.defaultMaxHeight),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            await requireSoleGlanceInstance()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()

            await waitUntil { self.nativeAccessibleElement(containing: "展开英英释义", role: .button, in: window) != nil }
            XCTAssertNil(nativeAccessibleElement(containing: "收起英英释义", role: .button, in: window))
            XCTAssertNil(nativeAccessibleElement(containing: englishDefinition, in: window))

            let expandButton = try XCTUnwrap(nativeAccessibleElement(containing: "展开英英释义", role: .button, in: window))
            XCTAssertTrue(pressNativeButton(expandButton))

            await waitUntil {
                self.nativeAccessibleElement(containing: "收起英英释义", role: .button, in: window) != nil
                    && self.nativeAccessibleElement(containing: englishDefinition, in: window) != nil
            }
            XCTAssertNil(nativeAccessibleElement(containing: "展开英英释义", role: .button, in: window))

            let collapseButton = try XCTUnwrap(nativeAccessibleElement(containing: "收起英英释义", role: .button, in: window))
            XCTAssertTrue(pressNativeButton(collapseButton))

            await waitUntil {
                self.nativeAccessibleElement(containing: "展开英英释义", role: .button, in: window) != nil
                    && self.nativeAccessibleElement(containing: englishDefinition, in: window) == nil
            }
            XCTAssertNil(nativeAccessibleElement(containing: "收起英英释义", role: .button, in: window))
            XCTAssertNil(nativeAccessibleElement(containing: englishDefinition, in: window))
        }
    }

    func testLocalDictionaryShowsContextualExplainButtonOnlyWhenCloudProviderConfigured() {
        let entry = LocalDictionary.Entry(
            headword: "bank", phonetic: "bæŋk", tags: ["中考", "高考"],
            chineseDefinitions: ["n. 银行；河岸"],
            englishDefinitions: ["n. sloping land beside a body of water"],
            inflection: nil
        )
        let cloud = ProviderProfile(name: "默认")
        var offlinePhase = makePhase(content: .done, original: "bank", translation: "", engineSource: .localDictionary)
        offlinePhase.dictionaryEntry = entry

        let configured = presentation(phase: offlinePhase, providerProfiles: [cloud])
        XCTAssertTrue(configured.resultActions.canContextualExplain)
        XCTAssertEqual(configured.resultActions.primaryAction, .contextualExplain)
        XCTAssertFalse(configured.resultActions.canRefineWithCloud)
        XCTAssertTrue(PanelPresentation.canExecute(.explainDictionaryInContext, phase: offlinePhase))
        XCTAssertFalse(PanelPresentation.canExecute(.explainDictionaryInContext, phase: offlinePhase, hasConfiguredCloudProvider: false))
        XCTAssertFalse(PanelPresentation.canExecute(.refineWithCloudLLM, phase: offlinePhase))
        XCTAssertEqual(PanelPresentation.refineIntent(for: offlinePhase, hasConfiguredCloudProvider: true), .explainDictionaryInContext)
        XCTAssertNil(PanelPresentation.refineIntent(for: offlinePhase, hasConfiguredCloudProvider: false))
        XCTAssertEqual(configured.directionArea?.canChangeDirection, true)

        let unconfigured = presentation(phase: offlinePhase, providerProfiles: [])
        XCTAssertFalse(unconfigured.resultActions.canContextualExplain)
        XCTAssertEqual(unconfigured.resultActions.primaryAction, .copyPrimary)
        XCTAssertEqual(unconfigured.directionArea?.canChangeDirection, false)

        let systemOnly = presentation(
            phase: offlinePhase, providerProfiles: [],
            systemTranslationStatus: .installed,
            systemLanguagePair: SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        )
        XCTAssertEqual(systemOnly.directionArea?.canChangeDirection, true)
        XCTAssertFalse(systemOnly.resultActions.canContextualExplain)

        var cloudContextPhase = makePhase(
            content: .done, original: "bank", translation: "此处指河岸。",
            providerProfileID: cloud.id, providerProfileName: cloud.name
        )
        cloudContextPhase.dictionaryEntry = entry
        XCTAssertFalse(presentation(phase: cloudContextPhase, providerProfiles: [cloud]).resultActions.canContextualExplain)
        XCTAssertFalse(PanelPresentation.canExecute(.explainDictionaryInContext, phase: cloudContextPhase))
    }

    func testPrimaryActionPriorityChainEnforcesSinglePrimaryCTA() {
        let cloud = ProviderProfile(name: "默认")

        let replaceableSystem = presentation(
            phase: makePhase(content: .done, engineSource: .systemTranslation),
            providerProfiles: [cloud], canReplaceOriginal: true
        ).resultActions
        if case .replace = replaceableSystem.primaryAction {
            XCTAssertTrue(replaceableSystem.canRefineWithCloud, "可替换的离线译文保留旁置云端精译")
        } else {
            XCTFail("替换原文优先级最高")
        }

        let explain = presentation(
            phase: makePhase(content: .done, action: .explain),
            providerProfiles: [cloud], canReplaceOriginal: true
        ).resultActions
        XCTAssertEqual(explain.primaryAction, .followUp)

        let readOnlySystem = presentation(
            phase: makePhase(content: .done, engineSource: .systemTranslation),
            providerProfiles: [cloud], canReplaceOriginal: false
        ).resultActions
        XCTAssertEqual(readOnlySystem.primaryAction, .refineWithCloud)

        let readOnlyCloud = presentation(
            phase: makePhase(content: .done), providerProfiles: [cloud], canReplaceOriginal: false
        ).resultActions
        XCTAssertEqual(readOnlyCloud.primaryAction, .copyPrimary)
    }
}

private struct DictionaryOnlyStubPort: TranslationPort {
    var requiresConfiguredAPIKey: Bool { true }
    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        LLMStream { $0.finish() }
    }
    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        LLMStream { $0.finish() }
    }
}
