import AppKit
import os
import XCTest
@testable import Glance

@MainActor
final class InputCapsulePolicyTests: XCTestCase {
    func testAutoSplitThresholdsRespectCharacterAndLineBoundaries() {
        let exactChars = String(repeating: "a", count: DesignTokens.Input.autoSplitCharacterThreshold)
        XCTAssertFalse(InputCapsuleLayout.exceedsAutoSplitThreshold(exactChars))
        XCTAssertTrue(InputCapsuleLayout.exceedsAutoSplitThreshold(exactChars + "b"))

        let exactFourLines = "L1\nL2\nL3\nL4"
        XCTAssertFalse(InputCapsuleLayout.exceedsAutoSplitThreshold(exactFourLines))
        XCTAssertTrue(InputCapsuleLayout.exceedsAutoSplitThreshold(exactFourLines + "\nL5"))

        let emojiAtBoundary = String(repeating: "👨‍👩‍👧‍👦", count: DesignTokens.Input.autoSplitCharacterThreshold)
        XCTAssertFalse(InputCapsuleLayout.exceedsAutoSplitThreshold(emojiAtBoundary))
        XCTAssertTrue(InputCapsuleLayout.exceedsAutoSplitThreshold(emojiAtBoundary + "🇨🇳"))
    }

    func testResolveModeHandlesCompactExpandedSplitPureDictionaryAndManualOverrides() {
        let shortDraft = "hello"
        let longDraft = String(repeating: "文", count: DesignTokens.Input.autoSplitCharacterThreshold + 1)

        XCTAssertEqual(
            InputCapsuleLayout.resolveMode(
                hasResult: false,
                isPureDictionary: false,
                draft: shortDraft,
                splitPreference: .automatic
            ),
            .compact
        )
        XCTAssertEqual(
            InputCapsuleLayout.resolveMode(
                hasResult: true,
                isPureDictionary: false,
                draft: shortDraft,
                splitPreference: .automatic
            ),
            .verticalExpanded
        )
        XCTAssertEqual(
            InputCapsuleLayout.resolveMode(
                hasResult: false,
                isPureDictionary: false,
                draft: longDraft,
                splitPreference: .automatic
            ),
            .wideSplit
        )
        XCTAssertEqual(
            InputCapsuleLayout.resolveMode(
                hasResult: true,
                isPureDictionary: true,
                draft: longDraft,
                splitPreference: .automatic
            ),
            .verticalExpanded,
            "纯本地词典结果在自动模式下应保持紧凑纵向排版"
        )
        XCTAssertEqual(
            InputCapsuleLayout.resolveMode(
                hasResult: true,
                isPureDictionary: true,
                draft: shortDraft,
                splitPreference: .forcedSplit
            ),
            .wideSplit
        )
        XCTAssertEqual(
            InputCapsuleLayout.resolveMode(
                hasResult: false,
                isPureDictionary: false,
                draft: longDraft,
                splitPreference: .forcedCompact
            ),
            .compact
        )
        XCTAssertEqual(
            InputCapsuleLayout.resolveMode(
                hasResult: true,
                isPureDictionary: false,
                draft: longDraft,
                splitPreference: .forcedCompact
            ),
            .verticalExpanded
        )
        XCTAssertTrue(InputCapsuleLayoutMode.wideSplit.isWideSplit)
        XCTAssertFalse(InputCapsuleLayoutMode.compact.isWideSplit)
        XCTAssertFalse(InputCapsuleLayoutMode.verticalExpanded.isWideSplit)
    }

