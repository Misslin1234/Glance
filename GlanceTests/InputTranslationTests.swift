import AppKit
import os
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class InputTranslationTests: XCTestCase {
    func testBorderlessCapsuleTranslatesInPlaceWithEnterAndInsertsNewlineWithShiftEnter() async throws {
        await requireSoleGlanceInstance()
        let port = CapsuleTestPort(deltas: ["第一行\n第二行的译文"])
        let pasteboard = NSPasteboard.withUniqueName()
        var willSubmitCount = 0
        let controller = InputTranslationController(
            makeSession: { TranslationSession(service: port, settings: { LLMSettings(targetLanguage: .simplifiedChinese) }) },
            settings: { LLMSettings(automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese) },
            pasteboard: pasteboard,
            onWillSubmit: { willSubmitCount += 1 },
            reduceMotion: { true }
        )
        controller.show()
        defer { controller.dismiss() }

        let windowNumber = try XCTUnwrap(controller.capsuleWindowNumber)
        let window = try XCTUnwrap(NSApp.window(withWindowNumber: windowNumber))
        XCTAssertTrue(window is FloatingCommandCapsulePanel)
        XCTAssertEqual(window.styleMask, [.borderless])
        XCTAssertEqual(window.level, .floating)
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .clear)
        XCTAssertTrue(window.isVisible)

        await waitUntil { window.firstResponder is NSTextView }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)

        func keyEvent(
            keyCode: UInt16,
            characters: String,
            modifiers: NSEvent.ModifierFlags = []
        ) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            ))
        }

        window.sendEvent(try keyEvent(keyCode: 36, characters: "\r"))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(controller.draft.isEmpty)
        XCTAssertNil(controller.inlineMessage)
        XCTAssertNil(controller.session.phase)

        editor.insertText("第一行", replacementRange: editor.selectedRange())
        window.sendEvent(try keyEvent(keyCode: 36, characters: "\r", modifiers: [.shift]))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(controller.draft, "第一行\n")
        XCTAssertNil(controller.session.phase)

        editor.insertText("第二行", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(50))
        window.sendEvent(try keyEvent(keyCode: 36, characters: "\r"))

        await waitUntil { controller.session.phase?.content == .done }
        XCTAssertTrue(window.isVisible, "原地翻译不应隐藏命令舱")
        XCTAssertEqual(controller.capsuleWindowNumber, windowNumber)
        XCTAssertEqual(willSubmitCount, 1)
        XCTAssertEqual(controller.draft, "第一行\n第二行")
        XCTAssertEqual(controller.session.phase?.origin, .input)
        XCTAssertEqual(controller.session.phase?.translation, "第一行\n第二行的译文")
        XCTAssertEqual(controller.presentation.layoutMode, .verticalExpanded)

        NSApp.sendEvent(try keyEvent(keyCode: 37, characters: "l", modifiers: [.command]))
        await waitUntil {
            guard let tv = window.firstResponder as? NSTextView else { return false }
            return tv.selectedRange().length == (controller.draft as NSString).length
        }
        let selectedEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(selectedEditor.selectedRange().length, (controller.draft as NSString).length)
    }

    func testSplitToggleAndEscapeStopStreamingThenDismiss() async throws {
        await requireSoleGlanceInstance()
        let port = CapsuleTestPort(deltas: ["正在生成中的半截译文"], hangs: true)
        let controller = InputTranslationController(
            makeSession: { TranslationSession(service: port, settings: { LLMSettings(targetLanguage: .simplifiedChinese) }) },
            settings: { LLMSettings(automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese) },
            pasteboard: NSPasteboard.withUniqueName(),
            reduceMotion: { true }
        )
        controller.show()
        defer { controller.dismiss() }

        let initialFrame = try XCTUnwrap(controller.capsuleFrame)
        XCTAssertEqual(initialFrame.width, DesignTokens.Input.compactWidth, accuracy: 1)

        XCTAssertTrue(controller.handleKey(.init(keyCode: InputCapsuleKeyRouting.backslashKeyCode, modifiers: [.command])))
        await waitUntil {
            guard let frame = controller.capsuleFrame else { return false }
            return abs(frame.width - DesignTokens.Input.splitWidth) < 1
        }
        let splitFrame = try XCTUnwrap(controller.capsuleFrame)
        XCTAssertEqual(splitFrame.width, DesignTokens.Input.splitWidth, accuracy: 1)
        XCTAssertEqual(splitFrame.maxY, initialFrame.maxY, accuracy: 2)
        XCTAssertEqual(splitFrame.midX, initialFrame.midX, accuracy: 2)

        controller.draft = "streaming test"
        controller.submit()
        await waitUntil { controller.session.isStreaming && !(controller.session.phase?.translation.isEmpty ?? true) }

        XCTAssertTrue(controller.handleEscapeAction())
        await waitUntil { controller.session.phase?.content == .cancelled }
        XCTAssertTrue(controller.isVisible, "流式状态下按 Esc 应先停止生成而非关闭窗口")

        XCTAssertTrue(controller.handleEscapeAction())
        XCTAssertFalse(controller.isVisible, "空闲状态下再按 Esc 应关闭命令舱")
        XCTAssertNil(controller.session.phase)
        XCTAssertEqual(controller.draft, "")
        XCTAssertEqual(controller.splitPreference, .automatic)
    }

    func testDictionaryCardAndFollowUpHandoffLowerFloatingLevel() async throws {
        await requireSoleGlanceInstance()
        let followUpWindow = FollowUpWindowController(
            settingsForProvider: { _ in .ready(LLMSettings(targetLanguage: .simplifiedChinese)) }
        )
        let port = CapsuleTestPort(deltas: ["在界面设计里常指阅后即走、无须管理的轻浮层。"])
        let controller = InputTranslationController(
            makeSession: {
                TranslationSession(
                    service: port,
                    settings: { LLMSettings(automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese) }
                )
            },
            settings: { LLMSettings(automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese) },
            followUpWindow: followUpWindow,
            pasteboard: NSPasteboard.withUniqueName(),
            reduceMotion: { true }
        )
        controller.show()
        defer {
            controller.dismiss()
            for id in followUpWindow.openResultIDs {
                followUpWindow.windowForTesting(resultID: id)?.close()
            }
        }

        controller.draft = "ephemeral"
        controller.selectAction(.explain)
        controller.submit()
        await waitUntil { controller.session.phase?.content == .done }

        let phase = try XCTUnwrap(controller.session.phase)
        let window = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.capsuleWindowNumber)))
        await waitUntil { nativeAccessibleElement(containing: "继续问", role: .button, in: window) != nil }
        XCTAssertNotNil(nativeAccessibleElement(containing: "继续问", role: .button, in: window))
        if phase.dictionaryEntry != nil {
            XCTAssertNotNil(nativeAccessibleElement(containing: "ephemeral", in: window))
        }

        XCTAssertEqual(controller.capsuleLevel, .floating)
        controller.openFollowUp()
        XCTAssertEqual(controller.capsuleLevel, .normal, "交接追问前命令舱应降回普通层级")
        XCTAssertEqual(followUpWindow.openResultIDs, [phase.resultID])
    }

    func testShowAndSubmitArbitrateInputTranslationIntent() async {
        await requireSoleGlanceInstance()
        let arbiter = IntentArbiter()
        let preWarm = InputPreWarmStub()
        let port = CapsuleTestPort(deltas: ["你好"])
        var willSubmitCount = 0
        let controller = InputTranslationController(
            makeSession: { TranslationSession(service: port, settings: { LLMSettings() }) },
            settings: { LLMSettings() },
            arbiter: arbiter,
            preWarm: preWarm,
            pasteboard: NSPasteboard.withUniqueName(),
            onWillSubmit: { willSubmitCount += 1 },
            reduceMotion: { true }
        )
        defer { controller.dismiss() }

        let hotkeyToken = arbiter.begin(.hotkeyCapture, nature: .mustComplete)
        var screenshotTornDown = false
        let screenshotToken = arbiter.begin(.screenshotCapture, nature: .teardownable)
        arbiter.armTeardown(screenshotToken) { screenshotTornDown = true }

        controller.show()
        XCTAssertEqual(preWarm.calls, 1, "打开输入命令舱时应立即预热连接")
        XCTAssertFalse(arbiter.isCurrent(hotkeyToken), "打开输入翻译命令舱即收走在飞热键作数牌")
        XCTAssertTrue(arbiter.isOccupied(.hotkeyCapture), "热键剪贴板恢复占用保留至收尾")
        XCTAssertTrue(screenshotTornDown, "打开输入翻译命令舱立即拆散在飞截图框选遮罩")
        arbiter.settle(hotkeyToken)
        arbiter.settle(screenshotToken)

        let secondHotkey = arbiter.begin(.hotkeyCapture, nature: .mustComplete)
        controller.draft = "hello"
        controller.submit()
        XCTAssertFalse(arbiter.isCurrent(secondHotkey), "提交输入翻译时同样作废在飞取词牌")
        XCTAssertEqual(willSubmitCount, 1)
        arbiter.settle(secondHotkey)
    }

    func testInputCapsuleRendersLightDarkExpandedSplitAndOverLimitCaptures() async throws {
        await requireSoleGlanceInstance()
        let port = CapsuleTestPort(response: { text, _ in
            if text == "ephemeral" {
                return ["在软件与界面设计中常指**阅后即走、无需手动管理的短暂浮层**，例如命令舱或临时提示条。"]
            }
            if text.hasPrefix("Structured concurrency") {
                return ["""
                结构化并发会在父作用域退出时自动取消子任务，避免后台任务泄漏。

                ```swift
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await fetchResult() }
                }
                ```
                """]
            }
            return ["将输入翻译收拢到同一枚悬浮光学命令舱后，用户可以直接原地修改并重译。"]
        })

        for reduceMotion in [false, true] {
            let controller = InputTranslationController(
                makeSession: { TranslationSession(service: port, settings: { LLMSettings(targetLanguage: .simplifiedChinese) }) },
                settings: { LLMSettings(automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese) },
                pasteboard: NSPasteboard.withUniqueName(),
                reduceMotion: { reduceMotion }
            )
            let cases: [(String, String, NSSize, Bool, Bool, InputCapsuleLayoutMode)] = [
                ("capsule-idle-light", "", NSSize(width: DesignTokens.Input.compactWidth, height: 180), false, false, .compact),
                ("capsule-idle-dark", "When should I use async and await?", NSSize(width: DesignTokens.Input.compactWidth, height: 196), true, false, .compact),
                ("capsule-expanded-light", "Structured concurrency cancels child tasks when the parent scope exits.", NSSize(width: DesignTokens.Input.compactWidth, height: 320), false, true, .verticalExpanded),
                ("capsule-dictionary-light", "ephemeral", NSSize(width: DesignTokens.Input.compactWidth, height: 420), false, true, .verticalExpanded),
                ("capsule-over-limit", String(repeating: "字", count: TranslationSession.maxCharacters + 1), NSSize(width: DesignTokens.Input.splitWidth, height: DesignTokens.Input.splitMinHeight), false, false, .wideSplit),
                ("capsule-split-dark", String(repeating: "Long paragraph for side-by-side comparison. ", count: 7), NSSize(width: DesignTokens.Input.splitWidth, height: 400), true, true, .wideSplit),
            ]
            for (name, draft, size, dark, shouldSubmit, expectedMode) in cases {
                controller.clearDraft()
                controller.draft = draft
                if shouldSubmit {
                    controller.submit()
                    await waitUntil { controller.session.phase?.content == .done }
                }
                XCTAssertEqual(controller.presentation.layoutMode, expectedMode)
                let host = try await capture(
                    InputTranslationView(controller: controller, reduceMotionOverride: reduceMotion),
                    name: reduceMotion ? "\(name)-rm" : name,
                    size: size,
                    dark: dark
                )
                XCTAssertNil(
                    nativeAccessibleElement(containing: "输入或粘贴需要翻译或解释的内容…", in: host),
                    "编辑器占位提示应持续对无障碍树隐藏"
                )
                XCTAssertEqual(controller.draft, draft, "展示命令舱不能改写或丢失草稿")
            }
        }
    }

    func testLowConfidenceSourceIsVisibleUntilCorrected() async throws {
        await requireSoleGlanceInstance()
        let session = TranslationSession(
            service: SettingsTestPort(), settings: { LLMSettings(automaticallySelectTargetLanguage: true) },
            recognizeImageText: { _ in
                .recognized(
                    text: "hello world",
                    detectedLanguage: DetectedLanguage(languageCode: "en", confidence: 0.2, isLowConfidence: true)
                )
            }
        )
        let panel = TranslationPanelController(makeSession: { session })
        defer { panel.dismiss() }
        panel.show(image: makeTestImage(), selectionFrame: nil)
        await waitUntil { session.phase?.content == .done }
        let window = try XCTUnwrap(NSApp.windows.first { $0.windowNumber == panel.panelWindowNumber })
        await waitUntil { nativeAccessibleElement(containing: "置信度较低", in: window) != nil }
        XCTAssertNotNil(nativeAccessibleElement(containing: "置信度较低", in: window))
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "source-low-confidence")
        XCTAssertTrue(try XCTUnwrap(panel.execution).execute(.correctSource(.english)))
        await waitUntil { session.phase?.content == .done && session.phase?.sourceLanguage == .english }
        await waitUntil { nativeAccessibleElement(containing: "置信度较低", in: window) == nil }
        XCTAssertNil(nativeAccessibleElement(containing: "置信度较低", in: window))
    }

    func testInputCapsuleExposesRefineAndContextualExplainParity() async throws {
        await requireSoleGlanceInstance()
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let systemPort = CapsuleSystemPort(statuses: [pair: .installed], translation: "端侧快译")
        let cloudPort = CapsuleTestPort(response: { text, _ in
            text == "bank" ? ["此处结合上下文指河岸。"] : ["云端大模型精译结果。"]
        })
        let profile = ProviderProfile(name: "默认")
        let controller = InputTranslationController(
            makeSession: {
                TranslationSession(
                    service: cloudPort,
                    settings: { LLMSettings(apiKey: "test-key", targetLanguage: .simplifiedChinese) },
                    systemEngine: systemPort
                )
            },
            settings: { LLMSettings(apiKey: "test-key", automaticallySelectTargetLanguage: false, targetLanguage: .simplifiedChinese) },
            providerProfiles: { [profile] },
            defaultProviderProfileID: { profile.id },
            pasteboard: NSPasteboard.withUniqueName(),
            reduceMotion: { true }
        )
        controller.show()
        defer { controller.dismiss() }
        let window = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.capsuleWindowNumber)))

        controller.draft = "hello world"
        controller.submit()
        await waitUntil { controller.session.phase?.content == .done }
        XCTAssertEqual(controller.session.phase?.engineSource, .systemTranslation)
        XCTAssertEqual(controller.presentation.panelPresentation?.resultActions.canRefineWithCloud, true)
        await waitUntil { nativeAccessibleElement(containing: "云端精译", role: .button, in: window) != nil }

        controller.refineWithCloudLLM()
        await waitUntil {
            controller.session.phase?.content == .done
                && controller.session.phase?.translation == "云端大模型精译结果。"
        }
        XCTAssertEqual(controller.presentation.panelPresentation?.resultActions.canRefineWithCloud, false)

        controller.clearDraft()
        controller.draft = "bank"
        controller.submit()
        XCTAssertEqual(controller.session.phase?.engineSource, .localDictionary)
        XCTAssertEqual(controller.presentation.panelPresentation?.resultActions.canContextualExplain, true)
        await waitUntil { nativeAccessibleElement(containing: "语境解释", role: .button, in: window) != nil }

        controller.explainDictionaryInContext()
        await waitUntil {
            controller.session.phase?.content == .done
                && controller.session.phase?.translation == "此处结合上下文指河岸。"
        }
        XCTAssertEqual(controller.presentation.panelPresentation?.resultActions.canContextualExplain, false)
    }

    func testShowOpensInstantlyWithoutAppearAnimation() async throws {
        await requireSoleGlanceInstance()
        let controller = InputTranslationController(
            makeSession: { TranslationSession(service: CapsuleTestPort(deltas: ["你好"]), settings: { LLMSettings() }) },
            settings: { LLMSettings() },
            pasteboard: NSPasteboard.withUniqueName(),
            reduceMotion: { false }
        )
        controller.show()
        defer { controller.dismiss() }

        let window = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.capsuleWindowNumber)))
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.001, "快捷键呼出命令舱应瞬间满不透明就绪")
        XCTAssertNil(window.contentView?.layer?.animation(forKey: "appear"), "命令舱呼出不应挂入场位移动画")
    }

    func testAutoSplitAfterFocusSelectAllPreservesTextViewWithoutSelectingAll() async throws {
        await requireSoleGlanceInstance()
        let controller = InputTranslationController(
            makeSession: { TranslationSession(service: CapsuleTestPort(deltas: ["ok"]), settings: { LLMSettings() }) },
            settings: { LLMSettings() },
            pasteboard: NSPasteboard.withUniqueName(),
            reduceMotion: { true }
        )
        controller.show()
        defer { controller.dismiss() }

        let window = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.capsuleWindowNumber)))
        func findEditor(in view: NSView?) -> OpticalComposerTextView? {
            guard let view else { return nil }
            if let tv = view as? OpticalComposerTextView { return tv }
            for sub in view.subviews {
                if let match = findEditor(in: sub) { return match }
            }
            return nil
        }

        try await Task.sleep(for: .milliseconds(80))
        let initialEditor = try XCTUnwrap(findEditor(in: window.contentView))
        controller.draft = String(repeating: "a", count: 219)
        controller.focusAndSelectSource()
        try await Task.sleep(for: .milliseconds(80))

        // 模拟用户取消全选，将光标移至末尾并输入第 221 个字符跨越自动分栏阈值
        initialEditor.setSelectedRange(NSRange(location: initialEditor.string.count, length: 0))
        controller.draft = String(repeating: "a", count: 221)
        try await Task.sleep(for: .milliseconds(120))

        XCTAssertTrue(controller.presentation.layoutMode.isWideSplit)
        let afterSplitEditor = try XCTUnwrap(findEditor(in: window.contentView))
        XCTAssertTrue(initialEditor === afterSplitEditor, "跨越 220 字自动分栏不得销毁重建 OpticalTextEditor")
        XCTAssertEqual(afterSplitEditor.selectedRange().length, 0, "自动分栏后不得重放旧的 ⌘L 全选导致下一键清空草稿")
        XCTAssertEqual(afterSplitEditor.string.count, 221)
    }

    func testStreamingSubmitOrResendIgnoresDuplicateAndEmptyDirtyDraftDoesNotResendOldText() async throws {
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let port = CapsuleTestPort(response: { text, _ in
            calls.withLock { $0.append(text) }
            return ["译文"]
        }, hangs: true)
        let controller = InputTranslationController(
            makeSession: { TranslationSession(service: port, settings: { LLMSettings(apiKey: "sk-test") }) },
            settings: { LLMSettings(apiKey: "sk-test") },
            pasteboard: NSPasteboard.withUniqueName(),
            reduceMotion: { true }
        )
        controller.draft = "first draft"
        controller.submit()
        await waitUntil { controller.session.isStreaming && calls.withLock { $0.count } == 1 }

        controller.submitOrResend()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(calls.withLock { $0 }, ["first draft"], "流式传输中再次 submitOrResend 不得打断并重复发送")

        controller.stopStreaming()
        await waitUntil { !controller.session.isStreaming }
        controller.draft = "   "
        controller.selectTargetMode(.fixed(.japanese))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(calls.withLock { $0 }, ["first draft"], "草稿被清空后切换目标语言不得重译已删掉的旧文本")
    }

    @discardableResult
    private func capture<V: View>(_ root: V, name: String, size: NSSize, dark: Bool = false) async throws -> NSView {
        let host = NSHostingView(rootView: root.preferredColorScheme(dark ? .dark : .light))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, size.width, accuracy: 1)
        XCTAssertEqual(host.bounds.height, size.height, accuracy: 1)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if NativeUIReviewCapture.savesReviewArtifacts {
            let folder = URL(fileURLWithPath: "/tmp/glance-workspace-review")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
        }
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(bitmap)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return host
    }
}

