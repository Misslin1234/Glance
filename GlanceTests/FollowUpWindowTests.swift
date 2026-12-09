import AppKit
import SwiftUI
import XCTest
@testable import Glance

/// 追问窗口（工单 #60）的真实接线：显式进入的激活与输入焦点、同结果复用并保留
/// 草稿与问答、不同解释开新窗、真实关窗取消并清除、原译文面板的关闭与重发
/// 不影响已打开的追问。
@MainActor
final class FollowUpWindowTests: XCTestCase {
    private var port: WindowStubPort!
    private var preWarm: FollowUpPreWarmStub!
    private var controller: FollowUpWindowController!
    private var panel: TranslationPanelController?

    override func setUp() async throws {
        try await super.setUp()
        await requireSoleGlanceInstance()
        port = WindowStubPort()
        preWarm = FollowUpPreWarmStub()
        controller = FollowUpWindowController(
            port: port,
            settingsForProvider: { _ in .ready(LLMSettings(apiKey: "test-key")) },
            preWarm: preWarm
        )
    }

    override func tearDown() async throws {
        panel?.dismiss()
        for id in controller.openResultIDs {
            controller.windowForTesting(resultID: id)?.close()
        }
        try await super.tearDown()
    }

    func testFollowUpProductionWindowRendersReadingWaitingStoppedAndMinimumSizes() async throws {
        var seed = FollowUpSeed.fixture()
        seed.initialExplanation = "# 闭包为什么能记住变量？\n\n闭包是可以保存并在之后调用的一段代码。它会捕获定义时周围的值，因此离开原来的作用域后，仍然可以使用这些值。\n\n## 用一个计数器理解\n\n**捕获**表示保存所需的上下文，并不意味着复制整个程序。调用 `increment()` 时，计数器会在上一次的值上继续增加。\n\n- 定义时：捕获外部变量。\n- 调用时：读取或更新已经捕获的值。\n\n```swift\nvar count = 0\nlet increment = { count += 1 }\n```\n\nIn Swift, a closure captures values from its surrounding context. The captured state can outlive the original function call."
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        for (name, size, dark) in [
            ("follow-up-standard", DesignTokens.FollowUp.initialSize, false),
            ("follow-up-minimum", DesignTokens.FollowUp.minimumSize, false),
            ("follow-up-dark", DesignTokens.FollowUp.initialSize, true),
        ] {
            window.setContentSize(size)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try await Task.sleep(for: .milliseconds(180))
            try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: name)
        }
        window.appearance = NSAppearance(named: .aqua)
        port.behaviors = [.hang]
        session.draft = "请用一个没有编程背景的人也能理解的例子解释。"
        session.submit()
        await waitUntil { session.isStreaming && self.port.calls.count == 1 }
        try await Task.sleep(for: .milliseconds(180))
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-waiting")
        session.stop()
        try await Task.sleep(for: .milliseconds(180))
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-stopped")
        XCTAssertEqual(session.seed, seed)
    }

    func testLargeTypeAndLongProviderNameFitMinimumWindow() async throws {
        controller = FollowUpWindowController(port: port,
            settingsForProvider: { _ in .ready(LLMSettings(apiKey: "test-key")) },
            readingTextSize: { ReadingTextSize(pointOffset: ReadingTextSize.maxOffset) })
        var seed = FollowUpSeed.fixture()
        seed.providerProfileName = "用于日常学习和编程解释的长服务名称"
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        window.setContentSize(DesignTokens.FollowUp.minimumSize)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNotNil(accessibleButton("查看原文", in: window))
        XCTAssertNotNil(accessibleButton("复制对话", in: window))
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-large-type-minimum")
    }

    /// 显式进入：普通窗口激活在前台，输入框立即可输入。
    func testUnpromptedInputAndCopyButtonsPreserveMarkdown() async throws {
        let vault = ClipboardVault(pasteboard: .general)
        let snapshot = vault.save()
        defer { vault.restore(snapshot) }
        port.behaviors = [.deltaThenHang(["**回答**\n\n```swift\nreturn 1\n", "```"])]
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        XCTAssertNil(accessibleButton("说简单点", in: window))
        XCTAssertNil(accessibleButton("举个例子", in: window))
        XCTAssertTrue(session.draft.isEmpty)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertTrue(editor.string.isEmpty)
        XCTAssertTrue(port.calls.isEmpty)
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("复制初始解释", in: window))))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), seed.initialExplanation)
        editor.insertText("举个例子，用代码说明", replacementRange: editor.selectedRange())
        await waitUntil { session.draft == "举个例子，用代码说明" }
        try await Task.sleep(for: .milliseconds(50))
        NSApp.sendEvent(try returnEvent(in: window, modifiers: [.command]))
        await waitUntil { session.turns.last?.answer.contains("```swift") == true }
        XCTAssertEqual(port.calls.first?.question, "举个例子，用代码说明")
        await waitUntil { editor.string.isEmpty }
        editor.insertText("下一问", replacementRange: editor.selectedRange())
        await waitUntil { session.draft == "下一问" }
        window.sendEvent(try returnEvent(in: window))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(port.calls.count, 1, "生成中回车不能发起并发请求")
        XCTAssertEqual(session.draft, "下一问", "生成中回车不插入换行")
        await waitUntil { session.turns.last?.answer == "**回答**\n\n```swift\nreturn 1\n```" }
        XCTAssertNil(accessibleButton("发送", in: window), "流式期间只显示停止，不并排显示禁用发送")
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("停止", in: window))))
        await waitUntil { !session.isStreaming && self.accessibleButton("发送", in: window) != nil }
        await waitUntil { self.accessibleButton("复制回答", in: window) != nil }
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("复制回答", in: window))))
        await waitUntil { NSPasteboard.general.string(forType: .string) == "**回答**\n\n```swift\nreturn 1\n```" }
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "**回答**\n\n```swift\nreturn 1\n```")
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("复制对话", in: window))))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), session.transcriptForCopy)
        XCTAssertTrue(NSPasteboard.general.string(forType: .string)?.contains("未完成：已停止生成") == true)
        XCTAssertEqual(session.draft, "下一问")
        XCTAssertEqual(port.calls.count, 1)
        XCTAssertEqual(session.seed, seed)
    }

    func testFirstOpenActivatesWindowAndFocusesInput() throws {
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)

        XCTAssertEqual(controller.openResultIDs, [seed.resultID])
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        XCTAssertTrue(window is OpticalStudyWindow)
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.title, FollowUpSourcePresentation.windowTopicTitle(from: seed.originalText))
        XCTAssertEqual(NSApp.keyWindow, window, "明确点击「继续问」后激活追问窗口")
        XCTAssertTrue(window.firstResponder is NSTextView, "聚焦输入框")
        XCTAssertEqual(preWarm.calls, 1, "打开追问窗口应触发连接预热")
        XCTAssertTrue(port.calls.isEmpty, "打开窗口本身不发请求")
    }

    func testPlainReturnSendsMessageAndDoesNotAppendNewline() async throws {
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("一个问题", replacementRange: editor.selectedRange())
        await waitUntil { session.draft == "一个问题" }
        try await Task.sleep(for: .milliseconds(50))
        window.sendEvent(try returnEvent(in: window))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(port.calls.count, 1, "用户按回车应发送，不应插入换行")
        XCTAssertEqual(port.calls.first?.question, "一个问题")
        XCTAssertEqual(session.draft, "")
    }

    func testReturnDuringCompositionAndEmptyDraftDoesNotSend() async throws {
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        window.sendEvent(try returnEvent(in: window))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(session.draft.isEmpty)
        XCTAssertTrue(port.calls.isEmpty)
        editor.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0), replacementRange: editor.selectedRange())
        XCTAssertTrue(editor.hasMarkedText())
        window.sendEvent(try returnEvent(in: window))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(port.calls.isEmpty, "组合中的回车交给输入法确认候选")
        XCTAssertTrue(session.turns.isEmpty)
        editor.unmarkText()
        editor.insertText("中文问题", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        await waitUntil { session.draft == "中文问题" }
        try await Task.sleep(for: .milliseconds(50))
        window.sendEvent(try returnEvent(in: window))
        await waitUntil { self.port.calls.count == 1 }
        XCTAssertEqual(port.calls.first?.question, "中文问题")
    }

    func testShiftReturnInsertsNewlineAndCommandReturnSubmits() async throws {
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("第一行", replacementRange: editor.selectedRange())
        window.sendEvent(try returnEvent(in: window, modifiers: [.shift]))
        await waitUntil { session.draft == "第一行\n" }
        XCTAssertEqual(session.draft, "第一行\n")
        XCTAssertTrue(port.calls.isEmpty, "Shift+Enter 只换行，不提交问题")

        editor.insertText("第二行", replacementRange: editor.selectedRange())
        await waitUntil { session.draft == "第一行\n第二行" }
        // 绑定先同步草稿，SwiftUI 下一轮渲染才更新发送按钮的禁用态。
        try await Task.sleep(for: .milliseconds(50))
        NSApp.sendEvent(try returnEvent(in: window, modifiers: [.command]))
        await waitUntil { session.turns.first?.isDone == true }

        XCTAssertEqual(port.calls.count, 1, "⌘Enter 通过实际窗口快捷键发送一次")
        XCTAssertEqual(session.turns.first?.question, "第一行\n第二行")
        XCTAssertEqual(session.draft, "", "提交后输入框清空")

        // 同一真实输入框继续第二、第三轮：绑定与快捷键仍可发送，先前内容保持可见。
        for (index, question) in ["你刚才说的回答是什么意思？", "再举个例子"].enumerated() {
            await waitUntil { editor.string.isEmpty }
            editor.insertText(question, replacementRange: editor.selectedRange())
            await waitUntil { session.draft == question }
            try await Task.sleep(for: .milliseconds(50))
            NSApp.sendEvent(try returnEvent(in: window, modifiers: [.command]))
            await waitUntil { session.turns.count == index + 2 && session.turns.last?.isDone == true }
        }
        XCTAssertEqual(session.turns.map(\.question), ["第一行\n第二行", "你刚才说的回答是什么意思？", "再举个例子"])
        XCTAssertEqual(port.calls.last?.history, [
            FollowUpExchange(question: "第一行\n第二行", answer: "回答"),
            FollowUpExchange(question: "你刚才说的回答是什么意思？", answer: "回答"),
        ])
        XCTAssertEqual(session.turns.map(\.answer), ["回答", "回答", "回答"], "窗口的可见问答数据保留三轮回答")
    }

    /// 通过真实窗口的可访问按钮执行停止与重试，而不是直接调用会话方法。
    func testWindowStopAndRetryButtonsAffectOnlyTheirOwnRequest() async throws {
        port.behaviors = [.deltaThenHang(["已经生成", "的部分回答"]), .hang, .deltas(["完整重试回答"])]
        let first = FollowUpSeed.fixture()
        let second = FollowUpSeed.fixture()
        controller.open(seed: first)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: first.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: first.resultID))
        session.draft = "原问题"
        session.submit()
        await waitUntil { session.turns.last?.answer == "已经生成的部分回答" }
        session.draft = "下一条草稿"
        controller.open(seed: second)
        let other = try XCTUnwrap(controller.sessionForTesting(resultID: second.resultID))
        other.draft = "另一个窗口的问题"
        other.submit()
        await waitUntil { port.calls.count == 2 }

        await waitUntil { self.accessibleButton("停止", in: window) != nil }
        let stop = try XCTUnwrap(accessibleButton("停止", in: window))
        XCTAssertTrue(press(stop))
        await waitUntil { !session.isStreaming }
        XCTAssertEqual(session.turns.last?.status, .stopped)
        XCTAssertEqual(session.turns.last?.answer, "已经生成的部分回答")
        await waitUntil { self.port.hangTerminations == 1 }
        XCTAssertTrue(other.isStreaming, "一个窗口的停止不能取消另一个窗口")
        XCTAssertEqual(session.draft, "下一条草稿")
        await waitUntil { self.accessibleButton("重试", in: window) != nil }
        let retry = try XCTUnwrap(accessibleButton("重试", in: window))
        XCTAssertTrue(press(retry))
        await waitUntil { session.turns.last?.isDone == true }
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(session.turns.last?.question, "原问题")
        XCTAssertEqual(session.turns.last?.answer, "完整重试回答")
        XCTAssertTrue(other.isStreaming, "另一个窗口仍能继续生成")
        XCTAssertEqual(port.calls.last?.history, [])
        window.close()
        XCTAssertTrue(other.isStreaming, "关闭重试完成窗口也不影响另一个窗口")
    }

    /// SwiftUI 的可访问元素可以是 Objective-C 转发代理：按公开可访问性 selector
    /// 读取，不要求代理声明遵循 NSAccessibilityProtocol，也不读取私有视图层级。
    private func accessibleButton(_ label: String, in element: NSObject) -> NSObject? {
        let role = accessibilityValue("accessibilityRole", on: element) as? String
        let name = accessibilityValue("accessibilityLabel", on: element) as? String
            ?? accessibilityValue("accessibilityTitle", on: element) as? String
        if role == NSAccessibility.Role.button.rawValue && name == label { return element }
        for child in accessibilityValue("accessibilityChildren", on: element) as? [NSObject] ?? [] {
            if let button = accessibleButton(label, in: child) { return button }
        }
        return nil
    }

    func testWindowBudgetKeepsDraftAndRestartRequiresExplicitConfirmation() async throws {
        let vault = ClipboardVault(pasteboard: .general)
        let snapshot = vault.save()
        defer { vault.restore(snapshot) }
        port.behaviors = [.deltas(["已有成功回答"]), .hang, .deltas(["重新开始后的回答"])]
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        session.draft = "已有问题"
        session.submit()
        await waitUntil { session.turns.last?.isDone == true }
        let saved = session.turns
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        await waitUntil { editor.string.isEmpty }
        let oversized = String(repeating: "问", count: FollowUpBudget.questionCharacters + 1)
        editor.insertText(oversized, replacementRange: editor.selectedRange())
        await waitUntil { session.draft == oversized }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(containsAccessibleText("问题字数 \(FollowUpBudget.questionCharacters + 1)", in: window))
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-over-budget")
        NSApp.sendEvent(try returnEvent(in: window, modifiers: [.command]))
        await waitUntil { session.statusMessage != nil }
        XCTAssertEqual(session.draft, oversized)
        XCTAssertEqual(session.turns, saved)
        XCTAssertEqual(port.calls.count, 1)
        await waitUntil { self.containsAccessibleText("问题超过 \(FollowUpBudget.questionCharacters)", in: window) }
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("复制对话", in: window))))
        let copiedBeforeRestart = try XCTUnwrap(NSPasteboard.general.string(forType: .string))
        XCTAssertTrue(copiedBeforeRestart.contains("已有问题"))
        XCTAssertTrue(copiedBeforeRestart.contains("已有成功回答"))
        XCTAssertTrue(copiedBeforeRestart.contains(seed.originalText))
        XCTAssertFalse(copiedBeforeRestart.contains(oversized))
        XCTAssertEqual(port.calls.count, 1)
        let restart = try XCTUnwrap(accessibleCustomAction("开始新的追问", in: window))
        XCTAssertTrue(restart.handler?() == true)
        await waitUntil { !window.sheets.isEmpty }
        var confirmation = try XCTUnwrap(window.sheets.first)
        XCTAssertTrue(containsAccessibleText("清除当前问答和草稿", in: confirmation))
        // 原生确认 sheet 的可访问动作以结果状态验证，不依赖代理的返回值。
        _ = press(try XCTUnwrap(accessibleButton("取消", in: confirmation)))
        await waitUntil { window.sheets.isEmpty }
        XCTAssertEqual(session.draft, oversized)
        XCTAssertEqual(session.turns, saved)

        session.draft = "生成中重置的问题"
        session.submit()
        await waitUntil { port.calls.count == 2 }
        session.draft = "未发送草稿"
        XCTAssertTrue(restart.handler?() == true)
        await waitUntil { !window.sheets.isEmpty }
        confirmation = try XCTUnwrap(window.sheets.first)
        _ = press(try XCTUnwrap(accessibleButton("清除并重新开始", in: confirmation)))
        await waitUntil { window.sheets.isEmpty && session.turns.isEmpty }
        await waitUntil { self.port.hangTerminations == 1 }
        XCTAssertEqual(session.seed, seed)
        XCTAssertEqual(session.draft, "")
        XCTAssertNil(session.statusMessage)
        XCTAssertEqual(port.calls.count, 2, "确认重置不自动请求")
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), copiedBeforeRestart, "先复制的问答不因重置丢失")
        await waitUntil { window.firstResponder is NSTextView }
        let newEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        await waitUntil { newEditor.string.isEmpty }
        newEditor.insertText("新问题", replacementRange: newEditor.selectedRange())
        await waitUntil { session.draft == "新问题" }
        try await Task.sleep(for: .milliseconds(50))
        NSApp.sendEvent(try returnEvent(in: window, modifiers: [.command]))
        await waitUntil { session.turns.last?.isDone == true }
        XCTAssertEqual(port.calls.last?.history, [])
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(session.turns.last?.answer, "重新开始后的回答")
    }

    func testNewAnswerStartsAtBeginningAndStreamingPreservesReadingPositionAndFocus() async throws {
        port.behaviors = [.deltaThenHang(["回答开头", "\n\n"])]
        let seed = FollowUpSeed.fixture(initialExplanation: String(repeating: "初始解释中的一段。\n\n", count: 100))
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        let readingScroll = try XCTUnwrap(scrollViews(in: try XCTUnwrap(window.contentView)).first {
            !($0.documentView is NSTextView)
        })
        session.draft = "请解释"
        session.submit()
        await waitUntil { session.turns.last?.answer == "回答开头\n\n" }
        await waitUntil { readingScroll.contentView.bounds.minY > 100 }
        let beginningOffset = readingScroll.contentView.bounds.minY
        // 生产合并窗口为 50ms；间隔后给下一增量，使追加成为可见内容。
        try await Task.sleep(for: .milliseconds(60))
        port.yield(0, String(repeating: "长回答中的一段。\n\n", count: 100))
        await waitUntil { session.turns.last?.answer.contains("长回答") == true }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(readingScroll.contentView.bounds.minY, beginningOffset, accuracy: 2, "增长不滚到回答末尾")

        // 通过 AppKit 的公开滚动入口回看起点，不固定 SwiftUI 的内部视图层级。
        readingScroll.contentView.scroll(to: .zero)
        readingScroll.reflectScrolledClipView(readingScroll.contentView)
        window.makeFirstResponder(readingScroll)
        let reader = window.firstResponder
        port.yield(0, "新增流式内容")
        await waitUntil { session.turns.last?.answer.contains("新增流式内容") == true }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(readingScroll.contentView.bounds.minY, 0, accuracy: 2)
        XCTAssertTrue(window.firstResponder === reader, "生成状态不抢回输入焦点")
        session.stop()
        let turnID = try XCTUnwrap(session.turns.last?.id)
        session.retry(turnID: turnID)
        await waitUntil { port.calls.count == 2 && readingScroll.contentView.bounds.minY > 100 }
        XCTAssertEqual(readingScroll.contentView.bounds.minY, beginningOffset, accuracy: 2, "同一问题重试也从回答开头阅读")
        XCTAssertTrue(window.firstResponder === reader)
        session.restart()
        await waitUntil { readingScroll.contentView.bounds.minY <= DesignTokens.FollowUp.contentInset + 2 }
    }

    func testImmediateShortAnswerInitiallyAlignsLikeExplicitReturnToLatest() async throws {
        // 立即完成可让终态布局先于首次 scrollTo 到达；重复真实开窗覆盖该时序。
        for _ in 0..<10 {
            port.behaviors = [.deltas(["简短回答。"])]
            let seed = FollowUpSeed.fixture(initialExplanation: String(repeating: "解释中的一段。\n\n", count: 80))
            controller.open(seed: seed)
            let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
            let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
            let reading = try XCTUnwrap(scrollViews(in: try XCTUnwrap(window.contentView)).first { !($0.documentView is NSTextView) })
            session.draft = "当前问题"
            session.submit()
            await waitUntil { session.turns.last?.isDone == true && reading.contentView.bounds.minY > 100 }
            try await Task.sleep(for: .milliseconds(120))
            let initialOffset = reading.contentView.bounds.minY
            reading.contentView.scroll(to: .zero)
            reading.reflectScrolledClipView(reading.contentView)
            await waitUntil { self.accessibleButton("回到最新回答", in: window) != nil }
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("回到最新回答", in: window))))
            await waitUntil { reading.contentView.bounds.minY > 100 }
            try await Task.sleep(for: .milliseconds(120))
            XCTAssertEqual(reading.contentView.bounds.minY, initialOffset, accuracy: 2,
                           "首次定位与主动返回必须同样对齐短回答开头")
            window.close()
        }
    }

    func testOriginalNavigationRestoresBookmarkAndLatestButtonPreservesFocus() async throws {
        port.behaviors = [.deltas(["简短回答。"])]
        var seed = FollowUpSeed.fixture(initialExplanation: String(repeating: "解释中的一段。\n\n", count: 80))
        seed.originalText = String(repeating: "完整原文中的一段。\n", count: 30)
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        let reading = try XCTUnwrap(scrollViews(in: try XCTUnwrap(window.contentView)).first { !($0.documentView is NSTextView) })
        session.draft = "当前问题"
        session.submit()
        await waitUntil { session.turns.last?.isDone == true && reading.contentView.bounds.minY > 100 }
        try await Task.sleep(for: .milliseconds(120))
        let bookmark = reading.contentView.bounds.minY
        // 宽窗（>= 720pt）：左侧抽屉展开与收起都不打断阅读滚动位置。
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("查看原文", in: window))))
        await waitUntil { self.accessibleButton("收起原文", in: window) != nil }
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(reading.contentView.bounds.minY, bookmark, accuracy: 2)
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-original")
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("收起原文", in: window))))
        await waitUntil { self.accessibleButton("查看原文", in: window) != nil }
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(reading.contentView.bounds.minY, bookmark, accuracy: 2)

        // 窄窗（< 720pt）：顶部粘性原文条展开与收起同样零跳滚。
        window.setContentSize(NSSize(width: 600, height: 560))
        try await Task.sleep(for: .milliseconds(120))
        let narrowBookmark = reading.contentView.bounds.minY
        let narrowViewportHeight = reading.contentView.bounds.height
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("查看原文", in: window))))
        await waitUntil {
            self.accessibleButton("收起原文", in: window) != nil
                && reading.contentView.bounds.height < narrowViewportHeight - 20
        }
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(reading.contentView.bounds.minY, narrowBookmark, accuracy: 2)
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-narrow-sticky-source")
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("收起原文", in: window))))
        await waitUntil {
            self.accessibleButton("查看原文", in: window) != nil
                && abs(reading.contentView.bounds.height - narrowViewportHeight) < 1
        }
        XCTAssertEqual(reading.contentView.bounds.minY, narrowBookmark, accuracy: 2)

        reading.contentView.scroll(to: .zero)
        reading.reflectScrolledClipView(reading.contentView)
        window.makeFirstResponder(reading)
        let reader = window.firstResponder
        await waitUntil { self.accessibleButton("回到最新回答", in: window) != nil }
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("回到最新回答", in: window))))
        await waitUntil { abs(reading.contentView.bounds.minY - bookmark) < 2 }
        XCTAssertTrue(window.firstResponder === reader)
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-short-answer")
        XCTAssertTrue(containsAccessibleText("当前问题", in: window))
    }

    func testInputGrowsToBoundAndKeepsNativeUndoAtMinimumWindow() async throws {
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        window.setContentSize(DesignTokens.FollowUp.minimumSize)
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let editorScroll = try XCTUnwrap(editor.enclosingScrollView)
        try await Task.sleep(for: .milliseconds(100))
        let shortHeight = editorScroll.frame.height
        let longDraft = String(repeating: "这是一行较长的草稿，输入时保留完整内容。\n", count: 30)
        editor.insertText(longDraft, replacementRange: editor.selectedRange())
        await waitUntil { session.draft == longDraft && editorScroll.frame.height > shortHeight + 20 }
        XCTAssertGreaterThan(editorScroll.frame.height, shortHeight + 20)
        XCTAssertLessThanOrEqual(editorScroll.frame.height, DesignTokens.FollowUp.inputMaximumHeight)
        XCTAssertGreaterThan(editor.frame.height, editorScroll.contentSize.height, "超过上限后编辑器内部可滚动")
        XCTAssertNil(accessibleButton("举个例子", in: window))
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-long-draft")
        editor.undoManager?.undo()
        await waitUntil { session.draft.isEmpty && abs(editorScroll.frame.height - shortHeight) < 2 }
        XCTAssertEqual(session.draft, "", "原生撤销仍然可用")
        XCTAssertEqual(editorScroll.frame.height, shortHeight, accuracy: 2)
        XCTAssertTrue(port.calls.isEmpty)
    }

    func testLongQuestionCanExpandAndCollapseWithoutChangingRequest() async throws {
        port.behaviors = [.deltas(["简短回答。"])]
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        window.setContentSize(DesignTokens.FollowUp.minimumSize)
        try await Task.sleep(for: .milliseconds(120))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        let question = (1...12).map { "第\($0)行：说明这个步骤。" }.joined(separator: "\n")
        session.draft = question
        session.submit()
        await waitUntil { session.turns.last?.isDone == true && self.accessibleButton("展开问题", in: window) != nil }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(port.calls.first?.question, question, "摘要只作用于阅读，不裁剪请求")
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-long-question")
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("展开问题", in: window))))
        await waitUntil { self.accessibleButton("收起问题", in: window) != nil }
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("收起问题", in: window))))
        await waitUntil { self.accessibleButton("展开问题", in: window) != nil }
        XCTAssertEqual(session.turns.first?.question, question)
        XCTAssertEqual(port.calls.count, 1)
    }

    func testConnectionRecoveryOpensSettingsForSeedProviderWithoutSendingOrLosingDraft() async throws {
        var requestedProvider: UUID?
        controller = FollowUpWindowController(port: port,
            settingsForProvider: { _ in .connectionIncomplete },
            configureProvider: { requestedProvider = $0 })
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        window.setContentSize(DesignTokens.FollowUp.minimumSize)
        try await Task.sleep(for: .milliseconds(120))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        session.draft = "保留这个问题"
        session.submit()
        await waitUntil { self.accessibleButton("配置服务…", in: window) != nil }
        try await Task.sleep(for: .milliseconds(180))
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "follow-up-configuration-error")
        let existingWindows = Set(NSApp.windows.map(\.windowNumber))
        defer { for created in NSApp.windows where !existingWindows.contains(created.windowNumber) { created.close() } }
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("配置服务…", in: window))))
        await waitUntil { NSApp.windows.contains { $0.isVisible && $0.title == "Glance 设置" } }
        XCTAssertTrue(NSApp.windows.contains { $0.isVisible && $0.title == "Glance 设置" }, "原生设置动作实际打开设置场景")
        XCTAssertEqual(requestedProvider, seed.providerProfileID)
        XCTAssertEqual(session.draft, "保留这个问题")
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertTrue(port.calls.isEmpty)
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }

    private func containsAccessibleText(_ text: String, in element: NSObject) -> Bool {
        for name in ["accessibilityValue", "accessibilityLabel", "accessibilityTitle"] {
            if let value = accessibilityValue(name, on: element) as? String, value.contains(text) { return true }
        }
        return (accessibilityValue("accessibilityChildren", on: element) as? [NSObject] ?? [])
            .contains { containsAccessibleText(text, in: $0) }
    }

    private func accessibilityValue(_ name: String, on element: NSObject) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue()
    }

    private func accessibleCustomAction(_ name: String, in element: NSObject) -> NSAccessibilityCustomAction? {
        if let action = (accessibilityValue("accessibilityCustomActions", on: element) as? [NSAccessibilityCustomAction])?.first(where: { $0.name == name }) { return action }
        for child in accessibilityValue("accessibilityChildren", on: element) as? [NSObject] ?? [] {
            if let action = accessibleCustomAction(name, in: child) { return action }
        }
        return nil
    }

    private func press(_ button: NSObject) -> Bool { pressNativeButton(button) }

    private func returnEvent(in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try keyEvent(in: window, keyCode: 36, characters: "\r", modifiers: modifiers)
    }

    private func keyEvent(in window: NSWindow, keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    /// 同一份解释重复进入：激活已有窗口，问答与未发送草稿都保留。
    func testReentryActivatesExistingWindowKeepingDraftAndTurns() async throws {
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        session.draft = "举个例子"
        session.submit()
        await waitUntil { session.turns.first?.isDone == true }
        session.draft = "还没发送的草稿"
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))

        controller.open(seed: seed)

        XCTAssertEqual(controller.openResultIDs, [seed.resultID], "同一份解释仍是一扇窗口")
        XCTAssertTrue(controller.sessionForTesting(resultID: seed.resultID) === session, "会话不重建")
        XCTAssertEqual(session.turns.count, 1, "已生成的问答保留")
        XCTAssertEqual(session.draft, "还没发送的草稿", "草稿保留")
        XCTAssertEqual(NSApp.keyWindow, window, "重复进入重新激活已开窗口")
        XCTAssertEqual(preWarm.calls, 2, "重复进入追问窗口也应通知预热")
        XCTAssertTrue(window.firstResponder is NSTextView, "重复进入也聚焦输入框")
    }

    /// 不同解释同时开窗：各自独立持有起点、问答与请求。
    func testDifferentResultsOpenSeparateIndependentWindows() async throws {
        let first = FollowUpSeed.fixture()
        let second = FollowUpSeed.fixture(originalText: "另一段原文", initialExplanation: "另一段解释")
        controller.open(seed: first)
        controller.open(seed: second)
        XCTAssertEqual(controller.openResultIDs, [first.resultID, second.resultID])

        let firstSession = try XCTUnwrap(controller.sessionForTesting(resultID: first.resultID))
        let secondSession = try XCTUnwrap(controller.sessionForTesting(resultID: second.resultID))
        XCTAssertEqual(firstSession.seed.originalText, "def f():\n    return 1")
        XCTAssertEqual(secondSession.seed.originalText, "另一段原文")
    }

    /// 真实关窗：取消该窗口请求、解除身份映射并清除内容；重新打开是空白新会话。
    func testRealCloseCancelsRequestAndClearsWindowThenReopenIsBlank() async throws {
        port.behaviors = [.hang]
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        session.draft = "关窗前的问题"
        session.submit()
        await waitUntil { port.calls.count == 1 }

        try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID)).close()
        await waitUntil { controller.openResultIDs.isEmpty }

        XCTAssertNil(controller.sessionForTesting(resultID: seed.resultID), "解除身份映射")
        XCTAssertTrue(session.turns.isEmpty, "清除起点 / 问答 / 草稿")
        XCTAssertTrue(port.hangTerminated, "真实关窗取消该窗口请求")
        try? await Task.sleep(for: .milliseconds(100), clock: .continuous)

        // 原解释仍可进入：重新打开是空白新会话，不自动发请求。
        controller.open(seed: seed)
        let reopened = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        XCTAssertTrue(reopened.turns.isEmpty)
        XCTAssertEqual(reopened.draft, "")
        XCTAssertFalse(reopened.isStreaming)
        XCTAssertEqual(port.calls.count, 1, "重新打开不自动发请求")
    }

    /// 原译文面板关闭、重发与新取词都不改变已打开追问窗口的起点与请求。
    func testPanelCloseAndResendDoNotChangeOpenFollowUpWindow() async throws {
        port.behaviors = [.deltas(["回答一"]), .hang]
        let panelPort = PanelDeltasPort()
        var session: TranslationSession!
        let panel = TranslationPanelController(makeSession: {
            let next = TranslationSession(service: panelPort, settings: { LLMSettings() }, deltaFlushInterval: 0)
            session = next
            return next
        }, followUpWindow: controller)
        self.panel = panel
        panel.show(
            captured: CapturedText(text: "def f():\n    return 1", method: .accessibility),
            action: .explain
        )
        await waitUntil { session.phase?.content == .done }
        let resultID = try XCTUnwrap(session.phase?.resultID)
        XCTAssertTrue(controller.openResultIDs.isEmpty, "译文面板展示不自动开追问窗口")
        XCTAssertTrue(try XCTUnwrap(panel.execution).execute(.followUp))

        let followSession = try XCTUnwrap(controller.sessionForTesting(resultID: resultID))
        followSession.draft = "举个例子"
        followSession.submit()
        await waitUntil { followSession.turns.first?.isDone == true }
        followSession.draft = "你刚才的例子是什么意思？"
        followSession.submit()
        await waitUntil { port.calls.count == 2 }
        XCTAssertEqual(port.calls.last?.history, [FollowUpExchange(question: "举个例子", answer: "回答一")])

        // 原译文面板关闭：追问窗口与请求继续。
        panel.dismiss()
        XCTAssertNotNil(controller.windowForTesting(resultID: resultID), "追问窗口在原面板关闭后继续显示")
        XCTAssertTrue(followSession.isStreaming, "原面板关闭不取消追问请求")

        // 原面板新取词 + 重发：新结果用新身份开窗，已开窗口的起点不动。
        panel.show(
            captured: CapturedText(text: "def g():\n    return 2", method: .accessibility),
            action: .explain
        )
        await waitUntil { session.phase?.resultID != resultID }
        XCTAssertEqual(controller.openResultIDs, [resultID], "重发不自动新开追问窗口")
        XCTAssertEqual(followSession.seed.resultID, resultID, "已打开窗口的起点不被替换")
        XCTAssertTrue(followSession.isStreaming, "追问请求不受原面板重发影响")
        XCTAssertEqual(followSession.turns.first?.answer, "回答一", "原面板换新不清空成功历史")
        let otherSeed = FollowUpSeed.fixture()
        controller.open(seed: otherSeed)
        try XCTUnwrap(controller.windowForTesting(resultID: otherSeed.resultID)).close()
        XCTAssertTrue(followSession.isStreaming, "关闭另一追问窗口不取消当前回答")
        XCTAssertEqual(followSession.turns.first?.answer, "回答一")
    }

    func testInteractionContinuityAndScrollStabilityUnderBothMotionModes() async throws {
        let vault = ClipboardVault(pasteboard: .general)
        let snapshot = vault.save()
        defer { vault.restore(snapshot) }

        let longQuestion = (1...12).map { "第\($0)行：说明这个步骤的细节。" }.joined(separator: "\n")
        for reduceMotion in [false, true] {
            let localPort = WindowStubPort()
            localPort.behaviors = [.deltaThenHang(["第一段回答内容", "，补充说明。"]), .deltaThenHang(["重试后完成的完整回答。"])]
            var providerSettings: StrictProviderSettings = .ready(LLMSettings(apiKey: "test-key"))
            var seed = FollowUpSeed.fixture(initialExplanation: String(repeating: "初始解释中的一段。\n\n", count: 80))
            seed.originalText = String(repeating: "完整原文中的一段。\n", count: 25)
            seed.providerProfileName = "用于验证长拒绝详情展开与收起交互行为的自定义模型服务配置方案名称"

            let session = FollowUpSession(seed: seed, port: localPort, settingsForProvider: { _ in providerSettings })
            let focusRequest = FollowUpFocusRequest()
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: FollowUpWindowView(session: session, readingTextSize: { .standard }, focusRequest: focusRequest, reduceMotionOverride: reduceMotion)
            ))
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(DesignTokens.FollowUp.initialSize)
            window.center()
            defer { session.close(); window.close() }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()

            let reading = try XCTUnwrap(scrollViews(in: try XCTUnwrap(window.contentView)).first { !($0.documentView is NSTextView) })

            await waitUntil {
                self.accessibleButton("查看原文", in: window) != nil
                    && self.accessibleButton("复制对话", in: window) != nil
                    && self.accessibleButton("复制初始解释", in: window) != nil
            }
            XCTAssertNil(accessibleButton("收起原文", in: window))
            XCTAssertFalse(containsAccessibleText("收起原文", in: window))
            XCTAssertFalse(containsAccessibleText("已复制", in: window))
            XCTAssertFalse(containsAccessibleText("继续提问…", in: window))

            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("复制初始解释", in: window))))
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), seed.initialExplanation)
            XCTAssertNotNil(accessibleButton("复制初始解释", in: window))
            XCTAssertFalse(containsAccessibleText("已复制", in: window))

            session.draft = longQuestion
            session.submit()
            await waitUntil {
                session.isStreaming
                    && self.accessibleButton("停止", in: window) != nil
                    && self.accessibleButton("发送", in: window) == nil
                    && self.containsAccessibleText("完成后可发送下一问", in: window)
            }
            await waitUntil {
                session.turns.last?.answer == "第一段回答内容，补充说明。"
                    && reading.contentView.bounds.minY > 100
            }
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("停止", in: window))))
            await waitUntil {
                !session.isStreaming
                    && self.accessibleButton("停止", in: window) == nil
                    && self.accessibleButton("发送", in: window) != nil
                    && !self.containsAccessibleText("完成后可发送下一问", in: window)
            }

            await waitUntil { self.accessibleButton("重试", in: window) != nil }
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("重试", in: window))))
            await waitUntil {
                session.isStreaming
                    && self.accessibleButton("停止", in: window) != nil
                    && self.accessibleButton("发送", in: window) == nil
                    && self.containsAccessibleText("完成后可发送下一问", in: window)
            }
            await waitUntil {
                session.turns.last?.answer == "重试后完成的完整回答。"
                    && reading.contentView.bounds.minY > 100
            }
            localPort.finish(1)
            await waitUntil {
                session.turns.last?.isDone == true
                    && self.accessibleButton("停止", in: window) == nil
                    && self.accessibleButton("发送", in: window) != nil
                    && !self.containsAccessibleText("完成后可发送下一问", in: window)
            }

            await waitUntil { self.accessibleButton("复制回答", in: window) != nil }
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("复制回答", in: window))))
            await waitUntil { NSPasteboard.general.string(forType: .string) == "重试后完成的完整回答。" }
            XCTAssertNotNil(accessibleButton("复制回答", in: window))
            XCTAssertFalse(containsAccessibleText("已复制", in: window))

            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("复制对话", in: window))))
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), session.transcriptForCopy)
            XCTAssertNotNil(accessibleButton("复制对话", in: window))
            XCTAssertFalse(containsAccessibleText("已复制", in: window))

            try await Task.sleep(for: .milliseconds(120))
            let bookmark = reading.contentView.bounds.minY
            XCTAssertGreaterThan(bookmark, 100)

            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("查看原文", in: window))))
            await waitUntil {
                self.accessibleButton("收起原文", in: window) != nil
                    && self.containsAccessibleText("完整原文中的一段", in: window)
            }
            XCTAssertEqual(reading.contentView.bounds.minY, bookmark, accuracy: 2)
            XCTAssertFalse(containsAccessibleText("查看原文", in: window))

            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("收起原文", in: window))))
            await waitUntil {
                self.accessibleButton("查看原文", in: window) != nil
                    && abs(reading.contentView.bounds.minY - bookmark) < 2
            }
            XCTAssertFalse(containsAccessibleText("收起原文", in: window))
            XCTAssertEqual(reading.contentView.bounds.minY, bookmark, accuracy: 2)

            reading.contentView.scroll(to: .zero)
            reading.reflectScrolledClipView(reading.contentView)
            window.makeFirstResponder(reading)
            let reader = window.firstResponder
            await waitUntil { self.accessibleButton("回到最新回答", in: window) != nil }
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("回到最新回答", in: window))))
            await waitUntil {
                abs(reading.contentView.bounds.minY - bookmark) < 2
                    && self.accessibleButton("回到最新回答", in: window) == nil
            }
            XCTAssertEqual(reading.contentView.bounds.minY, bookmark, accuracy: 2)
            XCTAssertTrue(window.firstResponder === reader)

            await waitUntil { self.accessibleButton("展开问题", in: window) != nil }
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("展开问题", in: window))))
            await waitUntil { self.accessibleButton("收起问题", in: window) != nil && self.accessibleButton("展开问题", in: window) == nil }
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("收起问题", in: window))))
            await waitUntil { self.accessibleButton("展开问题", in: window) != nil && self.accessibleButton("收起问题", in: window) == nil }

            providerSettings = .connectionIncomplete
            session.draft = "触发拒绝详情提示"
            XCTAssertFalse(containsAccessibleText("继续提问…", in: window))
            session.submit()
            await waitUntil { self.accessibleButton("查看详情", in: window) != nil }
            XCTAssertNil(accessibleButton("收起详情", in: window))
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("查看详情", in: window))))
            await waitUntil { self.accessibleButton("收起详情", in: window) != nil && self.accessibleButton("查看详情", in: window) == nil }
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("收起详情", in: window))))
            await waitUntil { self.accessibleButton("查看详情", in: window) != nil && self.accessibleButton("收起详情", in: window) == nil }
            session.draft = "编辑草稿后关闭提示"
            await waitUntil { session.statusMessage == nil && self.accessibleButton("查看详情", in: window) == nil }
        }
    }

    func testCommandLFocusesComposerEscapeStopsStreamingAndCopyAutoResets() async throws {
        let vault = ClipboardVault(pasteboard: .general)
        let snapshot = vault.save()
        defer { vault.restore(snapshot) }
        port.behaviors = [.hang]
        let seed = FollowUpSeed.fixture()
        controller.open(seed: seed)
        let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
        let session = try XCTUnwrap(controller.sessionForTesting(resultID: seed.resultID))
        let reading = try XCTUnwrap(scrollViews(in: try XCTUnwrap(window.contentView)).first {
            !($0.documentView is NSTextView)
        })

        window.makeFirstResponder(reading)
        XCTAssertFalse(window.firstResponder is NSTextView)
        XCTAssertTrue(window.performKeyEquivalent(with: try keyEvent(in: window, keyCode: 37, characters: "l", modifiers: [.command])))
        XCTAssertTrue(window.firstResponder is NSTextView, "⌘L 应将焦点送回底部输入框")

        session.draft = "验证 Esc 停止"
        window.makeFirstResponder(reading)
        XCTAssertFalse(window.firstResponder is NSTextView)
        XCTAssertTrue(window.performKeyEquivalent(with: try returnEvent(in: window, modifiers: [.command])))
        await waitUntil { session.isStreaming && self.accessibleButton("停止", in: window) != nil }
        XCTAssertNil(accessibleButton("发送", in: window))

        XCTAssertTrue(window.performKeyEquivalent(with: try keyEvent(in: window, keyCode: 53, characters: "\u{1B}")))
        await waitUntil { !session.isStreaming && self.accessibleButton("发送", in: window) != nil }
        XCTAssertEqual(session.turns.last?.status, .stopped)
        XCTAssertTrue(window.isVisible, "Esc 仅停止生成，不关闭追问窗口")
        XCTAssertEqual(controller.openResultIDs, [seed.resultID])

        let copyButton = try XCTUnwrap(accessibleButton("复制对话", in: window))
        XCTAssertTrue(press(copyButton))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), session.transcriptForCopy)
        await waitUntil { (self.accessibilityValue("accessibilityHelp", on: copyButton) as? String) == "已复制对话" }
        await waitUntil { (self.accessibilityValue("accessibilityHelp", on: copyButton) as? String) != "已复制对话" }
    }

    func testNarrowStickyStripUsesMeasuredTruncationInsteadOfCharacterCount() async throws {
        controller = FollowUpWindowController(
            port: port,
            settingsForProvider: { _ in .ready(LLMSettings(apiKey: "test-key")) },
            readingTextSize: { ReadingTextSize(pointOffset: ReadingTextSize.maxOffset) }
        )
        let narrowSize = NSSize(width: DesignTokens.FollowUp.minimumSize.width, height: 560)

        func openNarrowStrip(originalText: String) async throws -> NSWindow {
            let seed = FollowUpSeed.fixture(originalText: originalText)
            controller.open(seed: seed)
            let window = try XCTUnwrap(controller.windowForTesting(resultID: seed.resultID))
            window.setContentSize(narrowSize)
            await waitUntil { self.accessibleButton("查看原文", in: window) != nil }
            XCTAssertTrue(press(try XCTUnwrap(accessibleButton("查看原文", in: window))))
            await waitUntil { self.accessibleButton("收起原文", in: window) != nil }
            try await Task.sleep(for: .milliseconds(150))
            return window
        }

        let wrappedWindow = try await openNarrowStrip(originalText: String(repeating: "测", count: 55))
        let expand = try XCTUnwrap(accessibleButton("展开完整原文", in: wrappedWindow), "窄窗大字号 55 字中文单行已被 2 行截断，应显示展开按钮")
        XCTAssertTrue(press(expand))
        await waitUntil { self.accessibleButton("收起原文预览", in: wrappedWindow) != nil }
        wrappedWindow.setContentSize(NSSize(width: 680, height: 560))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(press(try XCTUnwrap(accessibleButton("收起原文预览", in: wrappedWindow), "展开态拉宽仍须保留收起按钮")))
        await waitUntil { self.accessibleButton("收起原文预览", in: wrappedWindow) == nil }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(accessibleButton("展开完整原文", in: wrappedWindow), "拉宽至 680pt 后 55 字落入 2 行，收起后不应再显示展开按钮")
        wrappedWindow.setContentSize(narrowSize)
        await waitUntil { self.accessibleButton("展开完整原文", in: wrappedWindow) != nil }
        XCTAssertNotNil(accessibleButton("展开完整原文", in: wrappedWindow), "收窄回 480pt 后重新截断，应通过 onGeometryChange 恢复展开按钮")
        wrappedWindow.close()

        let twoLineWindow = try await openNarrowStrip(originalText: "第一行\n第二行")
        XCTAssertNil(accessibleButton("展开完整原文", in: twoLineWindow), "能完整落入 2 行的短文本不应显示展开按钮")
        twoLineWindow.close()

        let threeLineWindow = try await openNarrowStrip(originalText: "第一行\n第二行\n第三行")
        XCTAssertNotNil(accessibleButton("展开完整原文", in: threeLineWindow), "3 行原文超出 2 行上限，应显示展开按钮")
        threeLineWindow.close()
    }
}

