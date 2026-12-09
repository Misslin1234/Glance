import AppKit
import XCTest
@testable import Glance

@MainActor
final class CaptureResultPanelTests: XCTestCase {
    private var clock: TestClock!
    private var motion: ReduceMotionFlag!
    private var panel: CaptureResultPanelController!

    override func setUp() async throws {
        await requireSoleGlanceInstance()
        clock = TestClock()
        motion = ReduceMotionFlag()
        panel = makePanel()
    }

    override func tearDown() async throws {
        panel?.dismiss()
        panel = nil
    }

    private func makePanel() -> CaptureResultPanelController {
        let clock = self.clock!
        let motion = self.motion!
        return CaptureResultPanelController(
            wait: { try await clock.wait($0) },
            reduceMotion: { [weak motion] in motion?.isReduced ?? false }
        )
    }

    func testCapturePermissionAndRetrySurfacesRender() async throws {
        let outcomes: [(String, CaptureOutcome, Bool)] = [
            ("capture-accessibility", .failed(.accessibilityPermission), false),
            ("capture-screen-permission-dark", .failed(.screenRecordingPermission), true),
            ("capture-screen-layout-changed", .failed(.screenCaptureFailed("显示器已变更，请重新截图")), false),
            ("capture-screen-empty-layout", .failed(.screenCaptureFailed("没有可用显示器，请重新截图")), false),
            ("capture-secure-input", .skipped(.secureInput), false),
        ]
        for (name, outcome, dark) in outcomes {
            panel.show(outcome)
            let window = try XCTUnwrap(NSApp.windows.first {
                $0 is NonActivatingPanel && $0.isVisible
            })
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try await Task.sleep(for: .milliseconds(180))
            try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: name)
            panel.dismiss()
        }
    }

    func testRetryHintDisplaysImmediatelyThenDwellsThenFadesOut() async {
        panel.show(.skipped(.noSelection))
        XCTAssertTrue(panel.isVisible)
        await settleTurns()

        clock.advance()
        await settleTurns()
        XCTAssertTrue(panel.isFading, "驻留结束先整窗淡出")
        XCTAssertTrue(panel.isVisible, "淡出期间面板仍在屏")

        clock.advance()
        await settleTurns()
        XCTAssertFalse(panel.isVisible, "淡出完成后面板关闭")
        XCTAssertEqual(clock.lastDwell, Self.dwellDuration, accuracy: 0.01, "全文驻留约四秒")
        XCTAssertEqual(clock.lastFade, Self.fadeDuration, accuracy: 0.01)
        clock.advanceAll()
        XCTAssertFalse(panel.isVisible, "关闭后旧计时不得复活提示")
    }

    func testSecondHintSurvivesFirstTimersAndKeepsOwnDwell() async {
        panel.show(.skipped(.noSelection))
        await settleTurns()

        panel.show(.skipped(.clipboardConflict))
        XCTAssertTrue(panel.isVisible, "第二次提示立即替换")
        await settleTurns()

        clock.advance()
        await settleTurns()
        XCTAssertTrue(panel.isVisible, "旧计时不得关闭新提示")
        XCTAssertFalse(panel.isFading, "旧计时不得提前触发第二次提示淡出")

        clock.advance()
        await settleTurns()
        XCTAssertTrue(panel.isFading, "第二次提示按自身节奏进入淡出")
        clock.advance()
        await settleTurns()
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(clock.lastDwell, Self.dwellDuration, accuracy: 0.01, "第二次驻留不被第一次提前关闭")
        XCTAssertEqual(clock.lastFade, Self.fadeDuration, accuracy: 0.01)
    }

    func testDismissKillsHintImmediatelyAndStaleTimersStayInert() async {
        panel.show(.skipped(.noSelection))
        await settleTurns()

        panel.dismiss()
        XCTAssertFalse(panel.isVisible, "成功结果立即替换失败提示")

        clock.advanceAll()
        await settleTurns()
        XCTAssertFalse(panel.isVisible)
    }

    func testReduceMotionShowsFullTextImmediatelyWithoutFade() async {
        motion.isReduced = true
        panel.show(.skipped(.noSelection))
        await settleTurns()

        clock.advance()
        await settleTurns()
        XCTAssertFalse(panel.isVisible, "减少动态效果时不淡出，驻留后直接关闭")
        XCTAssertFalse(panel.isFading)
        XCTAssertEqual(clock.waitIntervals.last ?? 0, Self.dwellDuration, accuracy: 0.01, "驻留约四秒")
    }

    func testStaticOutcomesKeepOwnMessagesAndDwell() async {
        for outcome in [CaptureOutcome.skipped(.secureInput), .skipped(.passwordField)] {
            panel.show(outcome)
            XCTAssertTrue(panel.isVisible)
            await settleTurns()
            XCTAssertEqual(clock.waitIntervals.last ?? 0, Self.dwellDuration, accuracy: 0.01)
            clock.advance()
            await settleTurns()
            XCTAssertTrue(panel.isFading)
            clock.advance()
            await settleTurns()
            XCTAssertFalse(panel.isVisible)

            panel.dismiss()
            clock = TestClock()
            panel = makePanel()
        }

        motion.isReduced = true
        panel.show(.failed(.accessibilityPermission))
        await settleTurns()
        XCTAssertEqual(clock.waitIntervals.last ?? 0, Self.guidanceDwellDuration, accuracy: 0.01, "权限指引停留更久供阅读点按")
        clock.advance()
        await settleTurns()
        XCTAssertFalse(panel.isVisible)
    }

    func testSingleLineToastUsesCompactMinHeightAndSemanticSkipIcons() async throws {
        XCTAssertEqual(CaptureResultView.skipIconName(for: .noSelection), "text.cursor")
        XCTAssertEqual(CaptureResultView.skipIconName(for: .clipboardConflict), "doc.on.clipboard")
        XCTAssertEqual(CaptureResultView.skipIconName(for: .clipboardBusy), "doc.on.clipboard")
        XCTAssertEqual(CaptureResultView.skipIconName(for: .secureInput), "eye.slash")
        XCTAssertEqual(CaptureResultView.skipIconName(for: .passwordField), "eye.slash")

        panel.show(.skipped(.noSelection))
        XCTAssertTrue(panel.isVisible)
        await settleTurns()
        try? await Task.sleep(for: .milliseconds(50))
        let size = try XCTUnwrap(panel.panel?.contentView?.frame.size)
        XCTAssertGreaterThanOrEqual(size.height, CaptureResultPanelController.minimumHeight)
        XCTAssertLessThan(size.height, 60, "单行反馈条高度应贴合内容而非撑到 60pt")
    }

    func testRetryMessageForNoSelectionAndClipboardConflict() {
        XCTAssertEqual(
            CaptureOutcome.skipped(.noSelection).retryHintMessage,
            "未选中文字，重新选中并按取词快捷键"
        )
        XCTAssertEqual(
            CaptureOutcome.skipped(.clipboardConflict).retryHintMessage,
            "剪贴板有新的复制，重新选中并按取词快捷键"
        )
        XCTAssertEqual(
            CaptureOutcome.skipped(.clipboardBusy).retryHintMessage,
            "正在完成剪贴板操作，请稍后按取词快捷键重试"
        )
        XCTAssertNil(CaptureOutcome.skipped(.secureInput).retryHintMessage)
        XCTAssertNil(CaptureOutcome.skipped(.passwordField).retryHintMessage)
        XCTAssertNil(CaptureOutcome.failed(.accessibilityPermission).retryHintMessage)
        XCTAssertNil(CaptureOutcome.failed(.screenRecordingPermission).retryHintMessage)
        XCTAssertNil(CaptureOutcome.captured(CapturedText(text: "x", method: .forced)).retryHintMessage)
    }

    func testOriginClampsInsideInsetVisibleFrameWithMouseOffset() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 300, height: 60)
        let inset = ScreenAnchor.screenInset
        let offset = CaptureResultPanelController.mouseOffset

        let interior = CaptureResultPanelController.origin(
            near: NSPoint(x: 500, y: 500),
            size: size,
            visible: visible
        )
        XCTAssertEqual(interior.x, 500 + offset, accuracy: 0.5)
        XCTAssertEqual(interior.y, 500 - size.height - offset, accuracy: 0.5)

        let bottomRight = CaptureResultPanelController.origin(
            near: NSPoint(x: 1438, y: 20),
            size: size,
            visible: visible
        )
        XCTAssertEqual(bottomRight.x, visible.maxX - inset - size.width, accuracy: 0.5)
        XCTAssertEqual(bottomRight.y, visible.minY + inset, accuracy: 0.5)

        let topLeft = CaptureResultPanelController.origin(
            near: NSPoint(x: 2, y: 930),
            size: size,
            visible: visible
        )
        XCTAssertEqual(topLeft.x, visible.minX + 2 + offset, accuracy: 0.5)
        XCTAssertEqual(topLeft.y, visible.maxY - inset - size.height, accuracy: 0.5)

        let farLeft = CaptureResultPanelController.origin(
            near: NSPoint(x: -50, y: 500),
            size: size,
            visible: visible
        )
        XCTAssertEqual(farLeft.x, visible.minX + inset, accuracy: 0.5)
    }

    func testClipboardConflictDisplaysImmediatelyThenFadesOut() async {
        panel.show(.skipped(.clipboardConflict))
        XCTAssertTrue(panel.isVisible)
        await settleTurns()

        clock.advance()
        await settleTurns()
        XCTAssertTrue(panel.isFading, "驻留结束整窗淡出")
        clock.advance()
        await settleTurns()
        XCTAssertFalse(panel.isVisible, "淡出完成后面板关闭")
    }

    func testFeedbackBarFocusIsolationDismissalOnInputSubmitAndNonKeyCaptureReplacement() async throws {
        let translationPanel = TranslationPanelController()
        let presenter = CapturePresenter(capturePanel: panel, translationPanel: translationPanel)
        let pasteboard = NSPasteboard.withUniqueName()
        let input = InputTranslationController(
            settings: { LLMSettings() },
            pasteboard: pasteboard,
            onWillSubmit: { translationPanel.dismissForCompetingIntent() },
            reduceMotion: { true }
        )
        defer {
            input.dismiss()
            translationPanel.dismiss()
            pasteboard.releaseGlobally()
        }

        presenter.present(.skipped(.noSelection))
        XCTAssertTrue(panel.isVisible)
        input.show()
        input.draft = "first input"
        input.submit()
        XCTAssertFalse(panel.isVisible, "输入翻译提交新翻译时应收起在屏的取词反馈条")
        await waitUntil { input.isKeyWindow }
        XCTAssertTrue(input.isKeyWindow)

        presenter.present(.failed(.accessibilityPermission))
        XCTAssertTrue(panel.isVisible)
        let feedbackWindow = try XCTUnwrap(NSApp.windows.first {
            $0 is NonActivatingPanel && $0.isVisible && $0.windowNumber != translationPanel.panelWindowNumber
        })
        XCTAssertFalse(feedbackWindow.canBecomeKey, "取词反馈条无键盘交互，不得成为 key 窗口")
        feedbackWindow.makeKey()
        XCTAssertTrue(input.isKeyWindow, "点击或尝试聚焦取词反馈条不得夺走输入命令舱的 keyWindow 焦点")

        presenter.present(.captured(CapturedText(text: "captured text", method: .accessibility)))
        XCTAssertFalse(panel.isVisible)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(
            translationPanel.panelIsKeyWindow,
            "文本取词面板在用户点击前不得自动成为 key 窗口"
        )
        XCTAssertFalse(translationPanel.handleKey(.escape), "未点击的文本取词面板不得拦截 Esc")

        let frame = try XCTUnwrap(translationPanel.panelFrame)
        translationPanel.handleLocalMouseDown(at: NSPoint(x: frame.midX, y: frame.midY))
        XCTAssertTrue(translationPanel.panelIsKeyWindow, "用户点击译文面板后才成为 key 窗口")

        presenter.present(.failed(.accessibilityPermission))
        XCTAssertTrue(panel.isVisible)
        let panelWindowNumber = try XCTUnwrap(translationPanel.panelWindowNumber)
        let secondFeedbackWindow = try XCTUnwrap(NSApp.windows.first {
            $0 is NonActivatingPanel && $0.isVisible && $0.windowNumber != panelWindowNumber
        })
        XCTAssertFalse(secondFeedbackWindow.canBecomeKey, "取词反馈条无键盘交互，不得成为 key 窗口")
        secondFeedbackWindow.makeKey()
        XCTAssertTrue(translationPanel.panelIsKeyWindow, "点击或尝试聚焦取词反馈条不得夺走译文面板的 keyWindow 焦点")

        presenter.present(.captured(CapturedText(text: "second captured text", method: .accessibility)))
        XCTAssertFalse(panel.isVisible)
        try await Task.sleep(for: .milliseconds(250))
        let replacedWindow = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(translationPanel.panelWindowNumber)))
        XCTAssertFalse(replacedWindow.isKeyWindow, "在位替换后底层 NSWindow 也应真正释放 key 焦点，不留僵尸 key 状态")
        XCTAssertFalse(
            translationPanel.panelIsKeyWindow,
            "文本取词面板在位替换后在用户点击前不得保持或自动成为 key 窗口"
        )
        XCTAssertFalse(translationPanel.handleKey(.escape), "未点击的替换面板不得拦截 Esc")
    }


    private func settleTurns() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private static let dwellDuration = CaptureResultPanelController.dwellDuration
    private static let guidanceDwellDuration = CaptureResultPanelController.guidanceDwellDuration
    private static let fadeDuration = CaptureResultPanelController.fadeDuration
}