@MainActor private func nativeAccessibleElement(
    containing text: String, role: NSAccessibility.Role? = nil, in element: NSObject
) -> NSObject? {
    func value(_ name: String) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue()
    }
    let matchesRole = role == nil || value("accessibilityRole") as? String == role?.rawValue
    if matchesRole, ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].contains(where: {
        (value($0) as? String)?.contains(text) == true
    }) { return element }
    for child in value("accessibilityChildren") as? [NSObject] ?? [] {
        if let match = nativeAccessibleElement(containing: text, role: role, in: child) { return match }
    }
    return nil
}

private final class CapsuleTestPort: TranslationPort {
    private let response: @Sendable (String, HintAction) -> [String]
    private let hangs: Bool

    init(deltas: [String], hangs: Bool = false) {
        self.response = { _, _ in deltas }
        self.hangs = hangs
    }

    init(response: @escaping @Sendable (String, HintAction) -> [String], hangs: Bool = false) {
        self.response = response
        self.hangs = hangs
    }

    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        let deltas = response(text, action)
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

private final class SettingsTestPort: TranslationPort {
    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        LLMStream { continuation in
            continuation.yield(.text("连接测试成功。"))
            continuation.finish()
        }
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        try stream(text: "", action: .translate, settings: settings)
    }
}

@MainActor
private final class InputPreWarmStub: ConnectionPreWarmPort {
    var calls = 0
    func preWarm() { calls += 1 }
}

private final class CapsuleSystemPort: SystemTranslationPort {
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
