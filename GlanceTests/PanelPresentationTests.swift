import AppKit
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class PanelPresentationTests: PanelPresentationTestCase {
    func testDoneAndFailedContentUnblockResendingWhileInFlightBlocks() {
        XCTAssertFalse(presentation(phase: makePhase(content: .done)).resendingBlocked)

        for content: TranslationSession.Phase.Content in [.streaming, .detectingLanguage, .tooLong, .languageUnrecognized] {
            XCTAssertTrue(presentation(phase: makePhase(content: content)).resendingBlocked, "\(content) 应禁用重发")
        }

        let failed = presentation(phase: makePhase(content: .failed("网络不可达")))
        XCTAssertFalse(failed.resendingBlocked)
        XCTAssertTrue(failed.isFailed)
    }

    func testProviderSubmenuRequiresAnotherProfileAndDisablesCurrent() {
        let current = ProviderProfile(name: "默认")
        let other = ProviderProfile(name: "备用")

        XCTAssertNil(presentation(phase: makePhase(providerProfileID: current.id), providerProfiles: []).providerSubmenuTitle)
        XCTAssertNil(presentation(phase: makePhase(providerProfileID: current.id), providerProfiles: [current]).providerSubmenuTitle)

        let rendered = presentation(phase: makePhase(providerProfileID: current.id), providerProfiles: [current, other])
        XCTAssertEqual(rendered.providerSubmenuTitle, "换服务重译")
        XCTAssertEqual(rendered.providerItems, [
            .init(id: current.id, name: "默认", isCurrent: true),
            .init(id: other.id, name: "备用", isCurrent: false),
        ])

        let noCurrent = presentation(phase: makePhase(providerProfileID: nil), providerProfiles: [current])
        XCTAssertEqual(noCurrent.providerItems, [.init(id: current.id, name: "默认", isCurrent: false)])

        let failed = presentation(phase: makePhase(content: .failed("网络不可达"), providerProfileID: current.id), providerProfiles: [current, other])
        XCTAssertEqual(failed.providerSubmenuTitle, "换服务重试")
    }

    func testScreenshotAndTextActionGating() {
        let configured = CustomActionConfig(name: "润色", prompt: "polish")
        let draft = CustomActionConfig(name: "半填", prompt: "")

        let image = presentation(
            phase: makePhase(origin: .screenshot, screenshotMode: .localRecognition, image: makeImage()),
            customActions: [configured]
        )
        XCTAssertTrue(image.configuredCustomActions.isEmpty)
        XCTAssertTrue(image.canChangeScreenshotMode)

        for state: TranslationSession.Phase.Content in [.streaming, .detectingLanguage, .tooLong, .languageUnrecognized, .failed("boom")] {
            let active = presentation(phase: makePhase(content: state, origin: .screenshot, screenshotMode: .vision, image: makeImage()))
            XCTAssertTrue(active.canChangeScreenshotMode, "\(state) 下仍允许手动切换截图取词方式")
        }

        let text = presentation(phase: makePhase(action: .translate), customActions: [configured, draft])
        XCTAssertEqual(text.configuredCustomActions, [configured], "草稿不进菜单")
        XCTAssertFalse(text.canChangeScreenshotMode)
    }

    func testDirectionAreaGatingAndRecognitionStates() {
        XCTAssertNotNil(presentation(phase: makePhase(action: .translate)).directionArea)
        XCTAssertNotNil(presentation(phase: makePhase(action: .explain)).directionArea)
        XCTAssertNil(presentation(phase: makePhase(action: .custom(CustomActionConfig(name: "润色", prompt: "polish")))).directionArea)

        for content: TranslationSession.Phase.Content in [.streaming, .detectingLanguage, .tooLong] {
            XCTAssertEqual(presentation(phase: makePhase(content: content)).directionArea?.canChangeDirection, false)
        }
        for content: TranslationSession.Phase.Content in [.done, .failed("x"), .languageUnrecognized] {
            XCTAssertEqual(presentation(phase: makePhase(content: content)).directionArea?.canChangeDirection, true)
        }

        let detecting = presentation(phase: makePhase(content: .detectingLanguage)).directionArea
        XCTAssertEqual(detecting?.recognitionSummary, "正在识别原文语言")
        XCTAssertEqual(detecting?.showsLowConfidenceWarning, false)

        let normal = presentation(phase: makePhase(detectedLanguage: DetectedLanguage(languageCode: "en", confidence: 0.9, isLowConfidence: false))).directionArea
        XCTAssertEqual(normal?.recognitionSummary, "识别为英语")
        XCTAssertEqual(normal?.showsLowConfidenceWarning, false)

        let low = presentation(phase: makePhase(detectedLanguage: DetectedLanguage(languageCode: "en", confidence: 0.3, isLowConfidence: true))).directionArea
        XCTAssertEqual(low?.recognitionSummary, "识别为英语，置信度较低")
        XCTAssertEqual(low?.showsLowConfidenceWarning, true)

        let corrected = presentation(phase: makePhase(detectedLanguage: .corrected(.simplifiedChinese))).directionArea
        XCTAssertEqual(corrected?.recognitionSummary, "已指定为简体中文")
        XCTAssertEqual(corrected?.showsLowConfidenceWarning, false)

        let unrecognized = presentation(phase: makePhase()).directionArea
        XCTAssertEqual(unrecognized?.recognitionSummary, "无法识别原文语言")
        XCTAssertEqual(unrecognized?.sourceMenuLabel, "自动检测")
        XCTAssertEqual(unrecognized?.targetMenuLabel, "简体中文")
        XCTAssertEqual(unrecognized?.showsTargetAutoItem, true)

        let specified = presentation(phase: makePhase(sourceLanguage: .japanese)).directionArea
        XCTAssertEqual(specified?.sourceMenuLabel, "日语")
        XCTAssertEqual(presentation(phase: makePhase(action: .explain)).directionArea?.showsTargetAutoItem, false)
    }

    func testResultActionsEnablementCopySpeakFavoriteAndReplaceGates() {
        XCTAssertTrue(presentation(phase: makePhase(content: .done)).resultActions.isEnabled)
        XCTAssertFalse(presentation(phase: makePhase(content: .streaming)).resultActions.isEnabled)
        XCTAssertFalse(presentation(phase: makePhase(content: .done, translation: "")).resultActions.isEnabled)
        XCTAssertTrue(presentation(phase: makePhase(content: .cancelled)).resultActions.isEnabled)
        XCTAssertFalse(presentation(phase: makePhase(content: .cancelled)).resultActions.isFavoriteEnabled)

        XCTAssertTrue(PanelPresentation.canCopy(phase: makePhase(content: .done)))
        XCTAssertTrue(PanelPresentation.canCopy(phase: makePhase(content: .cancelled, translation: "半截译文")))
        XCTAssertTrue(PanelPresentation.canCopy(phase: makePhase(content: .failed("模型输出已达输出长度上限，译文未完成"), translation: "半截译文")))
        XCTAssertFalse(PanelPresentation.canCopy(phase: makePhase(content: .done, translation: "")))
        XCTAssertFalse(PanelPresentation.canCopy(phase: makePhase(content: .failed("网络不可达"), translation: "")))
        for content: TranslationSession.Phase.Content in [.streaming, .detectingLanguage, .tooLong, .languageUnrecognized] {
            XCTAssertFalse(PanelPresentation.canCopy(phase: makePhase(content: content)))
        }

        let copyActions = presentation(phase: makePhase(), isCopied: true).resultActions
        XCTAssertTrue(copyActions.isCopied)
        XCTAssertEqual(copyActions.copyTitle, "复制译文")
        XCTAssertEqual(presentation(phase: makePhase(action: .explain)).resultActions.copyTitle, "复制结果")

        let speaking = presentation(phase: makePhase(targetLanguage: .english), speakingID: PanelPresentation.translationSpeechID).resultActions
        XCTAssertTrue(speaking.isSpeaking)
        XCTAssertEqual(speaking.speakLanguageCode, "en-US")
        XCTAssertEqual(speaking.speakHelp, "朗读译文")
        XCTAssertFalse(presentation(phase: makePhase(), speakingID: PanelPresentation.originalSpeechID).resultActions.isSpeaking)
        XCTAssertEqual(presentation(phase: makePhase(action: .explain)).resultActions.speakHelp, "朗读内容")

        XCTAssertFalse(presentation(phase: makePhase()).resultActions.isFavorited)
        XCTAssertTrue(presentation(phase: makePhase(), isFavorited: true).resultActions.isFavorited)

        let state = PanelFavoriteState()
        let resultID = UUID()
        let favoriteID = UUID()
        XCTAssertNil(state.matchingFavoriteID(currentResultID: resultID))
        state.set(favoriteID: favoriteID, resultID: resultID)
        XCTAssertEqual(state.matchingFavoriteID(currentResultID: resultID), favoriteID)
        XCTAssertNil(state.matchingFavoriteID(currentResultID: UUID()))
        state.clear()
        XCTAssertNil(state.matchingFavoriteID(currentResultID: resultID))

        XCTAssertNotNil(presentation(phase: makePhase(), canReplaceOriginal: true).resultActions.replace)
        XCTAssertNil(presentation(phase: makePhase()).resultActions.replace)
        XCTAssertNil(presentation(phase: makePhase(origin: .input), canReplaceOriginal: true).resultActions.replace)
        XCTAssertNil(presentation(phase: makePhase(origin: .screenshot, image: makeImage()), canReplaceOriginal: true).resultActions.replace)
        XCTAssertNil(presentation(phase: makePhase(action: .explain), canReplaceOriginal: true).resultActions.replace)
        XCTAssertNil(presentation(phase: makePhase(action: .custom(CustomActionConfig(name: "润色", prompt: "polish"))), canReplaceOriginal: true).resultActions.replace)
    }

    func testReplaceOriginalButtonStates() {
        let phase = makePhase()
        let idle = presentation(phase: phase, canReplaceOriginal: true).resultActions.replace
        XCTAssertEqual(idle?.title, "替换")
        XCTAssertEqual(idle?.isDisabled, false)
        XCTAssertEqual(idle?.accessibilityLabel, "替换原文")

        let working = presentation(phase: phase, replacement: .working, canReplaceOriginal: true).resultActions.replace
        XCTAssertEqual(working?.title, "替换")
        XCTAssertEqual(working?.isDisabled, true)

        let success = presentation(phase: phase, replacement: .replaced(showsSuccess: true), canReplaceOriginal: true).resultActions.replace
        XCTAssertEqual(success?.title, "已替换")
        XCTAssertEqual(success?.isDisabled, true)
        XCTAssertEqual(success?.accessibilityLabel, "已替换")

        let settled = presentation(phase: phase, replacement: .replaced(showsSuccess: false), canReplaceOriginal: true).resultActions.replace
        XCTAssertEqual(settled?.title, "✓")
        XCTAssertEqual(settled?.isDisabled, true)
        XCTAssertEqual(settled?.accessibilityLabel, "已替换")

        let blindSent = presentation(
            phase: phase, replacement: .replaced(showsSuccess: true, verified: false), canReplaceOriginal: true
        ).resultActions.replace
        XCTAssertEqual(blindSent?.title, "已粘贴")
        XCTAssertEqual(blindSent?.isDisabled, true)
        XCTAssertEqual(blindSent?.accessibilityLabel, "已发送粘贴")

        let blindSettled = presentation(
            phase: phase, replacement: .replaced(showsSuccess: false, verified: false), canReplaceOriginal: true
        ).resultActions.replace
        XCTAssertEqual(blindSettled?.title, "✓")
        XCTAssertEqual(blindSettled?.accessibilityLabel, "已发送粘贴")

        for nonReady in [
            makePhase(content: .streaming, translation: "部分译文"),
            makePhase(content: .cancelled, translation: "半截译文"),
            makePhase(content: .failed("网络不可达"), translation: "保留半截"),
            makePhase(content: .done, translation: " \n "),
        ] {
            XCTAssertEqual(presentation(phase: nonReady, canReplaceOriginal: true).resultActions.replace?.isDisabled, true)
        }
    }

    func testStatusMessagesPerContentCaseAndErrorStacking() {
        XCTAssertEqual(presentation(phase: makePhase(content: .done)).statusMessages, [])

        XCTAssertEqual(
            presentation(phase: makePhase(content: .detectingLanguage, origin: .screenshot, screenshotMode: .localRecognition)).statusMessages,
            [.init(kind: .detectingLanguage, text: "正在本地识别截图文字…", iconName: "text.magnifyingglass", isWarning: false)]
        )
        XCTAssertEqual(
            presentation(phase: makePhase(content: .detectingLanguage, origin: .screenshot, screenshotMode: .vision)).statusMessages,
            [.init(kind: .detectingLanguage, text: "正在本地识别截图中的文字语言…", iconName: "text.magnifyingglass", isWarning: false)]
        )
        XCTAssertEqual(
            presentation(phase: makePhase(content: .languageUnrecognized)).statusMessages,
            [.init(kind: .languageUnrecognized, text: "未能识别语言，请手动选择目标语言")]
        )

        let textCount = TranslationSession.maxCharacters + 1
        XCTAssertEqual(
            presentation(phase: makePhase(content: .tooLong, original: String(repeating: "好", count: textCount), translation: "")).statusMessages,
            [.init(kind: .tooLong, text: "文本过长（\(textCount) 字符，上限 \(TranslationSession.maxCharacters)），未发送翻译")]
        )

        let recognizedCount = TranslationSession.maxCharacters + 5
        let screenshotTooLong = makePhase(
            content: .tooLong, original: "", translation: "",
            origin: .screenshot, screenshotMode: .localRecognition,
            recognizedCharacterCount: recognizedCount, image: makeImage()
        )
        XCTAssertEqual(
            presentation(phase: screenshotTooLong).statusMessages,
            [.init(kind: .tooLong, text: "截图识别文字过长（\(recognizedCount) 字符，上限 \(TranslationSession.maxCharacters)），未发送翻译；可切换为「模型看图」")]
        )

        let stacked = presentation(
            phase: makePhase(content: .failed("网络不可达")),
            replacementErrorMessage: "替换失败：无法定位原文",
            favoriteErrorMessage: "收藏失败，请稍后重试"
        ).statusMessages
        XCTAssertEqual(stacked, [
            .init(kind: .failed, text: "网络不可达"),
            .init(kind: .replacementError, text: "替换失败：无法定位原文"),
            .init(kind: .favoriteError, text: "收藏失败，请稍后重试"),
        ])
    }

    func testTranslationAreaStreamingStatePlaceholderAndSelection() {
        let streaming = presentation(phase: makePhase(content: .streaming, translation: "")).translationArea
        XCTAssertEqual(streaming.streamingState, .streaming)
        XCTAssertEqual(streaming.placeholderText, "翻译中…")
        XCTAssertFalse(streaming.isTextSelectionEnabled)

        XCTAssertEqual(presentation(phase: makePhase(content: .streaming, translation: "", action: .explain)).translationArea.placeholderText, "解释中…")
        let custom = CustomActionConfig(name: "润色", prompt: "polish")
        XCTAssertEqual(presentation(phase: makePhase(content: .streaming, translation: "", action: .custom(custom))).translationArea.placeholderText, "处理中…")

        for action in [HintAction.translate, .explain, .custom(custom)] {
            let thinkingArea = presentation(phase: makePhase(content: .streaming, translation: "", action: action, isThinking: true)).translationArea
            XCTAssertEqual(thinkingArea.streamingState, .streaming)
            XCTAssertEqual(thinkingArea.placeholderText, "正在思考…")
            XCTAssertFalse(thinkingArea.isTextSelectionEnabled)
        }

        let partial = presentation(phase: makePhase(content: .streaming, translation: "你")).translationArea
        XCTAssertEqual(partial.streamingState, .streaming)
        XCTAssertNil(partial.placeholderText)

        let done = presentation(phase: makePhase(content: .done)).translationArea
        XCTAssertEqual(done.streamingState, .settled)
        XCTAssertNil(done.placeholderText)
        XCTAssertTrue(done.isTextSelectionEnabled)

        let cancelled = presentation(phase: makePhase(content: .cancelled, translation: "半截译文"))
        XCTAssertEqual(cancelled.statusMessages.map(\.kind), [.cancelled])
        XCTAssertTrue(cancelled.translationArea.isTextSelectionEnabled)
        XCTAssertFalse(cancelled.resendingBlocked)
        XCTAssertEqual(cancelled.translationArea.streamingState, .settled)
        XCTAssertEqual(cancelled.directionArea?.canChangeDirection, true)

        let partialFailed = presentation(phase: makePhase(content: .failed("模型输出已达输出长度上限，译文未完成"), translation: "已收到的半截译文"))
        XCTAssertTrue(partialFailed.translationArea.isTextSelectionEnabled)
        XCTAssertTrue(partialFailed.resultActions.isEnabled)
        XCTAssertFalse(partialFailed.resultActions.isFavoriteEnabled)
        XCTAssertFalse(partialFailed.resendingBlocked)
        XCTAssertTrue(partialFailed.isFailed)

        let emptyFailed = presentation(phase: makePhase(content: .failed("只返回思考内容，未产生译文"), translation: ""))
        XCTAssertFalse(emptyFailed.translationArea.isTextSelectionEnabled)
        XCTAssertFalse(emptyFailed.resultActions.isEnabled)
        XCTAssertFalse(emptyFailed.resendingBlocked)
    }

    func testOriginalAreaAndSpeechLanguagePriority() {
        let text = presentation(phase: makePhase())
        XCTAssertTrue(text.showsOriginalArea)
        XCTAssertTrue(text.isOriginalSpeechEnabled)
        XCTAssertNil(text.originalSpeechLanguageCode)

        XCTAssertFalse(presentation(phase: makePhase(original: "", origin: .screenshot, image: makeImage())).showsOriginalArea)
        XCTAssertFalse(presentation(phase: makePhase(original: "", origin: .screenshot, screenshotMode: .vision, image: makeImage())).showsOriginalArea)

        XCTAssertTrue(presentation(phase: makePhase(), speakingID: PanelPresentation.originalSpeechID).isOriginalSpeaking)
        XCTAssertEqual(presentation(phase: makePhase(sourceLanguage: .japanese)).originalSpeechLanguageCode, "ja-JP")

        for (rawCode, expectedVoiceCode) in [("en", "en-US"), ("zh-Hant", "zh-TW"), ("zh-Hans", "zh-CN"), ("ja", "ja-JP"), ("ko", "ko-KR"), ("fr", "fr")] {
            let lang = DetectedLanguage(languageCode: rawCode, confidence: 0.9, isLowConfidence: false)
            XCTAssertEqual(presentation(phase: makePhase(detectedLanguage: lang)).originalSpeechLanguageCode, expectedVoiceCode, rawCode)
        }

        XCTAssertFalse(presentation(phase: makePhase(content: .streaming)).isOriginalSpeechEnabled)
        XCTAssertFalse(presentation(phase: makePhase(content: .detectingLanguage)).isOriginalSpeechEnabled)
        XCTAssertFalse(presentation(phase: makePhase(content: .done, original: "")).isOriginalSpeechEnabled)
        for content: TranslationSession.Phase.Content in [.done, .cancelled, .failed("网络不可达"), .languageUnrecognized, .tooLong] {
            XCTAssertTrue(presentation(phase: makePhase(content: content)).isOriginalSpeechEnabled)
        }

        let pinned = PanelPresentation(input: PanelPresentationInput(phase: makePhase(), isOriginalCopied: true, isPinned: true))
        XCTAssertTrue(pinned.isPinned)
        XCTAssertTrue(pinned.isOriginalCopied)
        XCTAssertTrue(presentation(phase: makePhase(content: .streaming)).showsStopButton)
        XCTAssertTrue(presentation(phase: makePhase(content: .detectingLanguage)).showsStopButton)
        XCTAssertFalse(presentation(phase: makePhase(content: .done)).showsStopButton)
    }

    func testCanExecuteUnifiesQuickBarAndDirectionAdmission() {
        let doneTranslate = makePhase(content: .done, action: .translate)
        XCTAssertTrue(PanelPresentation.canExecute(.resend, phase: doneTranslate))
        XCTAssertFalse(PanelPresentation.canExecute(.resend, phase: doneTranslate, replacement: .working))
        XCTAssertFalse(PanelPresentation.canExecute(.changeAction(.translate), phase: doneTranslate))
        XCTAssertTrue(PanelPresentation.canExecute(.changeAction(.explain), phase: doneTranslate))
        XCTAssertTrue(PanelPresentation.canExecute(.automaticTarget, phase: doneTranslate))

        let doneExplain = makePhase(content: .done, action: .explain)
        XCTAssertFalse(PanelPresentation.canExecute(.automaticTarget, phase: doneExplain))
        XCTAssertTrue(PanelPresentation.canExecute(.followUp, phase: doneExplain))

        let unrecognized = makePhase(content: .languageUnrecognized, automaticallySelectTargetLanguage: true)
        XCTAssertFalse(PanelPresentation.canExecute(.resend, phase: unrecognized))
        XCTAssertTrue(PanelPresentation.canExecute(.targetLanguage(.english), phase: unrecognized))
        XCTAssertTrue(PanelPresentation.canExecute(.correctSource(.japanese), phase: unrecognized))
    }

    func testStreamingWaitLabelAndMotionHonorReduceMotion() {
        XCTAssertEqual(StreamingWaitLabel.opacity(isAnimating: false, dimmed: false), 1.0)
        XCTAssertEqual(StreamingWaitLabel.opacity(isAnimating: false, dimmed: true), 1.0)
        XCTAssertEqual(StreamingWaitLabel.opacity(isAnimating: true, dimmed: false), 1.0)
        XCTAssertEqual(StreamingWaitLabel.opacity(isAnimating: true, dimmed: true), 0.5)
        XCTAssertNil(DesignTokens.Motion.easeOut(0.14, reduceMotion: true))
        XCTAssertEqual(DesignTokens.Motion.easeOut(0.14, reduceMotion: false), .timingCurve(0.22, 1, 0.36, 1, duration: 0.14))
    }

    func testStableSlotTextLocksWidthAcrossControlCandidates() {
        let cases: [(candidates: [String], alignment: Alignment, font: Font)] = [
            (["复制译文", "已复制"], .leading, .system(size: DesignTokens.Typography.chrome)),
            (["复制结果", "已复制"], .leading, .system(size: DesignTokens.Typography.chrome)),
            (["替换", "已替换", "✓"], .center, .system(size: DesignTokens.Typography.chrome, weight: .medium)),
            (["钉住", "已钉住"], .leading, .system(size: DesignTokens.Typography.chrome + 1, weight: .medium)),
            (["展开英英释义", "收起英英释义"], .center, .system(size: DesignTokens.Typography.chrome, weight: .medium)),
        ]
        for testCase in cases {
            let widths = testCase.candidates.map { candidate in
                let host = NSHostingView(
                    rootView: PanelStableSlotText(text: candidate, candidates: testCase.candidates, alignment: testCase.alignment, reduceMotion: false)
                        .font(testCase.font)
                )
                host.layoutSubtreeIfNeeded()
                return host.fittingSize.width
            }
            XCTAssertGreaterThan(widths[0], 0)
            for width in widths {
                XCTAssertEqual(width, widths[0], accuracy: 0.001)
            }
        }
    }

    func testStableSlotTextHidesInactiveCandidatesFromAccessibility() async {
        let candidates = ["复制译文", "已复制"]
        let host = NSHostingView(
            rootView: PanelStableSlotText(text: "复制译文", candidates: candidates, alignment: .leading, reduceMotion: false)
                .font(.system(size: DesignTokens.Typography.chrome))
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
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
        await waitUntil { self.nativeAccessibleElement(containing: "复制译文", in: window) != nil }

        XCTAssertNotNil(nativeAccessibleElement(containing: "复制译文", in: window))
        XCTAssertNil(nativeAccessibleElement(containing: "已复制", in: window))

        host.rootView = PanelStableSlotText(text: "已复制", candidates: candidates, alignment: .leading, reduceMotion: false)
            .font(.system(size: DesignTokens.Typography.chrome))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        await waitUntil { self.nativeAccessibleElement(containing: "已复制", in: window) != nil }

        XCTAssertNotNil(nativeAccessibleElement(containing: "已复制", in: window))
        XCTAssertNil(nativeAccessibleElement(containing: "复制译文", in: window))
    }

    func testSystemTranslationShowsLocalBadgeRefineButtonAndClickableCloudProviders() {
        let primary = ProviderProfile(name: "默认")
        let backup = ProviderProfile(name: "备用")
        let phase = makePhase(content: .done, original: "hello world", translation: "你好世界", engineSource: .systemTranslation)

        let rendered = presentation(phase: phase, providerProfiles: [primary, backup])
        XCTAssertEqual(rendered.providerProfileName, "本地翻译")
        XCTAssertEqual(rendered.providerItems, [
            .init(id: primary.id, name: "默认", isCurrent: false),
            .init(id: backup.id, name: "备用", isCurrent: false),
        ])
        XCTAssertTrue(rendered.resultActions.canRefineWithCloud)
        XCTAssertEqual(rendered.resultActions.primaryAction, .refineWithCloud)
        XCTAssertTrue(PanelPresentation.canExecute(.refineWithCloudLLM, phase: phase))
        XCTAssertFalse(PanelPresentation.canExecute(.refineWithCloudLLM, phase: phase, hasConfiguredCloudProvider: false))
        XCTAssertEqual(PanelPresentation.refineIntent(for: phase, hasConfiguredCloudProvider: true), .refineWithCloudLLM)
        XCTAssertNil(PanelPresentation.refineIntent(for: phase, hasConfiguredCloudProvider: false))

        XCTAssertFalse(presentation(phase: phase, providerProfiles: []).resultActions.canRefineWithCloud)
        XCTAssertFalse(presentation(phase: makePhase(content: .done, engineSource: .localDictionary), providerProfiles: [primary]).resultActions.canRefineWithCloud)
        XCTAssertFalse(presentation(phase: makePhase(content: .streaming, engineSource: .systemTranslation), providerProfiles: [primary]).resultActions.canRefineWithCloud)
    }

    func testDownloadLocalPackItemAppearsEvenWithSingleCloudProvider() {
        let onlyCloud = ProviderProfile(name: "默认")
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let cloudPhase = makePhase(content: .done, action: .translate, providerProfileID: onlyCloud.id, providerProfileName: onlyCloud.name)

        let rendered = presentation(phase: cloudPhase, providerProfiles: [onlyCloud], systemTranslationStatus: .supportedNotInstalled, systemLanguagePair: pair)
        XCTAssertNil(rendered.providerSubmenuTitle)
        XCTAssertEqual(rendered.downloadLocalPackPair, pair)

        XCTAssertNil(presentation(phase: cloudPhase, providerProfiles: [onlyCloud], systemTranslationStatus: .installed, systemLanguagePair: pair).downloadLocalPackPair)
        XCTAssertNil(presentation(phase: makePhase(content: .done, action: .explain, providerProfileID: onlyCloud.id), providerProfiles: [onlyCloud], systemTranslationStatus: .supportedNotInstalled, systemLanguagePair: pair).downloadLocalPackPair)
        let visionPhase = makePhase(content: .done, action: .translate, providerProfileID: onlyCloud.id, origin: .screenshot, screenshotMode: .vision, image: makeImage())
        XCTAssertNil(presentation(phase: visionPhase, providerProfiles: [onlyCloud], systemTranslationStatus: .supportedNotInstalled, systemLanguagePair: pair).downloadLocalPackPair)
    }

    func testSpeakAccessibilityLabelReflectsActiveSpeakingState() {
        let translatePhase = makePhase(content: .done, action: .translate)
        XCTAssertEqual(presentation(phase: translatePhase).resultActions.speakAccessibilityLabel, "朗读译文")
        XCTAssertEqual(
            presentation(phase: translatePhase, speakingID: PanelPresentation.translationSpeechID).resultActions.speakAccessibilityLabel,
            "停止朗读译文"
        )

        let explainPhase = makePhase(content: .done, action: .explain)
        XCTAssertEqual(presentation(phase: explainPhase).resultActions.speakAccessibilityLabel, "朗读内容")
        XCTAssertEqual(
            presentation(phase: explainPhase, speakingID: PanelPresentation.translationSpeechID).resultActions.speakAccessibilityLabel,
            "停止朗读内容"
        )
    }
}