/// 追问窗口测试的端口替身：挂起（只能被取消）或脚本增量，记录每次调用。
private final class WindowStubPort: FollowUpPort, @unchecked Sendable {
    enum Behavior { case deltas([String]), hang, deltaThenHang([String]) }

    private let lock = NSLock()
    private var records: [(seed: FollowUpSeed, history: [FollowUpExchange], question: String)] = []
    private var hangTerminationCount = 0
    private var continuations: [LLMStream.Continuation] = []
    var behaviors: [Behavior] = [.deltas(["回答"])]

    var calls: [(seed: FollowUpSeed, history: [FollowUpExchange], question: String)] { lock.withLock { records } }
    var hangTerminations: Int { lock.withLock { hangTerminationCount } }
    var hangTerminated: Bool { lock.withLock { hangTerminationCount > 0 } }

    func stream(seed: FollowUpSeed, history: [FollowUpExchange], question: String, settings: LLMSettings) throws -> LLMStream {
        let behavior = lock.withLock {
            records.append((seed, history, question))
            return behaviors[min(records.count - 1, behaviors.count - 1)]
        }
        return LLMStream { continuation in
            lock.withLock { continuations.append(continuation) }
            let task = Task { @MainActor in
                switch behavior {
                case .deltas(let parts):
                    for part in parts { continuation.yield(.text(part)) }
                    continuation.finish()
                case .hang:
                    break
                case .deltaThenHang(let parts):
                    for part in parts {
                        continuation.yield(.text(part))
                        try? await Task.sleep(for: .milliseconds(60))
                    }
                }
            }
            continuation.onTermination = { [weak self] _ in
                task.cancel()
                guard let self else { return }
                if case .deltas = behavior { return }
                self.lock.withLock { self.hangTerminationCount += 1 }
            }
        }
    }

    func yield(_ index: Int, _ text: String) { lock.withLock { continuations[index] }.yield(.text(text)) }
    func finish(_ index: Int) { lock.withLock { continuations[index] }.finish() }
}

/// 面板测试的端口替身：一句固定解释即完成。
private final class PanelDeltasPort: TranslationPort, @unchecked Sendable {
    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        LLMStream { continuation in
            Task { @MainActor in continuation.yield(.text("这是一个通俗解释。")); continuation.finish() }
        }
    }
    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream { LLMStream { $0.finish() } }
}

@MainActor
private final class FollowUpPreWarmStub: ConnectionPreWarmPort {
    var calls = 0
    func preWarm() { calls += 1 }
}
