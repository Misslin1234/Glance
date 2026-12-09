import AppKit
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class TranslationPanelResizeTests: XCTestCase {
    private var controller: TranslationPanelController!
    private var session: TranslationSession!

    override func setUp() async throws {
        try await super.setUp()
        await requireSoleGlanceInstance()
        NSApp.activate(ignoringOtherApps: true)
    }

    override func tearDown() async throws {
        controller?.dismiss()
        try await super.tearDown()
    }


    func testInitialShortPanelFitsItsContent() async {
        makeController()
        showPanel(translation: "上一页", original: "Prev")
        await waitUntil {
            self.session.phase?.content == .done
                && self.controller.sizingModuleForTesting?.minimumFitHeight != nil
        }
        let minimum = controller.sizingModuleForTesting?.minimumFitHeight ?? .infinity
        await waitUntil { (self.controller.panelFrame?.height ?? 0) + 0.5 >= minimum }
        XCTAssertGreaterThanOrEqual((controller.panelFrame?.height ?? 0) + 0.5, minimum)
    }

    func testExplainPanelOpensWithoutLayoutLoop() async {
        makeController()
        showPanel(
            translation: "- 第一条解释\n- 第二条解释", original: "Prev", action: .explain,
            selectionY: (NSScreen.main?.visibleFrame.minY ?? 0) + 160,
            responseDelay: .seconds(1)
        )
        XCTAssertEqual(session.phase?.content, .streaming)
        await waitUntil { self.session.phase?.content == .done && self.controller.panelFrame != nil }
        XCTAssertNotNil(controller.panelFrame)
    }

    func testLongExplanationStartsAtOpening() async throws {
        makeController()
        showPanel(
            translation: "**先看这句就能明白核心意思。**\n\n" + String(repeating: "后续解释与例子。\n", count: 80),
            original: "technical concept", action: .explain
        )
        await waitUntil { self.session.phase?.content == .done && self.controller.panelFrame?.height == PanelSizing.defaultMaxHeight }
        try await Task.sleep(for: .milliseconds(150))
        let scroll = try translationScrollView()
        XCTAssertGreaterThan(scroll.documentView?.bounds.height ?? 0, scroll.contentView.bounds.height)
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 1, "解释完成后仍从开头读，不跳到末尾")
    }

    func testUserScrollPausesAndResumesStreamingFollowInRealPanel() async throws {
        makeController()
        let port = ControlledDeltaPort()
        session = TranslationSession(service: port, settings: { LLMSettings() })
        controller.show(captured: CapturedText(text: "原文", method: .accessibility, frame: NSRect(x: 200, y: (NSScreen.main?.visibleFrame.maxY ?? 900) - 80, width: 80, height: 16)), action: .translate)
        await waitUntil { self.session.phase?.content == .streaming }
        port.continuation.yield(.text(String(repeating: "一行流式输出。\n", count: 80)))
        await waitUntil { self.controller.panelFrame?.height == PanelSizing.defaultMaxHeight }
        try await Task.sleep(for: .milliseconds(150))
        let scroll = try translationScrollView()
        let bottomBefore = scroll.contentView.bounds.minY
        XCTAssertGreaterThan(bottomBefore, 100, "普通翻译默认跟随输出到底部")

        try await scrollGesture(scroll, delta: 180)
        try await Task.sleep(for: .milliseconds(150))
        let readingPosition = scroll.contentView.bounds.minY
        XCTAssertLessThan(readingPosition, bottomBefore - 50)
        port.continuation.yield(.text(String(repeating: "新增内容不能卷走上文。\n", count: 20)))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(scroll.contentView.bounds.minY, readingPosition, accuracy: 1)

        try await scrollGesture(scroll, delta: -10_000)
        try await Task.sleep(for: .milliseconds(150))
        let resumedPosition = scroll.contentView.bounds.minY
        port.continuation.yield(.text(String(repeating: "回到底部后继续跟随。\n", count: 20)))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, resumedPosition + 50)
        port.continuation.finish()
    }

    func testGeometryBatchSettlesAsynchronouslyToTargetFrame() async {
        makeController()
        showPanel(translation: "短译文", responseDelay: .seconds(1))
        await waitUntil { (self.controller.sizingModuleForTesting?.resultHeaderHeight ?? 0) > 0 }
        let initialHeight = controller.panelFrame?.height
        guard let sizing = controller.sizingModuleForTesting else {
            return XCTFail("面板已显示，module 应存在")
        }
        sizing.recordTopChrome(80)
        sizing.recordBottomChrome(40)
        sizing.recordResultHeader(24)
        sizing.recordTranslationContent(250)
        XCTAssertEqual(controller.panelFrame?.height, initialHeight, "测量回调内不同步改窗")
        await waitUntil { self.controller.panelFrame?.height == 450 }
    }

    func testReplacedPanelsLateReportDoesNotAffectNewPanel() async throws {
        makeController()
        showPanel(translation: "短")
        await waitUntil { self.session.phase?.content == .done }
        let staleModule = try XCTUnwrap(controller.sizingModuleForTesting)

        showPanel(translation: String(repeating: "长", count: 2000))
        await waitUntil { self.controller.panelFrame?.height == PanelSizing.defaultMaxHeight }
        XCTAssertNotIdentical(controller.sizingModuleForTesting, staleModule, "新面板拿到新 module")

        staleModule.recordTranslationContent(1)
        staleModule.recordTopChrome(300)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(
            controller.panelFrame?.height, PanelSizing.defaultMaxHeight,
            "旧面板的迟到回报与待执行结算失效"
        )
    }


    func testAutoGrowStopsAtDefaultCap() async {
        makeController()
        showPanel(translation: String(repeating: "长", count: 2000))
        let topBefore = controller.panelFrame?.maxY
        await waitUntil { self.controller.panelFrame?.height == PanelSizing.defaultMaxHeight }
        XCTAssertEqual(controller.panelFrame?.height, PanelSizing.defaultMaxHeight)
        XCTAssertEqual(controller.panelFrame?.maxY, topBefore, "顶边锚定：向下生长，顶边不动")
    }

    func testUserResizeStopsAutoGrowth() async throws {
        makeController()
        showPanel(translation: "短译文")
        await waitUntil { self.controller.panelFrame != nil }
        let topBefore = try XCTUnwrap(controller.panelFrame?.maxY)

        controller.applyUserResize(to: 340)
        XCTAssertEqual(controller.panelFrame?.height, 340, "手调高度顶边锚定生效")
        XCTAssertEqual(controller.panelFrame?.maxY, topBefore)

        session.translate(String(repeating: "长", count: 2000), action: .translate)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.panelFrame?.height, 340, "手调后本面板停用自动增长，高度不动")
    }

    func testUserResizeClampsToMinimum() async {
        makeController()
        showPanel(translation: "短译文")
        await waitUntil { self.controller.panelFrame != nil }

        controller.applyUserResize(to: 50)
        XCTAssertEqual(controller.panelFrame?.height, PanelSizing.minHeight)
    }

    func testNewPanelResumesAutoGrowth() async {
        makeController()
        showPanel(translation: "短译文")
        await waitUntil { self.controller.panelFrame != nil }
        controller.applyUserResize(to: 260)

        showPanel(translation: String(repeating: "长", count: 2000))
        await waitUntil { self.controller.panelFrame?.height == PanelSizing.defaultMaxHeight }
        XCTAssertEqual(controller.panelFrame?.height, PanelSizing.defaultMaxHeight)
    }

    func testShortTranslationStaysCompactAfterResize() async {
        makeController()
        showPanel(translation: "短")
        await waitUntil { self.controller.panelFrame != nil }
        controller.applyUserResize(to: 520)

        showPanel(translation: "短")
        await waitUntil { self.session.phase?.content == .done }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThanOrEqual(controller.panelFrame?.height ?? 0, PanelSizing.minHeight, "译文区与底栏仍有足够空间")
        XCTAssertLessThan(controller.panelFrame?.height ?? .infinity, 520, "新面板不继承上次手调高度")
    }

    func testScreenshotPanelSharesSizingBehavior() async throws {
        makeController()
        showImagePanel()
        await waitUntil {
            self.session.phase?.content == .done
                && self.controller.sizingModuleForTesting?.minimumFitHeight != nil
        }
        let minimum = controller.sizingModuleForTesting?.minimumFitHeight ?? .infinity
        await waitUntil { (self.controller.panelFrame?.height ?? 0) + 0.5 >= minimum }
        XCTAssertGreaterThanOrEqual((controller.panelFrame?.height ?? 0) + 0.5, minimum)
        try attachPanelSnapshot("截图-标准")
    }

    func testWidthResizeReflowsContentAndKeepsAutomaticHeight() async throws {
        makeController()
        showPanel(translation: String(repeating: "代码说明需要按窗口宽度换行。", count: 12))
        await waitUntil { self.session.phase?.content == .done && self.controller.sizingModuleForTesting?.minimumFitHeight != nil }
        let minimum = controller.sizingModuleForTesting?.minimumFitHeight ?? .infinity
        await waitUntil { (self.controller.panelFrame?.height ?? 0) + 0.5 >= minimum }
        try attachPanelSnapshot("翻译-标准")
        let before = try XCTUnwrap(controller.panelFrame)
        controller.applyUserResize(toWidth: 360)
        XCTAssertEqual(controller.panelFrame?.width, 360)
        XCTAssertEqual(controller.panelFrame?.maxY, before.maxY)
        XCTAssertEqual(controller.sizingModuleForTesting?.mode, .auto)
        try await Task.sleep(for: .milliseconds(150))
        try attachPanelSnapshot("翻译-窄窗")
        let narrowContent = try XCTUnwrap(controller.sizingModuleForTesting?.translationContentHeight)
        controller.applyUserResize(toWidth: 620)
        try await Task.sleep(for: .milliseconds(150))
        try attachPanelSnapshot("翻译-宽窗")
        let wideContent = try XCTUnwrap(controller.sizingModuleForTesting?.translationContentHeight)
        XCTAssertLessThan(wideContent, narrowContent, "拖宽后正文确实重新换行")
        XCTAssertEqual(controller.sizingModuleForTesting?.mode, .auto)
        controller.applyUserResize(toWidth: 50)
        XCTAssertEqual(controller.panelFrame?.width, PanelSizing.minWidth)
    }

    func testNewPanelResetsWidth() async {
        makeController()
        showPanel(translation: "短译文")
        controller.applyUserResize(toWidth: 600)
        XCTAssertGreaterThan(controller.panelFrame?.width ?? 0, PanelSizing.initialWidth)
        showPanel(translation: "新结果")
        XCTAssertEqual(controller.panelFrame?.width, PanelSizing.initialWidth)
    }

    func testWidthResizeNearRightEdgeKeepsWholeFrameVisible() async throws {
        makeController()
        showPanel(translation: "短译文")
        await waitUntil { self.session.phase?.content == .done }
        let before = try XCTUnwrap(controller.panelFrame)
        let visible = ScreenAnchor.visibleFrame(containing: NSPoint(x: before.midX, y: before.midY))
        let panel = try XCTUnwrap(NSApp.windows.first {
            $0 is NonActivatingPanel && $0.frame == before && $0.isVisible
        })
        var edgeFrame = before
        edgeFrame.origin.x = visible.maxX - 240
        panel.setFrame(edgeFrame, display: true)
        controller.applyUserResize(toWidth: 600)
        let resized = try XCTUnwrap(controller.panelFrame)
        XCTAssertGreaterThanOrEqual(resized.minX, visible.minX)
        XCTAssertLessThanOrEqual(resized.maxX, visible.maxX)
        XCTAssertEqual(resized.maxY, edgeFrame.maxY)
        XCTAssertEqual(controller.sizingModuleForTesting?.mode, .auto)
    }

    func testExplanationPanelAtMinimumSizePreservesReadingArea() async throws {
        let profiles = [ProviderProfile(name: "日常解释"), ProviderProfile(name: "代码与报错")]
        let settings = LLMSettings(providerProfileID: profiles[0].id, providerProfileName: profiles[0].name)
        controller = TranslationPanelController(settings: { settings }, makeSession: { [unowned self] in self.session }, providerProfiles: { profiles })
        showPanel(translation: "**闭包**就是一个能记住外部变量的函数。\n\n例如，计数器每次调用都记住上一次的次数。", original: "closure", action: .explain, settings: settings)
        await waitUntil { self.session.phase?.content == .done && self.controller.sizingModuleForTesting?.minimumFitHeight != nil }
        try await Task.sleep(for: .milliseconds(150))
        try attachPanelSnapshot("解释-标准")
        controller.applyUserResize(toWidth: PanelSizing.minWidth)
        controller.applyUserResize(to: PanelSizing.minHeight)
        try await Task.sleep(for: .milliseconds(150))
        let scroll = try translationScrollView()
        XCTAssertGreaterThan(scroll.contentView.bounds.height, 35, "最小面板仍保留正文阅读区")
        try attachPanelSnapshot("解释-最小")
        let panel = try XCTUnwrap(NSApp.windows.first { $0 is NonActivatingPanel && $0.frame == controller.panelFrame })
        panel.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(100))
        try attachPanelSnapshot("解释-深色")
    }

    func testLargeReadingTextAtMinimumSizePreservesReadingArea() async throws {
        makeController(textSize: ReadingTextSize(pointOffset: ReadingTextSize.maxOffset))
        showPanel(translation: "**闭包**是能记住外部变量的函数。\n\n例如，计数器每次调用都记住上一次的次数。", original: "closure", action: .explain)
        await waitUntil { self.session.phase?.content == .done && self.controller.sizingModuleForTesting?.minimumFitHeight != nil }
        controller.applyUserResize(toWidth: PanelSizing.minWidth)
        controller.applyUserResize(to: PanelSizing.minHeight)
        try await Task.sleep(for: .milliseconds(150))
        let scroll = try translationScrollView()
        XCTAssertGreaterThan(scroll.contentView.bounds.height, 35)
        try attachPanelSnapshot("解释-最小-大字号")
    }

    func testSentenceTranslationAtMinimumHeightKeepsActionBarInsidePanelBounds() async throws {
        let sentence = "Swift concurrency simplifies asynchronous programming in macOS apps."
        let translation = "Swift 并发简化了 macOS 应用中的异步编程。"
        let textSizes = [ReadingTextSize.standard, ReadingTextSize(pointOffset: ReadingTextSize.maxOffset)]

        for textSize in textSizes {
            controller?.dismiss()
            makeController(textSize: textSize)
            showPanel(translation: translation, original: sentence, action: .translate)
            await waitUntil {
                self.session.phase?.content == .done
                    && self.controller.sizingModuleForTesting?.minimumFitHeight != nil
            }
            XCTAssertNil(session.phase?.dictionaryEntry, "普通整句翻译必须走 stacked original 路径")

            controller.applyUserResize(toWidth: PanelSizing.minWidth)
            controller.applyUserResize(to: PanelSizing.minHeight)
            try await Task.sleep(for: .milliseconds(150))

            let panel = try activePanel()
            let scroll = try translationScrollView()
            XCTAssertGreaterThan(
                scroll.contentView.bounds.height, 35,
                "最小高度（offset=\(textSize.pointOffset)）下译文区仍应保持可读高度"
            )
            let copyButton = try XCTUnwrap(
                nativeAccessibleElement(containing: "复制译文", role: .button, in: panel),
                "最小高度下底栏复制按钮应存在"
            )
            let copyFrame = try XCTUnwrap(accessibleFrame(of: copyButton))
            XCTAssertGreaterThanOrEqual(
                copyFrame.minY, panel.frame.minY - 1,
                "offset=\(textSize.pointOffset) 最小高度(136pt)下底栏按钮底边(\(copyFrame.minY))被裁切出面板底边(\(panel.frame.minY))"
            )
            XCTAssertLessThanOrEqual(
                copyFrame.maxY, panel.frame.maxY + 1,
                "offset=\(textSize.pointOffset) 最小高度(136pt)下底栏按钮顶边(\(copyFrame.maxY))超出面板顶边(\(panel.frame.maxY))"
            )

            XCTAssertNil(
                nativeAccessibleElement(containing: "复制原文", role: .button, in: panel),
                "offset=\(textSize.pointOffset) 最小高度(136pt)下应隐藏堆叠原文区为译文与底栏让出空间"
            )

            controller.applyUserResize(to: PanelSizing.compactOriginalMinHeight)
            try await Task.sleep(for: .milliseconds(150))

            let expandedScroll = try translationScrollView()
            XCTAssertGreaterThan(
                expandedScroll.contentView.bounds.height, 35,
                "恢复到 180pt（offset=\(textSize.pointOffset)）后译文区仍应保持可读高度"
            )
            XCTAssertNotNil(
                nativeAccessibleElement(containing: "复制原文", role: .button, in: panel),
                "恢复到 180pt（offset=\(textSize.pointOffset)）后堆叠原文区应重新出现"
            )
            let expandedCopyButton = try XCTUnwrap(
                nativeAccessibleElement(containing: "复制译文", role: .button, in: panel)
            )
            let expandedCopyFrame = try XCTUnwrap(accessibleFrame(of: expandedCopyButton))
            XCTAssertGreaterThanOrEqual(
                expandedCopyFrame.minY, panel.frame.minY - 1,
                "offset=\(textSize.pointOffset) 180pt 下底栏按钮底边(\(expandedCopyFrame.minY))不能超出面板底边(\(panel.frame.minY))"
            )
            XCTAssertLessThanOrEqual(
                expandedCopyFrame.maxY, panel.frame.maxY + 1,
                "offset=\(textSize.pointOffset) 180pt 下底栏按钮顶边(\(expandedCopyFrame.maxY))不能超出面板顶边(\(panel.frame.maxY))"
            )
        }
    }

    func testBottomDragFromCompactedMinimumDoesNotFlashStackedOriginal() async throws {
        makeController()
        showPanel(
            translation: "Swift 并发简化了 macOS 应用中的异步编程。",
            original: "Swift concurrency simplifies asynchronous programming in macOS apps.",
            action: .translate
        )
        await waitUntil {
            self.session.phase?.content == .done
                && self.controller.sizingModuleForTesting?.minimumFitHeight != nil
        }

        controller.applyUserResize(toWidth: PanelSizing.minWidth)
        controller.applyUserResize(to: PanelSizing.minHeight)
        try await Task.sleep(for: .milliseconds(150))

        let panel = try activePanel()
        let sizing = try XCTUnwrap(controller.sizingModuleForTesting)
        XCTAssertNil(nativeAccessibleElement(containing: "复制原文", role: .button, in: panel))

        sizing.beginBottomDrag(startHeight: PanelSizing.minHeight)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(sizing.compactsLayout)
        XCTAssertNil(
            nativeAccessibleElement(containing: "复制原文", role: .button, in: panel),
            "在 136pt 手动模式下按下缩放手柄不应把堆叠原文区闪回视图"
        )
        try assertButtonInsidePanel("复制译文", in: panel, context: "136pt 按下底边拖拽瞬间")

        let visible = ScreenAnchor.visibleFrame(containing: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        XCTAssertEqual(
            sizing.draggedHeight(dragDeltaY: 40, topY: panel.frame.maxY, screenMinY: visible.minY),
            PanelSizing.minHeight
        )
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(
            nativeAccessibleElement(containing: "复制原文", role: .button, in: panel),
            "顶着 136pt 底限向上拖时堆叠原文区应继续隐藏"
        )
        try assertButtonInsidePanel("复制译文", in: panel, context: "136pt 顶底限拖拽中")

        _ = sizing.endBottomDrag(finalHeight: PanelSizing.minHeight)
    }

    func testCompactToStandardPresetRecoversStackedOriginalMidScreenAndNearBottomEdge() async throws {
        let sentence = "Swift concurrency simplifies asynchronous programming in macOS apps."
        let translation = "Swift 并发简化了 macOS 应用中的异步编程。"

        makeController()
        showPanel(translation: translation, original: sentence, action: .translate)
        await waitUntil {
            self.session.phase?.content == .done
                && (self.controller.sizingModuleForTesting?.topChromeHeight ?? 0) > 0
                && self.controller.sizingModuleForTesting?.minimumFitHeight != nil
        }
        let initialMinimum = try XCTUnwrap(controller.sizingModuleForTesting?.minimumFitHeight)
        await waitUntil { (self.controller.panelFrame?.height ?? 0) + 0.5 >= initialMinimum }
        let recordedTopChrome = try XCTUnwrap(controller.sizingModuleForTesting?.topChromeHeight)
        XCTAssertGreaterThan(recordedTopChrome, 0)

        controller.applySizePreset(.compact)
        try await Task.sleep(for: .milliseconds(150))
        let panel = try activePanel()
        XCTAssertEqual(panel.frame.height, PanelSizing.minHeight, accuracy: 0.5)
        XCTAssertNil(nativeAccessibleElement(containing: "复制原文", role: .button, in: panel))
        XCTAssertEqual(
            controller.sizingModuleForTesting?.topChromeHeight, recordedTopChrome,
            "仅因紧凑模式隐藏堆叠原文时不应把 topChromeHeight 清零"
        )

        controller.applySizePreset(.standard)
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(controller.panelFrame?.height) + 0.5, initialMinimum,
            "中屏从紧凑切回标准预设应同步恢复含 topChromeHeight 的完整高度"
        )
        await waitUntil { self.nativeAccessibleElement(containing: "复制原文", role: .button, in: panel) != nil }
        try await Task.sleep(for: .milliseconds(100))
        try assertButtonInsidePanel("复制原文", in: panel, context: "中屏紧凑切回标准预设")
        try assertButtonInsidePanel("复制译文", in: panel, context: "中屏紧凑切回标准预设")
        XCTAssertGreaterThanOrEqual(try translationScrollView().contentView.bounds.height, PanelSizing.minTranslationHeight)

        controller.applySizePreset(.compact)
        await waitUntil { self.nativeAccessibleElement(containing: "复制原文", role: .button, in: panel) == nil }
        let visible = ScreenAnchor.visibleFrame(containing: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        let safe = ScreenAnchor.insetVisibleFrame(from: visible)
        var bottomEdgeCompact = panel.frame
        bottomEdgeCompact.origin.y = safe.minY
        panel.setFrame(bottomEdgeCompact, display: true)
        try await Task.sleep(for: .milliseconds(100))

        controller.applySizePreset(.standard)
        XCTAssertGreaterThanOrEqual(
            panel.frame.height + 0.5, initialMinimum,
            "贴近屏幕底缘从紧凑切回标准预设时应同步抬高顶边并恢复完整高度，不能困在矮框里"
        )
        await waitUntil { self.nativeAccessibleElement(containing: "复制原文", role: .button, in: panel) != nil }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertGreaterThanOrEqual(panel.frame.height + 0.5, initialMinimum)
        XCTAssertGreaterThanOrEqual(panel.frame.minY, safe.minY - 1)
        try assertButtonInsidePanel("复制原文", in: panel, context: "屏幕底缘紧凑切回标准预设")
        try assertButtonInsidePanel("复制译文", in: panel, context: "屏幕底缘紧凑切回标准预设")
        XCTAssertGreaterThanOrEqual(try translationScrollView().contentView.bounds.height, PanelSizing.minTranslationHeight)
    }

    func testExpandedOriginalResetsWhenResizedBelowCompactThreshold() async throws {
        let longOriginal = String(
            repeating: "A long original paragraph that overflows two lines in the translation panel.\n",
            count: 8
        )
        makeController()
        showPanel(translation: "短译文", original: longOriginal, action: .translate)
        await waitUntil {
            self.session.phase?.content == .done
                && self.controller.sizingModuleForTesting?.minimumFitHeight != nil
        }
        let panel = try activePanel()
        controller.applyUserResize(to: 420)
        await waitUntil { self.nativeAccessibleElement(containing: "展开", role: .button, in: panel) != nil }

        let expandButton = try XCTUnwrap(nativeAccessibleElement(containing: "展开", role: .button, in: panel))
        XCTAssertTrue(pressNativeButton(expandButton))
        await waitUntil { self.nativeAccessibleElement(containing: "收起", role: .button, in: panel) != nil }

        controller.applyUserResize(to: PanelSizing.minHeight)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(nativeAccessibleElement(containing: "收起", role: .button, in: panel))
        XCTAssertNil(nativeAccessibleElement(containing: "复制原文", role: .button, in: panel))

        controller.applyUserResize(to: PanelSizing.compactOriginalMinHeight)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(
            nativeAccessibleElement(containing: "收起", role: .button, in: panel),
            "低于 180pt 后重新拉回 180pt，原文展开态应已重置为折叠态"
        )
        XCTAssertNotNil(nativeAccessibleElement(containing: "展开", role: .button, in: panel))
        try assertButtonInsidePanel("复制原文", in: panel, context: "展开后跌破 180pt 再恢复到 180pt")
        try assertButtonInsidePanel("复制译文", in: panel, context: "展开后跌破 180pt 再恢复到 180pt")
    }

    func testWideSplitAtMinimumHeightKeepsSidebarAndActionBarInsidePanelBounds() async throws {
        makeController()
        showPanel(
            translation: "Swift 并发简化了 macOS 应用中的异步编程。",
            original: "Swift concurrency simplifies asynchronous programming in macOS apps.",
            action: .translate
        )
        await waitUntil {
            self.session.phase?.content == .done
                && self.controller.sizingModuleForTesting?.minimumFitHeight != nil
        }

        controller.applyUserResize(toWidth: PanelSizing.bilingualSplitThreshold)
        controller.applyUserResize(to: PanelSizing.minHeight)
        try await Task.sleep(for: .milliseconds(150))

        let panel = try activePanel()
        XCTAssertEqual(panel.frame.width, PanelSizing.bilingualSplitThreshold, accuracy: 0.5)
        XCTAssertEqual(panel.frame.height, PanelSizing.minHeight, accuracy: 0.5)
        try assertButtonInsidePanel("复制原文", in: panel, context: "宽窗双栏最小高度(640x136)侧栏")
        try assertButtonInsidePanel("复制译文", in: panel, context: "宽窗双栏最小高度(640x136)底栏")
        let rightScroll = try rightmostScrollView(in: try XCTUnwrap(panel.contentView))
        XCTAssertGreaterThan(rightScroll.contentView.bounds.height, 35, "宽窗双栏最小高度下右侧译文区仍应保持可读高度")
    }

    func testOriginalExpandAndCollapseKeepsTopChromePositiveAndReversible() async throws {
        let longOriginal = String(
            repeating: "A long paragraph exercises smooth original expansion without collapsing to zero height.\n",
            count: 14
        )
        let hostedSession = TranslationSession(
            service: SingleDeltaPort(text: "短译文"),
            settings: { LLMSettings() }
        )
        hostedSession.translate(longOriginal, action: .translate)
        await waitUntil { hostedSession.phase?.content == .done }

        let sizing = PanelSizingModule()
        var topChromeSamples: [CGFloat] = []
        sizing.onInvalidate = {
            if let top = sizing.topChromeHeight {
                topChromeSamples.append(top)
            }
        }
        let speech = PanelSpeechController()
        let entry = PanelEntry.text(
            CapturedText(text: longOriginal, method: .accessibility),
            action: .translate
        )
        let replacement = PanelReplacementModule(access: ClipboardLoanAccess()) { _, _ in .failure(.selectionChanged) }
        let replacementState = replacement.makeState(entry: entry)
        let actionState = PanelActionState(replacement: replacementState)
        let execution = PanelExecutionModule(
            session: hostedSession,
            replacement: replacement,
            replacementState: replacementState,
            stopSpeech: { speech.stop() }
        )
        let host = NSHostingView(
            rootView: TranslationPanelView(
                session: hostedSession,
                actionState: actionState,
                speech: speech,
                execution: execution,
                sizing: sizing,
                environment: PanelViewEnvironment(),
                actions: .empty
            )
            .frame(width: PanelSizing.initialWidth, height: PanelSizing.defaultMaxHeight)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: PanelSizing.initialWidth, height: PanelSizing.defaultMaxHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        await waitUntil {
            sizing.topChromeHeight != nil
                && self.nativeAccessibleElement(containing: "展开", role: .button, in: window) != nil
        }
        let collapsedTopChrome = try XCTUnwrap(sizing.topChromeHeight)
        XCTAssertGreaterThan(collapsedTopChrome, 0)
        XCTAssertNil(nativeAccessibleElement(containing: "收起", role: .button, in: window))

        topChromeSamples.removeAll()
        let expandButton = try XCTUnwrap(nativeAccessibleElement(containing: "展开", role: .button, in: window))
        XCTAssertTrue(pressNativeButton(expandButton))

        await waitUntil {
            self.nativeAccessibleElement(containing: "收起", role: .button, in: window) != nil
                && (sizing.topChromeHeight ?? 0) > collapsedTopChrome + 20
        }
        try await Task.sleep(for: .seconds(DesignTokens.Motion.discreteHeightDuration + 0.1))
        let expandedTopChrome = try XCTUnwrap(sizing.topChromeHeight)
        XCTAssertGreaterThan(expandedTopChrome, collapsedTopChrome + 20)
        XCTAssertFalse(topChromeSamples.isEmpty)
        XCTAssertTrue(
            topChromeSamples.allSatisfy { $0 >= collapsedTopChrome - 1 },
            "Expanding must never collapse topChrome below its resting collapsed height: \(topChromeSamples)"
        )
        XCTAssertNil(nativeAccessibleElement(containing: "展开", role: .button, in: window))

        let collapseButton = try XCTUnwrap(nativeAccessibleElement(containing: "收起", role: .button, in: window))
        XCTAssertTrue(pressNativeButton(collapseButton))

        await waitUntil {
            self.nativeAccessibleElement(containing: "展开", role: .button, in: window) != nil
                && abs((sizing.topChromeHeight ?? 0) - collapsedTopChrome) < 2
        }
        try await Task.sleep(for: .seconds(DesignTokens.Motion.discreteHeightDuration + 0.1))
        let settledCollapsedTopChrome = try XCTUnwrap(sizing.topChromeHeight)
        XCTAssertEqual(settledCollapsedTopChrome, collapsedTopChrome, accuracy: 2)
        XCTAssertNil(nativeAccessibleElement(containing: "收起", role: .button, in: window))
    }

    private func attachPanelSnapshot(_ name: String) throws {
        let panel = try XCTUnwrap(NSApp.windows.first {
            $0 is NonActivatingPanel && $0.isVisible && $0.frame == controller.panelFrame
        })
        let view = try XCTUnwrap(panel.contentView)
        try NativeUIReviewCapture.save(view, name: name)
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }


    private func makeController(textSize: ReadingTextSize = .standard) {
        controller = TranslationPanelController(settings: { LLMSettings() }, makeSession: { [unowned self] in self.session }, readingTextSize: { textSize })
    }

    private func activePanel() throws -> NonActivatingPanel {
        try XCTUnwrap(NSApp.windows.compactMap { window -> NonActivatingPanel? in
            guard let panel = window as? NonActivatingPanel, panel.isVisible, panel.frame == controller.panelFrame else {
                return nil
            }
            return panel
        }.max { $0.windowNumber < $1.windowNumber })
    }

    private func accessibleFrame(of element: NSObject) -> CGRect? {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard element.responds(to: selector) else { return nil }
        let getter = unsafeBitCast(
            element.method(for: selector),
            to: (@convention(c) (NSObject, Selector) -> CGRect).self
        )
        return getter(element, selector)
    }

    private func assertButtonInsidePanel(_ label: String, in panel: NonActivatingPanel, context: String) throws {
        let button = try XCTUnwrap(
            nativeAccessibleElement(containing: label, role: .button, in: panel),
            "\(context)：应存在「\(label)」按钮"
        )
        let frame = try XCTUnwrap(accessibleFrame(of: button))
        XCTAssertGreaterThanOrEqual(
            frame.minY, panel.frame.minY - 1,
            "\(context)：「\(label)」底边(\(frame.minY))超出面板底边(\(panel.frame.minY))"
        )
        XCTAssertLessThanOrEqual(
            frame.maxY, panel.frame.maxY + 1,
            "\(context)：「\(label)」顶边(\(frame.maxY))超出面板顶边(\(panel.frame.maxY))"
        )
        XCTAssertGreaterThanOrEqual(
            frame.minX, panel.frame.minX - 1,
            "\(context)：「\(label)」左边(\(frame.minX))超出面板左边(\(panel.frame.minX))"
        )
        XCTAssertLessThanOrEqual(
            frame.maxX, panel.frame.maxX + 1,
            "\(context)：「\(label)」右边(\(frame.maxX))超出面板右边(\(panel.frame.maxX))"
        )
    }

    private func translationScrollView() throws -> NSScrollView {
        let panel = try activePanel()
        return try XCTUnwrap(bottomMostScrollView(in: try XCTUnwrap(panel.contentView)))
    }

    private func rightmostScrollView(in root: NSView) throws -> NSScrollView {
        func collect(in view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap { collect(in: $0) }
        }
        return try XCTUnwrap(collect(in: root).max {
            $0.convert($0.bounds, to: nil).midX < $1.convert($1.bounds, to: nil).midX
        })
    }

    private func bottomMostScrollView(in root: NSView) -> NSScrollView? {
        func collect(in view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap { collect(in: $0) }
        }
        return collect(in: root).min {
            $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY
        }
    }

    private func scrollGesture(_ scroll: NSScrollView, delta: Int32) async throws {
        for (phase, amount): (CGScrollPhase, Int32) in [(.began, 0), (.changed, delta), (.ended, 0)] {
            let cgEvent = try XCTUnwrap(CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                wheel1: amount, wheel2: 0, wheel3: 0
            ))
            cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
            scroll.scrollWheel(with: event)
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func showPanel(
        translation: String, original: String = "原文", action: HintAction = .translate,
        selectionY: CGFloat? = nil, responseDelay: Duration = .zero,
        settings: LLMSettings = LLMSettings()
    ) {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        session = TranslationSession(
            service: SingleDeltaPort(text: translation, delay: responseDelay),
            settings: { settings }
        )
        controller.show(
            captured: CapturedText(
                text: original, method: .accessibility,
                frame: NSRect(x: visible.minX + 200, y: selectionY ?? visible.maxY - 80, width: 80, height: 16)
            ),
            action: action
        )
        NSApp.windows.first { $0 is NonActivatingPanel && $0.frame == controller.panelFrame }?
            .appearance = NSAppearance(named: .aqua)
    }

    private func showImagePanel(translation: String = "图片译文", responseDelay: Duration = .zero) {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        session = TranslationSession(
            service: SingleDeltaPort(text: translation, delay: responseDelay),
            settings: { LLMSettings() },
            recognizeImageText: { _ in .text("screenshot text") }
        )
        controller.show(
            image: makeTestImage(),
            selectionFrame: NSRect(x: visible.minX + 200, y: visible.maxY - 80, width: 80, height: 16)
        )
    }
}

private struct ControlledDeltaPort: TranslationPort {
    let output: LLMStream
    let continuation: LLMStream.Continuation

    init() {
        (output, continuation) = LLMStream.makeStream()
    }

    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream { output }
    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream { output }
}

private struct SingleDeltaPort: TranslationPort {
    private let text: String
    private let delay: Duration

    init(text: String, delay: Duration = .zero) {
        self.text = text
        self.delay = delay
    }

    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        let output = self.text
        let waitDuration = self.delay
        return LLMStream { continuation in
            Task { @MainActor in
                try? await Task.sleep(for: waitDuration)
                continuation.yield(.text(output))
                continuation.finish()
            }
        }
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        let output = self.text
        let waitDuration = self.delay
        return LLMStream { continuation in
            Task { @MainActor in
                try? await Task.sleep(for: waitDuration)
                continuation.yield(.text(output))
                continuation.finish()
            }
        }
    }
}