@MainActor
private final class TestClock {
    private(set) var waitIntervals: [TimeInterval] = []
    private var pending: [CheckedContinuation<Void, Error>] = []

    var pendingCount: Int { pending.count }

    var lastDwell: TimeInterval {
        waitIntervals[waitIntervals.count - 2]
    }

    var lastFade: TimeInterval {
        waitIntervals.last ?? 0
    }

    func wait(_ interval: TimeInterval) async throws {
        waitIntervals.append(interval)
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }

    func advance() {
        guard !pending.isEmpty else { return }
        pending.removeFirst().resume(returning: ())
    }

    func advanceAll() {
        while !pending.isEmpty {
            pending.removeFirst().resume(returning: ())
        }
    }
}

@MainActor
private final class ReduceMotionFlag {
    var isReduced = false
}

@MainActor
final class CapturePresenter {
    private let capturePanel: CaptureResultPanelController
    private let translationPanel: TranslationPanelController

    init(
        capturePanel: CaptureResultPanelController = CaptureResultPanelController(),
        translationPanel: TranslationPanelController = TranslationPanelController(),
        openPermissionGuide: (() -> Void)? = nil,
        openScreenRecordingGuide: (() -> Void)? = nil
    ) {
        self.capturePanel = capturePanel
        self.translationPanel = translationPanel
        self.capturePanel.openPermissionGuide = openPermissionGuide
        self.capturePanel.openScreenRecordingGuide = openScreenRecordingGuide
        self.translationPanel.onWillPresent = { [weak capturePanel] in capturePanel?.dismiss() }
    }

    func present(_ outcome: CaptureOutcome, action: HintAction = .translate, appearOrigin: PanelAppearOrigin = .standard) {
        switch outcome {
        case .captured(let captured): translationPanel.show(captured: captured, action: action, appearOrigin: appearOrigin)
        case .skipped, .failed: capturePanel.show(outcome)
        }
    }

    func present(image: CapturedImage, selectionFrame: CGRect?) {
        translationPanel.show(image: image, selectionFrame: selectionFrame)
    }
}
