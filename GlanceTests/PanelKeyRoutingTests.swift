import AppKit
import XCTest
@testable import Glance

/// 面板按键路由（工单 #27）：点过面板后 Esc 关闭、⌘C 复制译文（无选区全文、有选区所选），
/// 其余按键一律放行；没点过面板时面板不是 key 窗口，按键全部放行——
/// 被翻译 App 的键盘行为与现状完全一致（回归项）。
@MainActor
final class PanelKeyRoutingTests: XCTestCase {
    private var controller: TranslationPanelController!
    private var reader: MockSelectionReader!
    private var session: TranslationSession!
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        try await super.setUp()
        pasteboard = NSPasteboard.withUniqueName()
    }

    override func tearDown() async throws {
        controller?.dismiss()
        controller = nil
        pasteboard?.releaseGlobally()
        pasteboard = nil
        try await super.tearDown()
    }

    // MARK: - 纯路由矩阵

    /// 点过面板（面板是 key 窗口）：Esc → 关闭。
    func testEscapeClosesWhenPanelIsKey() {
        XCTAssertEqual(PanelKeyRouting.action(for: .escape, panelIsKey: true), .close)
    }

    /// 点过面板：⌘C → 复制。
    func testCommandCRequestsCopyWhenPanelIsKey() {
        XCTAssertEqual(PanelKeyRouting.action(for: .commandC, panelIsKey: true), .copy)
    }

    /// 其余按键不改现状：普通字符、⌘V、⌘⇧C、⌃C、⌘回车全部放行。
    func testOtherKeysPassThroughWhenPanelIsKey() {
        let keys: [PanelKeyRouting.Key] = [
            .init(keyCode: 0, commandOnly: false),            // A
            .init(keyCode: 9, commandOnly: true),             // ⌘V
            .init(keyCode: PanelKeyRouting.cKeyCode, commandOnly: false),  // ⌘⇧C：带修饰键不算 ⌘C
            .init(keyCode: 36, commandOnly: true),            // ⌘回车
        ]
        for key in keys {
            XCTAssertEqual(
                PanelKeyRouting.action(for: key, panelIsKey: true),
                .passThrough,
                "keyCode \(key.keyCode) commandOnly=\(key.commandOnly) 应放行"
            )
        }
    }

    /// 没点过面板（面板不是 key 窗口）：Esc、⌘C、普通按键全部放行，被翻译 App 照常收到。
    func testAllKeysPassThroughWhenPanelNotKey() {
        let keys: [PanelKeyRouting.Key] = [.escape, .commandC, .init(keyCode: 0, commandOnly: false)]
        for key in keys {
            XCTAssertEqual(
                PanelKeyRouting.action(for: key, panelIsKey: false),
                .passThrough,
                "面板不是 key 窗口时 keyCode \(key.keyCode) 必须放行"
            )
        }
    }

    /// 从真实 keyDown 事件提取路由输入：⌘C 成立、⌘⇧C 不成立。
    func testKeyExtractedFromEvent() {
        XCTAssertEqual(PanelKeyRouting.key(from: keyDown(keyCode: 8, modifiers: .command)), .commandC)
        XCTAssertEqual(
            PanelKeyRouting.key(from: keyDown(keyCode: 8, modifiers: [.command, .shift])),
            .init(keyCode: 8, commandOnly: false),
            "⌘⇧C 不当 ⌘C 处理"
        )
        XCTAssertEqual(PanelKeyRouting.key(from: keyDown(keyCode: 53)), .escape)
    }

    func testBobStyleShortcutsOnlyApplyToKeyPanel() {
        let shortcuts: [(UInt16, PanelKeyRouting.Action)] = [
            (13, .close), (14, .refine), (15, .retry), (35, .pin), (1, .favorite),
        ]
        for (code, expected) in shortcuts {
            let key = PanelKeyRouting.Key(keyCode: code, commandOnly: true)
            XCTAssertEqual(PanelKeyRouting.action(for: key, panelIsKey: true), expected)
            XCTAssertEqual(PanelKeyRouting.action(for: key, panelIsKey: false), .passThrough)
            XCTAssertEqual(PanelKeyRouting.action(for: .init(keyCode: code, commandOnly: false), panelIsKey: true), .passThrough)
        }
    }

    func testCapsLockDoesNotDisableCommandShortcuts() {
        let shortcuts: [(UInt16, PanelKeyRouting.Action)] = [
            (8, .copy), (13, .close), (14, .refine), (15, .retry), (35, .pin), (1, .favorite),
        ]
        for (code, expected) in shortcuts {
            let key = PanelKeyRouting.key(from: keyDown(keyCode: code, modifiers: [.command, .capsLock]))
            XCTAssertEqual(PanelKeyRouting.action(for: key, panelIsKey: true), expected)
        }
        XCTAssertFalse(PanelKeyRouting.isCommandOnly([.command, .capsLock, .shift]))
    }

    func testCommandERefinesSystemTranslationAndExplainsLocalDictionary() async {
        XCTAssertEqual(PanelKeyRouting.action(for: .commandE, panelIsKey: true), .refine)
        XCTAssertEqual(PanelKeyRouting.action(for: .commandE, panelIsKey: false), .passThrough)
        XCTAssertEqual(
            PanelKeyRouting.key(from: keyDown(keyCode: 14, modifiers: [.command, .shift])),
            .init(keyCode: 14, commandOnly: false)
        )

        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let systemPort = KeyRoutingSystemPort(statuses: [pair: .installed], translation: "本地译文")
        let cloudPort = StubTranslationPort(translation: "云端精译")
        reader = MockSelectionReader(selection: nil)
        session = TranslationSession(service: cloudPort, settings: { LLMSettings() }, systemEngine: systemPort)
        controller = TranslationPanelController(
            selectionReader: reader,
            pasteboard: pasteboard,
            makeSession: { [unowned self] in self.session }
        )
        controller.show(
            captured: CapturedText(text: "hello world", method: .accessibility, frame: NSRect(x: 400, y: 400, width: 80, height: 16)),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .systemTranslation)
        await clickInsidePanel()

        XCTAssertTrue(controller.handleKey(.commandE))
        await waitUntil {
            self.session.phase?.content == .done && self.session.phase?.translation == "云端精译"
        }
        XCTAssertEqual(cloudPort.callCount, 1)

        XCTAssertTrue(controller.handleKey(.commandE), "云端结果下 ⌘E 无操作")
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(cloudPort.callCount, 1)

        controller.dismiss()

        let dictCloudPort = StubTranslationPort(translation: "此处指河岸。")
        session = TranslationSession(service: dictCloudPort, settings: { LLMSettings() })
        controller = TranslationPanelController(
            selectionReader: reader,
            pasteboard: pasteboard,
            makeSession: { [unowned self] in self.session }
        )
        controller.show(
            captured: CapturedText(text: "bank", method: .accessibility, frame: NSRect(x: 400, y: 400, width: 80, height: 16)),
            action: .translate
        )
        XCTAssertEqual(session.phase?.engineSource, .localDictionary)
        XCTAssertEqual(session.phase?.content, .done)
        await clickInsidePanel()

        XCTAssertTrue(controller.handleKey(.commandE))
        await waitUntil {
            self.session.phase?.content == .done && self.session.phase?.engineSource != .localDictionary
        }
        XCTAssertEqual(dictCloudPort.callCount, 1)
        XCTAssertEqual(session.phase?.translation, "此处指河岸。")
        controller.dismiss()

        let unconfiguredCloudPort = StubTranslationPort(requiresConfiguredAPIKey: true, translation: "不应触发")
        session = TranslationSession(service: unconfiguredCloudPort, settings: { LLMSettings(apiKey: "") }, systemEngine: systemPort)
        controller = TranslationPanelController(
            selectionReader: reader,
            pasteboard: pasteboard,
            settings: { LLMSettings(apiKey: "") },
            makeSession: { [unowned self] in self.session },
            providerProfiles: { [] }
        )
        controller.show(
            captured: CapturedText(text: "hello world", method: .accessibility, frame: NSRect(x: 400, y: 400, width: 80, height: 16)),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        let completedSystemPhase = session.phase
        await clickInsidePanel()
        XCTAssertTrue(controller.handleKey(.commandE))
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(session.phase, completedSystemPhase)
        XCTAssertEqual(unconfiguredCloudPort.callCount, 0)
        controller.dismiss()

        session = TranslationSession(service: unconfiguredCloudPort, settings: { LLMSettings(apiKey: "") })
        controller = TranslationPanelController(
            selectionReader: reader,
            pasteboard: pasteboard,
            settings: { LLMSettings(apiKey: "") },
            makeSession: { [unowned self] in self.session },
            providerProfiles: { [] }
        )
        controller.show(
            captured: CapturedText(text: "bank", method: .accessibility, frame: NSRect(x: 400, y: 400, width: 80, height: 16)),
            action: .translate
        )
        XCTAssertEqual(session.phase?.engineSource, .localDictionary)
        let completedDictPhase = session.phase
        await clickInsidePanel()
        XCTAssertTrue(controller.handleKey(.commandE))
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(session.phase, completedDictPhase)
        XCTAssertEqual(unconfiguredCloudPort.callCount, 0)
        controller.dismiss()
    }

    func testOriginalSelectionCanBeCopiedBeforeTranslationCompletesOrAfterFailure() async {
        for fails in [false, true] {
            showPanel(selection: "hello", port: StubTranslationPort(blocksOrFails: true, fails: fails))
            controller.togglePin()
            await waitUntil {
                fails ? self.session.phase?.content == .failed("test failure") : self.session.phase?.content == .streaming
            }
            await clickInsidePanel()
            setPasteboard("unchanged")
            XCTAssertTrue(controller.handleKey(.commandC))
            XCTAssertEqual(reader.readCount, 1)
            XCTAssertEqual(pasteboard.string(forType: .string), "hello")
            controller.dismiss()
        }
    }

    func testWithoutSelectionStreamingCopyDoesNotReplaceClipboard() async {
        showPanel(port: StubTranslationPort(blocksOrFails: true))
        controller.togglePin()
        await waitUntil { self.session.phase?.content == .streaming }
        await clickInsidePanel()
        setPasteboard("unchanged")
        XCTAssertTrue(controller.handleKey(.commandC))
        XCTAssertEqual(reader.readCount, 1)
        XCTAssertEqual(pasteboard.string(forType: .string), "unchanged")
        controller.dismiss()
    }

    // MARK: - 控制器接线

    /// 点过面板后 Esc 关闭面板（并停掉会话）。
    func testEscapeClosesPanelAfterClick() async {
        showPanel()
        await waitUntil { self.session.phase?.content == .done }
        await clickInsidePanel()

        XCTAssertTrue(controller.handleKey(.escape))
        XCTAssertNil(session.phase, "Esc 关闭面板并停止会话")
        XCTAssertNil(controller.panelFrame, "面板已关闭")
    }

    /// 没点过面板的放行（Esc / ⌘C / 修饰组合）由 PanelKeyRouting 纯函数与
    /// 矩阵盖住（工单 #52 分流），不再各开真窗口镜像。

    /// ⌘C 无选区：复制译文全文（与快捷条「复制」同一份文本）。
    func testCommandCCopiesFullTranslationWithoutSelection() async {
        showPanel(selection: nil)
        await waitUntil { self.session.phase?.content == .done }
        await clickInsidePanel()

        XCTAssertTrue(controller.handleKey(.commandC))
        XCTAssertEqual(pasteboard.string(forType: .string), "你好，世界")
        XCTAssertEqual(reader.readCount, 1, "先问选区，再决定复制什么")
        controller.dismiss()
    }

    /// ⌘C 有选区：复制选区，不是全文。
    func testCommandCCopiesSelectionWhenPresent() async {
        showPanel(selection: "世界")
        await waitUntil { self.session.phase?.content == .done }
        await clickInsidePanel()

        XCTAssertTrue(controller.handleKey(.commandC))
        XCTAssertEqual(pasteboard.string(forType: .string), "世界")
        controller.dismiss()
    }

    func testClickInsidePanelTakesKey() async throws {
        showPanel()
        let frame = try XCTUnwrap(controller.panelFrame, "show 后面板应已定位")

        controller.handleLocalMouseDown(at: NSPoint(x: frame.midX, y: frame.midY))
        await waitUntil { self.controller.panelIsKeyWindow }
        controller.dismiss()
    }

    // MARK: - 驱动辅助

    func testCommandSRejectsWhitespaceAndTogglesCompletedTextAndScreenshotFavorites() async throws {
        let store = FavoriteStore(inMemory: true)
        for (translation, screenshot) in [(" \t\n\u{3000}", false), ("你好", false), ("图片译文", true)] {
            let port = StubTranslationPort(translation: translation)
            session = TranslationSession(
                service: port,
                settings: { LLMSettings() },
                recognizeImageText: { _ in .text("screenshot text") }
            )
            controller = TranslationPanelController(
                pasteboard: pasteboard,
                makeSession: { [unowned self] in self.session }, favoriteStore: store
            )
            if screenshot {
                controller.show(
                    image: CapturedImage(pngData: Data([1]), pixelSize: CGSize(width: 1, height: 1)),
                    selectionFrame: nil
                )
            } else {
                controller.show(captured: CapturedText(text: "hello world", method: .accessibility), action: .translate)
            }
            let expectsWhitespaceFailure = translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            await waitUntil {
                if expectsWhitespaceFailure {
                    if case .failed = self.session.phase?.content { return true }
                    return false
                }
                return self.session.phase?.content == .done
            }
            await clickInsidePanel()
            let key = PanelKeyRouting.Key(keyCode: 1, commandOnly: true)
            XCTAssertTrue(controller.handleKey(key))
            if translation == "你好" || screenshot {
                let record = try XCTUnwrap(store.favorites.first)
                XCTAssertEqual(record.translation, translation)
                XCTAssertEqual(record.fromScreenshot, screenshot)
                XCTAssertEqual(record.original, screenshot ? nil : "hello world")
                XCTAssertTrue(controller.handleKey(key), "同一结果再次按键取消收藏")
            }
            XCTAssertTrue(store.favorites.isEmpty)
            controller.dismiss()
        }
    }

    func testCopyFromKeyboardCopiesCombinedDictionarySummaryAndPreservesMatchingPasteboardSelection() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let port = StubTranslationPort(translation: "在此句中指“河岸”。")
        reader = MockSelectionReader(selection: nil)
        session = TranslationSession(service: port, settings: { LLMSettings() })
        controller = TranslationPanelController(
            selectionReader: reader,
            pasteboard: pasteboard,
            makeSession: { [unowned self] in self.session }
        )
        defer { controller.dismiss() }

        controller.show(
            captured: CapturedText(text: "bank", method: .accessibility),
            action: .translate
        )
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertTrue(session.phase?.isPureLocalDictionaryResult == true)
        session.explainDictionaryInContext()
        await waitUntil { self.session.phase?.content == .done && self.session.phase?.isPureLocalDictionaryResult == false }
        let entry = try XCTUnwrap(session.phase?.dictionaryEntry)

        controller.copyFromKeyboard()
        XCTAssertEqual(
            pasteboard.string(forType: .string),
            "\(entry.formattedSummary)\n\n在此句中指“河岸”。"
        )

        reader.selection = "河岸"
        controller.copyFromKeyboard()
        XCTAssertEqual(pasteboard.string(forType: .string), "河岸")

        let markerType = NSPasteboard.PasteboardType("dev.lin.glance.selection-marker")
        pasteboard.clearContents()
        pasteboard.setString("河岸", forType: .string)
        pasteboard.setData(Data([0x2A]), forType: markerType)
        let beforeChangeCount = pasteboard.changeCount

        controller.copyFromKeyboard()
        XCTAssertEqual(
            pasteboard.changeCount,
            beforeChangeCount,
            "剪贴板已含相同选区文本时不重复清空覆盖富文本载荷"
        )
        XCTAssertEqual(pasteboard.data(forType: markerType), Data([0x2A]))
    }

    func testPanelCopyStateRapidFlashDoesNotCancelNewFlashEarly() async throws {
        let state = PanelCopyState(duration: .milliseconds(120))
        state.flash()
        try await Task.sleep(for: .milliseconds(60))
        state.flash()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(state.isCopied, "第二次 flash 应取消第一次定时复位，避免提前熄灭")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(state.isCopied, "第二次 flash 期满后应自动复位")
    }

    func testStalePanelFavoriteDeletedExternallyRecoversOnNextToggle() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let favorites = FavoriteStore(inMemory: true)
        let port = StubTranslationPort(translation: "你好，世界")
        reader = MockSelectionReader(selection: nil)
        session = TranslationSession(service: port, settings: { LLMSettings() })
        controller = TranslationPanelController(
            selectionReader: reader,
            pasteboard: pasteboard,
            makeSession: { [unowned self] in self.session },
            favoriteStore: favorites
        )
        defer { controller.dismiss() }

        controller.show(
            captured: CapturedText(text: "hello", method: .accessibility, frame: NSRect(x: 400, y: 400, width: 80, height: 16)),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        await clickInsidePanel()

        XCTAssertTrue(controller.handleKey(PanelKeyRouting.Key(keyCode: 1, commandOnly: true)))
        XCTAssertEqual(favorites.favorites.count, 1)
        let firstID = try XCTUnwrap(favorites.favorites.first?.id)

        XCTAssertTrue(favorites.remove(firstID, allowsUndo: true))
        XCTAssertTrue(favorites.favorites.isEmpty)

        XCTAssertTrue(controller.handleKey(PanelKeyRouting.Key(keyCode: 1, commandOnly: true)))
        XCTAssertEqual(favorites.favorites.count, 1, "收藏窗删除条目后，面板再次点击收藏应重新加入而非死锁")
        XCTAssertNotEqual(favorites.favorites.first?.id, firstID)
    }

    func testLayoutAwareASCIIShortcutsRespectAZERTYAndIgnoreModifiedEscape() throws {
        let azertyCmdZ = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: 0, context: nil, characters: "z", charactersIgnoringModifiers: "z",
            isARepeat: false, keyCode: 13
        ))
        XCTAssertEqual(
            PanelKeyRouting.action(for: PanelKeyRouting.key(from: azertyCmdZ), panelIsKey: true),
            .passThrough,
            "AZERTY 下 ⌘Z（物理键位 13）不得误关面板"
        )

        let azertyCmdW = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: 0, context: nil, characters: "w", charactersIgnoringModifiers: "w",
            isARepeat: false, keyCode: 6
        ))
        XCTAssertEqual(
            PanelKeyRouting.action(for: PanelKeyRouting.key(from: azertyCmdW), panelIsKey: true),
            .close,
            "AZERTY 下 ⌘W（物理键位 6）应按字符匹配关闭面板"
        )

        let nonASCIIIMECmdW = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: 0, context: nil, characters: "ω", charactersIgnoringModifiers: "ω",
            isARepeat: false, keyCode: 13
        ))
        XCTAssertEqual(
            PanelKeyRouting.action(for: PanelKeyRouting.key(from: nonASCIIIMECmdW), panelIsKey: true),
            .close,
            "非拉丁布局回退到物理键位"
        )

        for flags: NSEvent.ModifierFlags in [[.option], [.command], [.control], [.shift]] {
            let modifiedEsc = keyDown(keyCode: PanelKeyRouting.escapeKeyCode, modifiers: flags)
            XCTAssertEqual(
                PanelKeyRouting.action(for: PanelKeyRouting.key(from: modifiedEsc), panelIsKey: true),
                .passThrough,
                "带修饰键的 Esc 不应触发关闭"
            )
        }
    }

    func testCopySelectionSanitizesSyntheticMarkdownThinSpaces() {
        let raw = "使用\(DesignTokens.Typography.cjkThinSpace)Swift5\(DesignTokens.Typography.cjkThinSpace)并运行\(PanelMarkdown.inlineCodeThinSpace)npm test\(PanelMarkdown.inlineCodeThinSpace)"
        let selectionReader = MockSelectionReader(selection: raw)
        pasteboard.clearContents()
        pasteboard.setString(raw, forType: .string)

        let copied = PanelKeyRouting.copySelectionIfPresent(from: selectionReader, to: pasteboard, copyState: nil)
        XCTAssertTrue(copied)
        XCTAssertEqual(pasteboard.string(forType: .string), "使用Swift5并运行npm test")
    }

    private func keyDown(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: keyCode
        )!
    }

    private func setPasteboard(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// 弹出面板：会话吐一个增量后结束（译文就位），面板按 show 的现状显示。
    private func showPanel(selection: String? = nil, port: StubTranslationPort = StubTranslationPort()) {
        reader = MockSelectionReader(selection: selection)
        session = TranslationSession(service: port, settings: { LLMSettings() })
        controller = TranslationPanelController(
            selectionReader: reader,
            pasteboard: pasteboard,
            makeSession: { [unowned self] in self.session }
        )
        controller.show(
            captured: CapturedText(
                text: "hello world", method: .accessibility,
                frame: NSRect(x: 400, y: 400, width: 80, height: 16)
            ),
            action: .translate
        )
    }

    /// 点面板前置：唯一实例守卫 + 激活宿主，让窗口服务器的 key 授予确定
    /// （工单 #38：旁跑真实 Glance 时 key 授予间歇性迟到/不授予）。
    private func primeForClick() async {
        await requireSoleGlanceInstance()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 模拟「点面板」：本地鼠标监视器按屏幕坐标判定内外。成为 key 由窗口系统落地，
    /// 轮询一下等它生效（主 actor 高负载下可能晚几毫秒）。
    private func clickInsidePanel() async {
        guard let frame = controller.panelFrame else {
            XCTFail("面板未显示——showPanel 后 panelFrame 不应为空")
            return
        }
        await primeForClick()
        controller.handleLocalMouseDown(at: NSPoint(x: frame.midX, y: frame.midY))
        await waitUntil { self.controller.panelIsKeyWindow }
    }
}

/// 选区读取替身：直接给结论，不碰响应链与剪贴板。
@MainActor
private final class MockSelectionReader: PanelSelectionReading {
    private(set) var readCount = 0
    var selection: String?

    init(selection: String?) {
        self.selection = selection
    }

    func selectedText() -> String? {
        readCount += 1
        return selection
    }
}

/// 翻译端口替身：一个增量后正常结束，把会话推到 done（译文就位供复制断言）。
private final class StubTranslationPort: TranslationPort, @unchecked Sendable {
    let requiresConfiguredAPIKey: Bool
    let blocksOrFails: Bool
    let fails: Bool
    let translation: String
    private let lock = NSLock()
    private var invocations = 0

    var callCount: Int { lock.withLock { invocations } }

    init(
        requiresConfiguredAPIKey: Bool = false,
        blocksOrFails: Bool = false,
        fails: Bool = false,
        translation: String = "你好，世界"
    ) {
        self.requiresConfiguredAPIKey = requiresConfiguredAPIKey
        self.blocksOrFails = blocksOrFails
        self.fails = fails
        self.translation = translation
    }

    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        lock.withLock { invocations += 1 }
        return LLMStream { continuation in
            if blocksOrFails {
                if fails { continuation.finish(throwing: LLMError(.network("test failure"))) }
                return
            }
            continuation.yield(.text(translation))
            continuation.finish()
        }
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        lock.withLock { invocations += 1 }
        return LLMStream { continuation in
            continuation.yield(.text(translation))
            continuation.finish()
        }
    }
}

private final class KeyRoutingSystemPort: SystemTranslationPort {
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