    func testTargetSizeClampsWidthsHeightsAndSmallScreens() {
        let desktop = CGRect(x: 0, y: 0, width: 1440, height: 900)

        let compactMin = InputCapsuleLayout.targetSize(mode: .compact, measuredContentHeight: 80, visibleFrame: desktop)
        XCTAssertEqual(compactMin, CGSize(width: DesignTokens.Input.compactWidth, height: DesignTokens.Input.idleMinHeight))

        let compactMax = InputCapsuleLayout.targetSize(mode: .compact, measuredContentHeight: 900, visibleFrame: desktop)
        XCTAssertEqual(compactMax, CGSize(width: DesignTokens.Input.compactWidth, height: DesignTokens.Input.idleMaxHeight))

        let expandedMid = InputCapsuleLayout.targetSize(mode: .verticalExpanded, measuredContentHeight: 412.2, visibleFrame: desktop)
        XCTAssertEqual(expandedMid, CGSize(width: DesignTokens.Input.compactWidth, height: 413))

        let splitMax = InputCapsuleLayout.targetSize(mode: .wideSplit, measuredContentHeight: 900, visibleFrame: desktop)
        XCTAssertEqual(splitMax, CGSize(width: DesignTokens.Input.splitWidth, height: DesignTokens.Input.splitMaxHeight))

        let crampedScreen = CGRect(x: 0, y: 0, width: 700, height: 400)
        let clampedSplit = InputCapsuleLayout.targetSize(mode: .wideSplit, measuredContentHeight: 500, visibleFrame: crampedScreen)
        XCTAssertEqual(clampedSplit.width, 700 - InputCapsuleLayout.screenMargin * 2)
        XCTAssertEqual(clampedSplit.height, 400 - InputCapsuleLayout.screenMargin * 2)
    }

    func testTargetFrameAnchorsInitialTopEdgeAndPreservesMaxYAndMidXAcrossTransitions() {
        XCTAssertEqual(InputCapsuleLayout.screenMargin, ScreenAnchor.screenInset)
        XCTAssertEqual(InputCapsuleLayout.initialTopEdgeFraction, 0.76)

        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let initialSize = CGSize(width: DesignTokens.Input.compactWidth, height: 180)
        let initial = InputCapsuleLayout.targetFrame(size: initialSize, previousFrame: nil, visibleFrame: visible)

        XCTAssertEqual(initial.midX, visible.midX, accuracy: 1)
        XCTAssertEqual(initial.maxY, round(visible.minY + visible.height * 0.76), accuracy: 1)
        XCTAssertEqual(initial.size, initialSize)

        let expandedSize = CGSize(width: DesignTokens.Input.compactWidth, height: 420)
        let expanded = InputCapsuleLayout.targetFrame(size: expandedSize, previousFrame: initial, visibleFrame: visible)
        XCTAssertEqual(expanded.maxY, initial.maxY, accuracy: 0.5)
        XCTAssertEqual(expanded.midX, initial.midX, accuracy: 0.5)

        let splitSize = CGSize(width: DesignTokens.Input.splitWidth, height: 420)
        let split = InputCapsuleLayout.targetFrame(size: splitSize, previousFrame: expanded, visibleFrame: visible)
        XCTAssertEqual(split.maxY, expanded.maxY, accuracy: 0.5)
        XCTAssertEqual(split.midX, expanded.midX, accuracy: 0.5)

        let nearBottomRight = CGRect(x: 840, y: 60, width: DesignTokens.Input.compactWidth, height: 180)
        let clamped = InputCapsuleLayout.targetFrame(size: CGSize(width: DesignTokens.Input.splitWidth, height: 440), previousFrame: nearBottomRight, visibleFrame: visible)
        XCTAssertLessThanOrEqual(clamped.maxX, visible.maxX - InputCapsuleLayout.screenMargin)
        XCTAssertGreaterThanOrEqual(clamped.minX, visible.minX + InputCapsuleLayout.screenMargin)
        XCTAssertGreaterThanOrEqual(clamped.minY, visible.minY + InputCapsuleLayout.screenMargin)
        XCTAssertLessThanOrEqual(clamped.maxY, visible.maxY - InputCapsuleLayout.screenMargin)
    }

    func testKeyRoutingCoversEscapeShortcutsSelectionCopyAndIME() {
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 53, modifiers: [], isStreaming: true)),
            .stopStreaming
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 53, modifiers: [], isStreaming: false)),
            .dismiss
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 53, modifiers: [], isEditorFirstResponder: true, hasMarkedText: true, isStreaming: false)),
            .passThrough
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 53, modifiers: [], isEditorFirstResponder: true, hasMarkedText: true, isStreaming: true)),
            .passThrough
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 53, modifiers: [.command], isStreaming: false)),
            .passThrough
        )

        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 37, modifiers: [.command])),
            .focusAndSelectSource
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 37, modifiers: [.command, .shift])),
            .passThrough
        )

        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 42, modifiers: [.command])),
            .toggleSplit
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 13, modifiers: [.command])),
            .dismiss
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 13, modifiers: [.command], character: "z")),
            .passThrough,
            "AZERTY 下 ⌘Z 不应关闭输入窗"
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 6, modifiers: [.command], character: "w")),
            .dismiss,
            "AZERTY 下 ⌘W 应关闭输入窗"
        )

        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 15, modifiers: [.command], isStreaming: false, hasResult: true)),
            .resend
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 15, modifiers: [.command], isStreaming: true, hasResult: true)),
            .passThrough
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 15, modifiers: [.command], isStreaming: false, hasResult: false)),
            .passThrough
        )

        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 1, modifiers: [.command], hasResult: true)),
            .toggleFavorite
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 1, modifiers: [.command], hasResult: false)),
            .passThrough
        )

        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 8, modifiers: [.command], isEditorFirstResponder: true, editorHasSelection: true, canCopyResult: true)),
            .passThrough
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 8, modifiers: [.command], isEditorFirstResponder: true, editorHasSelection: false, canCopyResult: true)),
            .copyResultIfUnselected
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 8, modifiers: [.command], isEditorFirstResponder: true, editorHasSelection: false, canCopyResult: false)),
            .passThrough
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 8, modifiers: [.command], isEditorFirstResponder: false, editorHasSelection: false, canCopyResult: false)),
            .copyResultIfUnselected
        )

        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 36, modifiers: [.command], hasMarkedText: false)),
            .submitOrResend
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 36, modifiers: [.command], hasMarkedText: true)),
            .passThrough
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 36, modifiers: [], isEditorFirstResponder: false, hasMarkedText: false, hasResult: true)),
            .submitOrResend
        )
        XCTAssertEqual(
            InputCapsuleKeyRouting.action(for: .init(keyCode: 36, modifiers: [], isEditorFirstResponder: true, hasMarkedText: false, hasResult: true)),
            .passThrough
        )
    }

    func testPresentationResolvesIntentCustomActionsDirtyDraftAndPanelProjection() {
        let customA = CustomActionConfig(name: "地道英文", prompt: "Rewrite idiomatically")
        let unconfiguredDraft = CustomActionConfig(name: "草稿", prompt: "   ")
        let customB = CustomActionConfig(name: "精简", prompt: "Summarize")
        let customC = CustomActionConfig(name: "术语校对", prompt: "Verify terms")

        XCTAssertEqual(
            InputCapsulePresentation.resolveIntent(targetMode: .automatic, action: .translate, fallbackTarget: .japanese),
            .automatic
        )
        XCTAssertEqual(
            InputCapsulePresentation.resolveIntent(targetMode: .fixed(.english), action: .translate, fallbackTarget: .simplifiedChinese),
            .target(.english)
        )
        XCTAssertEqual(
            InputCapsulePresentation.resolveIntent(targetMode: .automatic, action: .explain, fallbackTarget: .traditionalChinese),
            .target(.traditionalChinese)
        )
        XCTAssertEqual(
            InputCapsulePresentation.resolveIntent(targetMode: .fixed(.japanese), action: .custom(customA), fallbackTarget: .simplifiedChinese),
            .default
        )

        let customIdle = InputCapsulePresentation(input: InputCapsulePresentationInput(
            draft: "hello",
            selectedAction: .custom(customA),
            targetMode: .automatic,
            sourceLanguage: nil,
            selectedProviderProfileID: nil,
            splitPreference: .automatic,
            inlineMessage: nil,
            phase: nil,
            customActions: [customA, unconfiguredDraft, customB, customC]
        ))
        XCTAssertFalse(customIdle.showsDirectionBar, "自定义动作不注入目标语言，应隐藏语言栏")
        XCTAssertEqual(customIdle.submitCTATitle, "地道英文")
        XCTAssertEqual(customIdle.actionPills.map(\.title), ["译", "释", "地道英文", "精简", "术语校对"])
        XCTAssertEqual(customIdle.visibleActionPills.map(\.title), ["译", "释", "地道英文", "精简"])
        XCTAssertEqual(customIdle.overflowActionPills.map(\.title), ["术语校对"])

        let splitCustomIdle = InputCapsulePresentation(input: InputCapsulePresentationInput(
            draft: "hello",
            selectedAction: .custom(customC),
            targetMode: .automatic,
            sourceLanguage: nil,
            selectedProviderProfileID: nil,
            splitPreference: .forcedSplit,
            inlineMessage: nil,
            phase: nil,
            customActions: [customA, unconfiguredDraft, customB, customC]
        ))
        XCTAssertEqual(splitCustomIdle.visibleActionPills.map(\.title), ["译", "释", "地道英文", "精简", "术语校对"])
        XCTAssertTrue(splitCustomIdle.overflowActionPills.isEmpty)

        let dictEntry = LocalDictionary.Entry(
            headword: "ephemeral",
            phonetic: "ɪˈfem.ər.əl",
            tags: ["GRE", "柯林斯 ★★"],
            chineseDefinitions: ["adj. 短暂的；转瞬即逝的"],
            englishDefinitions: ["adj. lasting for a very short time"],
            inflection: nil
        )
        let explainPhase = TranslationSession.Phase(
            original: "ephemeral",
            action: .explain,
            targetLanguage: .simplifiedChinese,
            providerProfileName: "日常模型",
            origin: .input,
            content: .done,
            translation: "形容短暂、转瞬即逝的事物。",
            dictionaryEntry: dictEntry,
            isPureLocalDictionaryResult: false
        )

        let expanded = InputCapsulePresentation(input: InputCapsulePresentationInput(
            draft: "ephemeral edited",
            selectedAction: .explain,
            targetMode: .fixed(.simplifiedChinese),
            sourceLanguage: nil,
            selectedProviderProfileID: nil,
            splitPreference: .automatic,
            inlineMessage: nil,
            phase: explainPhase,
            englishDefinitionsExpanded: true
        ))
        XCTAssertTrue(expanded.hasResult)
        XCTAssertTrue(expanded.isDraftDirty)
        XCTAssertEqual(expanded.submitCTATitle, "解释")
        XCTAssertEqual(explainPhase.dictionaryEntry?.headword, "ephemeral")
        XCTAssertEqual(expanded.panelPresentation?.isEnglishDefinitionsExpanded, true)
        XCTAssertNotNil(expanded.panelPresentation?.resultActions.followUp, "完整成功的内置解释应通过 PanelPresentation 投影出继续问入口")
    }

    func testDraftValidationUsesSwiftCharactersAndKeepsOverLimitDraft() {
        let controller = InputTranslationController(
            makeSession: { TranslationSession(service: PolicyStubPort(), settings: { LLMSettings() }) },
            settings: { LLMSettings() },
            pasteboard: NSPasteboard.withUniqueName()
        )
        controller.draft = "   \n  "
        XCTAssertFalse(controller.canSubmit)
        controller.submit()
        XCTAssertEqual(controller.inlineMessage, "请输入要翻译的内容")

        for grapheme in ["a", "e\u{301}", "👨‍👩‍👧‍👦", "🇨🇳"] {
            let atLimit = String(repeating: grapheme, count: TranslationSession.maxCharacters)
            controller.draft = atLimit
            XCTAssertEqual(controller.characterCount, TranslationSession.maxCharacters)
            XCTAssertTrue(controller.canSubmit)

            let overLimit = atLimit + "字"
            controller.draft = overLimit
            controller.submit()
            XCTAssertFalse(controller.canSubmit)
            XCTAssertEqual(controller.characterCount, TranslationSession.maxCharacters + 1)
            XCTAssertEqual(controller.draft, overLimit)
            XCTAssertEqual(controller.inlineMessage, "超过 \(TranslationSession.maxCharacters.formatted()) 字，暂不能发送")
        }
    }

    func testSubmitArbitratesCallsOnWillSubmitAndTranslatesInPlace() async {
        let port = PolicyStubPort(deltas: ["你好世界"])
        let arbiter = IntentArbiter()
        var willSubmitCount = 0
        let pasteboard = NSPasteboard.withUniqueName()
        let favorites = FavoriteStore(inMemory: true)
        let profileA = ProviderProfile(name: "日常模型")
        let profileB = ProviderProfile(name: "强力模型")

        let controller = InputTranslationController(
            makeSession: {
                TranslationSession(engine: TranslationEngine(cloud: port), settingsForProvider: { id in
                    var settings = LLMSettings(automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese)
                    if id == profileB.id {
                        settings.providerProfileID = profileB.id
                        settings.providerProfileName = profileB.name
                    } else {
                        settings.providerProfileID = profileA.id
                        settings.providerProfileName = profileA.name
                    }
                    return settings
                })
            },
            settings: { LLMSettings(automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese) },
            providerProfiles: { [profileA, profileB] },
            defaultProviderProfileID: { profileA.id },
            favoriteStore: favorites,
            arbiter: arbiter,
            pasteboard: pasteboard,
            onWillSubmit: { willSubmitCount += 1 }
        )

        let hotkeyToken = arbiter.begin(.hotkeyCapture, nature: .mustComplete)
        controller.draft = "  hello world  "
        controller.submit()

        XCTAssertFalse(arbiter.isCurrent(hotkeyToken))
        arbiter.settle(hotkeyToken)
        XCTAssertEqual(willSubmitCount, 1)
        XCTAssertEqual(controller.lastSubmittedText, "hello world")
        XCTAssertEqual(controller.draft, "  hello world  ", "原地翻译后应保留草稿供继续修改")

        await waitUntil { controller.session.phase?.content == .done }
        XCTAssertEqual(controller.session.phase?.origin, .input)
        XCTAssertEqual(controller.session.phase?.original, "hello world")
        XCTAssertEqual(controller.session.phase?.translation, "你好世界")
        XCTAssertEqual(port.recordedCalls.count, 1)

        controller.copyResult()
        XCTAssertEqual(pasteboard.string(forType: .string), "你好世界")
        XCTAssertTrue(controller.actionState.copy.isCopied)

        controller.toggleFavorite()
        XCTAssertEqual(favorites.favorites.count, 1)
        controller.toggleFavorite()
        XCTAssertEqual(favorites.favorites.count, 0)

        controller.selectProvider(profileB.id)
        await waitUntil { controller.session.phase?.content == .done && controller.session.phase?.providerProfileID == profileB.id }
        XCTAssertEqual(controller.session.phase?.providerProfileName, "强力模型")

        controller.selectAction(.explain)
        await waitUntil { controller.session.phase?.content == .done && controller.session.phase?.action == .explain }
        XCTAssertEqual(port.recordedCalls.last?.action, .explain)

        controller.toggleSplitLayout()
        XCTAssertEqual(controller.splitPreference, .forcedSplit)
        XCTAssertEqual(controller.presentation.layoutMode, .wideSplit)

        let focusBeforeClear = controller.focusGeneration
        controller.clearDraft()
        XCTAssertEqual(controller.draft, "")
        XCTAssertNil(controller.session.phase)
        XCTAssertNil(controller.lastSubmittedText)
        XCTAssertEqual(controller.splitPreference, .automatic)
        XCTAssertEqual(controller.focusGeneration, focusBeforeClear + 1)
    }

    func testOpenFollowUpHandsOffSeedOnlyForCompletedExplain() async {
        let port = PolicyStubPort(deltas: ["这是清晰的中文解释。"])
        var handedOffSeeds: [FollowUpSeed] = []
        let glossary = [GlossaryEntry(source: "capsule", translation: "命令舱")]

        let controller = InputTranslationController(
            makeSession: {
                TranslationSession(
                    service: port,
                    settings: { LLMSettings(targetLanguage: .simplifiedChinese, glossary: glossary) }
                )
            },
            settings: { LLMSettings(targetLanguage: .simplifiedChinese, glossary: glossary) },
            onOpenFollowUp: { handedOffSeeds.append($0) },
            pasteboard: NSPasteboard.withUniqueName()
        )

        controller.draft = "floating capsule"
        controller.selectedAction = .translate
        controller.submit()
        await waitUntil { controller.session.phase?.content == .done }
        controller.openFollowUp()
        XCTAssertTrue(handedOffSeeds.isEmpty)

        controller.selectAction(.explain)
        await waitUntil { controller.session.phase?.content == .done && controller.session.phase?.action == .explain }
        let completedPhase = try! XCTUnwrap(controller.session.phase)
        controller.openFollowUp()

        XCTAssertEqual(handedOffSeeds.count, 1)
        XCTAssertEqual(handedOffSeeds.first?.resultID, completedPhase.resultID)
        XCTAssertEqual(handedOffSeeds.first?.originalText, "floating capsule")
        XCTAssertEqual(handedOffSeeds.first?.initialExplanation, "这是清晰的中文解释。")
        XCTAssertEqual(handedOffSeeds.first?.glossary, glossary)
    }

    func testDismissPreservesUnsentDraftAndResetsCompletedSession() async {
        let port = PolicyStubPort(deltas: ["已完成译文"])
        let controller = InputTranslationController(
            makeSession: { TranslationSession(service: port, settings: { LLMSettings(targetLanguage: .simplifiedChinese) }) },
            settings: { LLMSettings(targetLanguage: .simplifiedChinese) },
            pasteboard: NSPasteboard.withUniqueName()
        )

        controller.draft = "unsent draft"
        controller.selectedAction = .explain
        controller.toggleSplitLayout()
        controller.dismiss()
        XCTAssertEqual(controller.draft, "unsent draft")
        XCTAssertEqual(controller.selectedAction, .explain)
        XCTAssertEqual(controller.splitPreference, .forcedSplit)

        controller.submit()
        await waitUntil { controller.session.phase?.content == .done }
        controller.dismiss()
        XCTAssertNil(controller.session.phase)
        XCTAssertEqual(controller.draft, "")
        XCTAssertNil(controller.lastSubmittedText)
        XCTAssertEqual(controller.selectedAction, .translate)
        XCTAssertNil(controller.sourceLanguage)
        XCTAssertEqual(controller.splitPreference, .automatic)
    }

    func testControllerHandleKeyRoutesStreamingStopResendFavoriteSplitAndExactLimitSubmit() async {
        let hangingPort = PolicyStubPort(deltas: ["流式片段"], hangs: true)
        let favorites = FavoriteStore(inMemory: true)
        let pasteboard = NSPasteboard.withUniqueName()
        let controller = InputTranslationController(
            makeSession: { TranslationSession(service: hangingPort, settings: { LLMSettings(targetLanguage: .simplifiedChinese) }) },
            settings: { LLMSettings(targetLanguage: .simplifiedChinese) },
            favoriteStore: favorites,
            pasteboard: pasteboard
        )

        let exactLimitText = String(repeating: "字", count: TranslationSession.maxCharacters)
        controller.draft = exactLimitText
        XCTAssertTrue(controller.handleKey(.init(keyCode: InputCapsuleKeyRouting.returnKeyCode, modifiers: [.command])))
        await waitUntil { controller.session.isStreaming && controller.session.phase?.translation == "流式片段" }
        XCTAssertEqual(hangingPort.recordedCalls.first?.text, exactLimitText)

        XCTAssertTrue(controller.handleKey(.init(keyCode: InputCapsuleKeyRouting.escapeKeyCode, modifiers: [], isStreaming: true, hasResult: true)))
        await waitUntil { controller.session.phase?.content == .cancelled }
        XCTAssertEqual(controller.session.phase?.translation, "流式片段")

        let focusBefore = controller.focusGeneration
        let selectBefore = controller.selectAllGeneration
        XCTAssertTrue(controller.handleKey(.init(keyCode: InputCapsuleKeyRouting.lKeyCode, modifiers: [.command])))
        XCTAssertEqual(controller.focusGeneration, focusBefore + 1)
        XCTAssertEqual(controller.selectAllGeneration, selectBefore + 1)

        XCTAssertTrue(controller.handleKey(.init(
            keyCode: InputCapsuleKeyRouting.cKeyCode,
            modifiers: [.command],
            isEditorFirstResponder: true,
            editorHasSelection: false,
            hasResult: true,
            canCopyResult: true
        )))
        XCTAssertEqual(pasteboard.string(forType: .string), "流式片段")
        XCTAssertTrue(controller.actionState.copy.isCopied)

        controller.selectTargetMode(.fixed(.english))
        await waitUntil {
            controller.session.phase?.targetLanguage == .english
                && controller.session.phase?.translation == "流式片段"
        }
        controller.stopStreaming()
        await waitUntil { controller.session.phase?.content == .cancelled }

        controller.selectSourceLanguage(.japanese)
        await waitUntil {
            controller.session.phase?.sourceLanguage == .japanese
                && controller.session.phase?.translation == "流式片段"
        }
        XCTAssertEqual(hangingPort.recordedCalls.count, 3)
        XCTAssertEqual(hangingPort.recordedCalls.last?.targetLanguage, .english)

        XCTAssertTrue(controller.handleKey(.init(keyCode: InputCapsuleKeyRouting.backslashKeyCode, modifiers: [.command])))
        XCTAssertEqual(controller.splitPreference, .forcedCompact)
    }

    func testSubmitOrResendResendsUnchangedDraftAndSubmitsFreshWhenChanged() async {
        let port = PolicyStubPort(deltas: ["译文结果"])
        let profileA = ProviderProfile(name: "日常模型")
        let profileB = ProviderProfile(name: "强力模型")
        var willSubmitCount = 0

        let controller = InputTranslationController(
            makeSession: {
                TranslationSession(engine: TranslationEngine(cloud: port), settingsForProvider: { id in
                    var settings = LLMSettings(automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese)
                    if id == profileB.id {
                        settings.providerProfileID = profileB.id
                        settings.providerProfileName = profileB.name
                    } else {
                        settings.providerProfileID = profileA.id
                        settings.providerProfileName = profileA.name
                    }
                    return settings
                })
            },
            settings: { LLMSettings(automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese) },
            providerProfiles: { [profileA, profileB] },
            defaultProviderProfileID: { profileA.id },
            pasteboard: NSPasteboard.withUniqueName(),
            onWillSubmit: { willSubmitCount += 1 }
        )

        controller.selectedProviderProfileID = profileA.id
        controller.targetMode = .fixed(.simplifiedChinese)
        controller.draft = "hello world"
        controller.submitOrResend()
        await waitUntil { controller.session.phase?.content == .done }
        XCTAssertEqual(willSubmitCount, 1)
        XCTAssertEqual(port.recordedCalls.count, 1)
        XCTAssertEqual(controller.session.phase?.providerProfileID, profileA.id)
        XCTAssertEqual(controller.session.phase?.targetLanguage, .simplifiedChinese)

        controller.session.resend(intent: .target(.english), providerProfileID: profileB.id)
        await waitUntil {
            controller.session.phase?.content == .done
                && controller.session.phase?.providerProfileID == profileB.id
                && controller.session.phase?.targetLanguage == .english
        }
        XCTAssertEqual(port.recordedCalls.count, 2)

        controller.submitOrResend()
        await waitUntil { port.recordedCalls.count == 3 && controller.session.phase?.content == .done }
        XCTAssertEqual(willSubmitCount, 1, "Unchanged draft must resend in place instead of running fresh submit")
        XCTAssertEqual(controller.session.phase?.providerProfileID, profileB.id)
        XCTAssertEqual(controller.session.phase?.targetLanguage, .english)
        XCTAssertEqual(port.recordedCalls.last?.targetLanguage, .english)

        controller.draft = "goodbye world"
        controller.submitOrResend()
        await waitUntil { port.recordedCalls.count == 4 && controller.session.phase?.content == .done }
        XCTAssertEqual(willSubmitCount, 2, "Edited draft must submit fresh")
        XCTAssertEqual(controller.lastSubmittedText, "goodbye world")
        XCTAssertEqual(controller.session.phase?.original, "goodbye world")
        XCTAssertEqual(controller.session.phase?.providerProfileID, profileA.id)
        XCTAssertEqual(controller.session.phase?.targetLanguage, .simplifiedChinese)
        XCTAssertEqual(port.recordedCalls.last?.targetLanguage, .simplifiedChinese)
    }

    func testFloatingCapsulePanelGuardsIMECancelAndRoutesCommandEquivalentsOnly() throws {
        let contentController = NSViewController()
        let textView = OpticalComposerTextView.makeEditor()
        textView.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        contentController.view = textView

        let panel = FloatingCommandCapsulePanel.capsule(contentViewController: contentController)
        var keyEventCalls = 0
        var escapeCalls = 0
        panel.onKeyEvent = { _ in
            keyEventCalls += 1
            return true
        }
        panel.onEscapeAction = {
            escapeCalls += 1
            return true
        }

        XCTAssertTrue(panel.makeFirstResponder(textView))
        textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 0))
        panel.cancelOperation(nil)
        XCTAssertEqual(escapeCalls, 0, "cancelOperation must yield to active IME composition")

        textView.unmarkText()
        panel.cancelOperation(nil)
        XCTAssertEqual(escapeCalls, 1)

        let plainEscape = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: InputCapsuleKeyRouting.escapeKeyCode
        ))
        _ = panel.performKeyEquivalent(with: plainEscape)
        XCTAssertEqual(keyEventCalls, 0, "Non-command events must not dispatch through performKeyEquivalent")

        let commandL = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: "l",
            charactersIgnoringModifiers: "l",
            isARepeat: false,
            keyCode: InputCapsuleKeyRouting.lKeyCode
        ))
        XCTAssertTrue(panel.performKeyEquivalent(with: commandL))
        XCTAssertEqual(keyEventCalls, 1)
    }
}

private final class PolicyStubPort: TranslationPort {
    struct Call: Equatable, Sendable {
        let text: String
        let action: HintAction
        let targetLanguage: TargetLanguage
    }

    private let calls = OSAllocatedUnfairLock<[Call]>(initialState: [])
    private let deltas: [String]
    private let hangs: Bool

    init(deltas: [String] = ["ok"], hangs: Bool = false) {
        self.deltas = deltas
        self.hangs = hangs
    }

    var recordedCalls: [Call] {
        calls.withLock { $0 }
    }

    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        calls.withLock {
            $0.append(Call(text: text, action: action, targetLanguage: settings.targetLanguage))
        }
        let deltas = self.deltas
        let hangs = self.hangs
        return LLMStream { continuation in
            for delta in deltas {
                continuation.yield(.text(delta))
            }
            if !hangs {
                continuation.finish()
            }
        }
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        try stream(text: "", action: .translate, settings: settings)
    }
}
