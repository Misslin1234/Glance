import AppKit
import SwiftUI
import XCTest
@testable import Glance

extension XCTestCase {
    @MainActor
    func nativeAccessibleElement(
        containing text: String, role: NSAccessibility.Role? = nil, in element: NSObject
    ) -> NSObject? {
        func value(_ name: String) -> AnyObject? {
            let selector = NSSelectorFromString(name)
            guard element.responds(to: selector) else { return nil }
            return element.perform(selector)?.takeUnretainedValue()
        }
        func textValue(_ name: String) -> String? {
            if let string = value(name) as? String { return string }
            if let attributed = value(name) as? NSAttributedString { return attributed.string }
            return nil
        }
        let matchesRole = role == nil || value("accessibilityRole") as? String == role?.rawValue
        if matchesRole, ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "title"].contains(where: {
            textValue($0)?.contains(text) == true
        }) { return element }
        for child in value("accessibilityChildren") as? [NSObject] ?? [] {
            if let match = nativeAccessibleElement(containing: text, role: role, in: child) { return match }
        }
        return nil
    }

    @MainActor
    func pressNativeButton(_ element: NSObject) -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard element.responds(to: selector) else { return false }
        let press = unsafeBitCast(element.method(for: selector), to: (@convention(c) (NSObject, Selector) -> Bool).self)
        return press(element, selector)
    }
}

@MainActor
class TranslationPanelTestCase: XCTestCase {
    var controller: TranslationPanelController!
    var port: LifecycleStubPort!
    var session: TranslationSession!

    override func tearDown() async throws {
        controller?.dismiss()
        URLProtocolStub.reset()
        try await super.tearDown()
    }

    func makeSession() -> TranslationSession {
        let session = TranslationSession(service: port, settings: { LLMSettings() })
        self.session = session
        return session
    }

    func visibleFloatingPanels() -> [NonActivatingPanel] {
        NSApp.windows.compactMap { window in
            guard let panel = window as? NonActivatingPanel, panel.isVisible else { return nil }
            return panel
        }
    }

    func showPanel(
        text: String = "hello world",
        behavior: LifecycleStubPort.Behavior = .deltas(["你好，世界"])
    ) {
        port = LifecycleStubPort(behavior: behavior)
        controller = TranslationPanelController(makeSession: { [unowned self] in self.makeSession() })
        controller.show(
            captured: CapturedText(
                text: text, method: .accessibility,
                frame: NSRect(x: 400, y: 400, width: 80, height: 16)
            ),
            action: .translate
        )
    }
}

@MainActor
final class TranslationPanelLifecycleTests: TranslationPanelTestCase {
    override func setUp() async throws {
        try await super.setUp()
        await requireSoleGlanceInstance()
    }

    /// #83 / #87：外点/取消钉住保留同图；关闭/换新清掉会话、缓存与旧执行入口的图片。
    func testScreenshotImagesReleaseFromAllPanelOwnersOnCloseAndReplacement() async throws {
        let port = LifecycleStubPort(behavior: .deltas(["translation"]))
        controller = TranslationPanelController(makeSession: {
            TranslationSession(
                service: port,
                settings: { LLMSettings() },
                recognizeImageText: { _ in .text("screenshot text") }
            )
        })
        for replace in [false, true] {
            weak var owner: ScreenshotImageOwner?
            var image: CapturedImage?
            do {
                let probe = ScreenshotImageOwner()
                owner = probe
                let png = makeTestImage().pngData
                let bytes = malloc(png.count)!
                png.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: png.count)
                image = CapturedImage(pngData: Data(bytesNoCopy: bytes, count: png.count,
                    deallocator: .custom { pointer, _ in withExtendedLifetime(probe) { free(pointer) } }),
                    pixelSize: makeTestImage().pixelSize)
            }
            controller.show(image: try XCTUnwrap(image), selectionFrame: nil)
            image = nil
            let window = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.panelWindowNumber)))
            let host = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> }.first)
            let session = host.rootView.session
            let execution = try XCTUnwrap(controller.execution)
            XCTAssertEqual(session.phase?.origin, .screenshot)
            await waitUntil { session.phase?.content == .done }
            controller.togglePin()
            controller.togglePin()
            XCTAssertNotNil(owner)
            XCTAssertTrue(execution.execute(.targetLanguage(.english)), "同图改语言仍可用")
            await waitUntil { session.phase?.content == .done }
            XCTAssertTrue(execution.execute(.changeScreenshotMode(.vision)), "同图切模型看图仍可用")
            await waitUntil { session.phase?.content == .done }
            XCTAssertNotNil(owner)
            if replace {
                controller.show(captured: CapturedText(text: "new text", method: .accessibility), action: .translate)
            } else {
                host.rootView.actions.onClose()
            }
            XCTAssertNil(session.phase)
            XCTAssertFalse(execution.execute(.resend))
            await waitUntil { owner == nil }
            XCTAssertNil(owner, "所有 PNG 持有者（含本机识字缓存与视图）都已释放，不能仅清 session.phase")
        }
    }

    /// 回归真实取词呈现链路：旧窗口淡出时不能观察新面板的原文与译文。
    func testCaptureReplacementDoesNotRewriteTheOldPanelsSession() async throws {
        let port = LifecycleStubPort(behavior: .hang)
        controller = TranslationPanelController(makeSession: { TranslationSession(service: port, settings: { LLMSettings() }) })
        let presenter = CapturePresenter(translationPanel: controller)
        presenter.present(.captured(CapturedText(text: "old source", method: .accessibility)))
        await waitUntil { port.calls == 1 }
        let oldWindow = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.panelWindowNumber)))
        let oldHost = try XCTUnwrap(oldWindow.contentView?.subviews.compactMap {
            $0 as? NSHostingView<TranslationPanelView>
        }.first)
        let oldSession = oldHost.rootView.session

        presenter.present(.captured(CapturedText(text: "new source", method: .accessibility)))
        await waitUntil { port.calls == 2 }
        let newWindow = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.panelWindowNumber)))
        let newHost = try XCTUnwrap(newWindow.contentView?.subviews.compactMap {
            $0 as? NSHostingView<TranslationPanelView>
        }.first)
        XCTAssertNotIdentical(oldHost.rootView.session, newHost.rootView.session,
                              "旧视图持有自己的会话，不能被新翻译改写")
        XCTAssertNil(oldSession.phase, "关闭清空旧会话，新请求不能让它复活")
        XCTAssertEqual(newHost.rootView.session.phase?.original, "new source")
        await waitUntil { port.hangCancelled }
    }

    /// 三个生产入口均由面板创建会话；同面板的临时语言与重发只属于自己。
    func testTextImageAndInputOwnIndependentSessionsWhileResendReusesCurrent() async throws {
        let port = LifecycleStubPort(behavior: .deltas(["translation"]))
        var sessions: [TranslationSession] = []
        controller = TranslationPanelController(makeSession: {
            let next = TranslationSession(
                service: port,
                settings: { LLMSettings() },
                recognizeImageText: { _ in .text("screenshot text") }
            )
            sessions.append(next)
            return next
        })
        let presenter = CapturePresenter(translationPanel: controller)
        presenter.present(.captured(CapturedText(text: "text source", method: .accessibility)))
        let textSession = try XCTUnwrap(sessions.last)
        await waitUntil { textSession.phase?.content == .done }
        XCTAssertEqual(textSession.phase?.origin, .capturedText)
        let textExecution = try XCTUnwrap(controller.execution)
        XCTAssertTrue(textExecution.execute(.targetLanguage(.japanese)))
        await waitUntil { textSession.phase?.content == .done }
        XCTAssertEqual(sessions.count, 1, "同面板重发不能另建会话")
        XCTAssertEqual(textSession.phase?.targetLanguage, .japanese)

        presenter.present(image: makeTestImage(), selectionFrame: nil)
        let imageSession = try XCTUnwrap(sessions.last)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertNotIdentical(textSession, imageSession)
        XCTAssertNil(textSession.phase)
        XCTAssertFalse(textExecution.execute(.resend), "旧面板回调不能重发新会话")
        await waitUntil { imageSession.phase?.content == .done }
        XCTAssertEqual(imageSession.phase?.origin, .screenshot)
        XCTAssertEqual(imageSession.phase?.targetLanguage, .simplifiedChinese, "新面板不继承旧面板的临时目标")

        let pasteboard = NSPasteboard.withUniqueName()
        let panelController = try XCTUnwrap(controller)
        let input = InputTranslationController(
            makeSession: {
                let next = TranslationSession(service: port, settings: { LLMSettings() })
                sessions.append(next)
                return next
            },
            settings: { LLMSettings() },
            pasteboard: pasteboard,
            onWillSubmit: { [weak panelController] in
                panelController?.dismissForCompetingIntent()
            },
            reduceMotion: { true }
        )
        defer {
            input.dismiss()
            pasteboard.releaseGlobally()
        }
        input.show()
        input.draft = "input source"
        input.targetMode = .fixed(.english)
        input.submit()
        let inputSession = input.session
        XCTAssertEqual(sessions.count, 3)
        XCTAssertNotIdentical(imageSession, inputSession)
        XCTAssertNil(controller.panelWindowNumber, "输入命令舱提交新翻译时应收起活跃译文面板")
        XCTAssertNil(imageSession.phase)
        await waitUntil { inputSession.phase?.content == .done }
        XCTAssertEqual(inputSession.phase?.origin, .input)
        XCTAssertEqual(inputSession.phase?.original, "input source")
        XCTAssertEqual(inputSession.phase?.targetLanguage, .english)
        let previousResultID = try XCTUnwrap(inputSession.phase?.resultID)
        input.resend()
        await waitUntil {
            inputSession.phase?.resultID != previousResultID && inputSession.phase?.content == .done
        }
        XCTAssertEqual(sessions.count, 3, "输入结果重发仍沿用自身会话")
        input.dismiss()
        XCTAssertNil(inputSession.phase, "显式关闭清空当前会话")
    }

    /// 模拟不响应取消的本机识别：准备结果迟到也不能复活截图会话或误发请求。
    func testReplacedScreenshotsLateDetectionCannotAffectInputResult() async throws {
        let port = LifecycleStubPort(behavior: .deltas(["current translation"]))
        var pending: CheckedContinuation<ScreenshotTextRecognition, Never>?
        var detectionReturned = false
        var sessions: [TranslationSession] = []
        defer { pending?.resume(returning: .empty) }
        controller = TranslationPanelController(makeSession: {
            let next = TranslationSession(
                service: port, settings: { LLMSettings(automaticallySelectTargetLanguage: true) },
                recognizeImageText: { _ in
                    let recognized = await withCheckedContinuation { pending = $0 }
                    detectionReturned = true
                    return recognized
                }
            )
            sessions.append(next)
            return next
        })
        let presenter = CapturePresenter(translationPanel: controller)
        presenter.present(image: makeTestImage(), selectionFrame: nil)
        let screenshotSession = try XCTUnwrap(sessions.last)
        await waitUntil { pending != nil }
        XCTAssertEqual(screenshotSession.phase?.content, .detectingLanguage)

        let pasteboard = NSPasteboard.withUniqueName()
        let panelController = try XCTUnwrap(controller)
        let input = InputTranslationController(
            makeSession: {
                TranslationSession(service: port, settings: { LLMSettings() })
            },
            settings: { LLMSettings() },
            pasteboard: pasteboard,
            onWillSubmit: { [weak panelController] in
                panelController?.dismissForCompetingIntent()
            },
            reduceMotion: { true }
        )
        defer {
            input.dismiss()
            pasteboard.releaseGlobally()
        }
        input.show()
        input.draft = "current source"
        input.targetMode = .fixed(.english)
        input.submit()
        let current = input.session
        await waitUntil { current.phase?.content == .done }
        let currentResult = try XCTUnwrap(current.phase)
        XCTAssertNil(controller.panelWindowNumber, "输入命令舱提交应关闭活跃截图面板")
        XCTAssertNil(screenshotSession.phase)
        let continuation = try XCTUnwrap(pending)
        pending = nil
        continuation.resume(
            returning: .recognized(
                text: "テスト",
                detectedLanguage: DetectedLanguage(languageCode: "ja", confidence: 1, isLowConfidence: false)
            )
        )
        await waitUntil { detectionReturned }
        XCTAssertNil(screenshotSession.phase, "迟到识别不能恢复已关闭的会话")
        XCTAssertEqual(current.phase, currentResult, "当前输入结果的身份、语言与译文保持不变")
        XCTAssertEqual(port.calls, 1, "只发送当前输入翻译，旧截图识别后不得发请求")
    }

    /// 外部服务在取消后仍交回增量与失败：旧流终止，当前结果不受影响。
    func testReplacedTextsLateDeltasAndFailureCannotAffectCurrentResult() async throws {
        let (oldStream, oldOutput) = LLMStream.makeStream()
        let (currentStream, currentOutput) = LLMStream.makeStream()
        let port = LifecycleControlledPort(old: oldStream, current: currentStream)
        var sessions: [TranslationSession] = []
        controller = TranslationPanelController(makeSession: {
            let next = TranslationSession(service: port, settings: { LLMSettings() }, deltaFlushInterval: 0)
            sessions.append(next)
            return next
        })
        let presenter = CapturePresenter(translationPanel: controller)
        presenter.present(.captured(CapturedText(text: "old source", method: .accessibility)))
        let old = try XCTUnwrap(sessions.last)
        oldOutput.yield(.text("old translation"))
        await waitUntil { old.phase?.translation == "old translation" }

        presenter.present(.captured(CapturedText(text: "current source", method: .accessibility)))
        let current = try XCTUnwrap(sessions.last)
        let resultID = try XCTUnwrap(current.phase?.resultID)
        currentOutput.yield(.text("current translation"))
        await waitUntil { current.phase?.translation == "current translation" }
        if case .terminated = oldOutput.yield(.text("late old delta")) {
            // 旧消费任务已取消；即便上游不停止产出也无法交付。
        } else {
            XCTFail("换新应取消旧请求的消费")
        }
        oldOutput.finish(throwing: LLMError(.network("late old failure")))
        currentOutput.finish()
        await waitUntil { current.phase?.content == .done }
        XCTAssertNil(old.phase)
        XCTAssertEqual(current.phase?.resultID, resultID)
        XCTAssertEqual(current.phase?.original, "current source")
        XCTAssertEqual(current.phase?.translation, "current translation")
    }

    func testNewPanelDefaultsUnpinnedAtNormalWindowLevel() async throws {
        showPanel()
        await waitUntil { self.session.phase?.content == .done }
        let number = try XCTUnwrap(controller.panelWindowNumber)
        let panel = try XCTUnwrap(NSApp.window(withWindowNumber: number))
        XCTAssertFalse(controller.isPinned, "新翻译默认不钉住")
        XCTAssertEqual(panel.level, .normal)
        try await Task.sleep(for: .milliseconds(120))
        try NativeUIReviewCapture.save(try XCTUnwrap(panel.contentView), name: "translation-unpinned")
    }

    func testLongSourcePanelExpandsOriginalCopiesCompleteTranslationAndCloses() async throws {
        let vault = ClipboardVault(pasteboard: .general)
        let clipboardSnapshot = vault.save()
        defer { vault.restore(clipboardSnapshot) }
        let sourceTail = "\nOriginal ending remains available."
        let sourceBody = String(repeating: "A long article keeps every paragraph available for translation and review.\n\n", count: 500)
        let source = String(sourceBody.prefix(30_000 - sourceTail.count)) + sourceTail
        let translationTail = "\n\n完整译文的结尾仍然保留。"
        let translatedParagraph = String(repeating: "长文翻译保留完整内容，读者可以展开原文核对，并复制全部译文。", count: 30)
        let translationBody = "### 长文译文\n\n" + String(repeating: translatedParagraph + "\n\n", count: 40)
        let translation = String(translationBody.prefix(26_000 - translationTail.count)) + translationTail
        XCTAssertEqual(source.count, 30_000)
        XCTAssertGreaterThan(translation.count, 24_000)

        showPanel(text: source, behavior: .deltas([translation]))
        await waitUntil { self.session.phase?.content == .done }
        let panel = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.panelWindowNumber)))
        let host = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> }.first)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        await waitUntil { panel.isKeyWindow }
        host.layoutSubtreeIfNeeded()
        await waitUntil { self.nativeAccessibleElement(containing: "展开", role: .button, in: panel) != nil }
        let expand = try XCTUnwrap(nativeAccessibleElement(containing: "展开", role: .button, in: panel))
        XCTAssertTrue(pressNativeButton(expand))
        await waitUntil { self.nativeAccessibleElement(containing: "收起", role: .button, in: panel) != nil }
        XCTAssertNotNil(nativeAccessibleElement(containing: sourceTail.trimmingCharacters(in: .whitespacesAndNewlines), in: panel),
                        "展开后的真实原文视图保留末尾内容")
        XCTAssertEqual(session.phase?.original, source)
        XCTAssertEqual(session.phase?.translation, translation)
        XCTAssertTrue(panel.isVisible)
        // 可访问状态先于展开动画结束；截图须等原文槽和面板尺寸结算后的画面。
        try await Task.sleep(for: .seconds(DesignTokens.Motion.discreteHeightDuration + 0.1))
        let contentView = try XCTUnwrap(panel.contentView)
        contentView.layoutSubtreeIfNeeded()
        contentView.displayIfNeeded()
        try NativeUIReviewCapture.save(contentView, name: "long-source-panel")

        let copy = try XCTUnwrap(nativeAccessibleElement(containing: "复制译文", role: .button, in: panel))
        XCTAssertTrue(pressNativeButton(copy))
        await waitUntil { NSPasteboard.general.string(forType: .string) == translation }
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), translation, "真实复制入口不能截断长译文")
        XCTAssertEqual(port.calls, 1)
        let completedSession = try XCTUnwrap(session)
        host.rootView.actions.onClose()
        XCTAssertNil(controller.panelWindowNumber)
        XCTAssertNil(completedSession.phase)
    }

    func testDefaultPanelPreservesResultWhenSwitchingApplications() async throws {
        showPanel()
        await waitUntil { self.session.phase?.content == .done }
        let frame = try XCTUnwrap(controller.panelFrame)
        controller.handleLocalMouseDown(at: NSPoint(x: frame.minX - 20, y: frame.midY))
        XCTAssertNotNil(controller.panelFrame, "切换应用不能关闭译文窗口")
        XCTAssertEqual(session.phase?.translation, "你好，世界", "切换应用不能销毁译文")
    }

    func testEnlargedPanelMountsTitlebarDragRegionWithoutInterceptingHeaderClicks() async throws {
        showPanel()
        await waitUntil { self.session.phase?.content == .done }
        controller.applyUserResize(toWidth: 650)
        controller.applyUserResize(to: 500)
        let frame = try XCTUnwrap(controller.panelFrame)
        let windowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let panel = try XCTUnwrap(NSApp.window(withWindowNumber: windowNumber))
        let contentView = try XCTUnwrap(panel.contentView)
        contentView.layoutSubtreeIfNeeded()
        func hasDragRegion(in view: NSView) -> Bool {
            if view.mouseDownCanMoveWindow { return true }
            return view.subviews.contains(where: hasDragRegion)
        }
        XCTAssertTrue(panel.isMovable, "OpticalTitlebarDragRegion 依赖窗口可移动")
        XCTAssertFalse(panel.isMovableByWindowBackground, "非顶栏空白区不得意外拖动窗口")
        XCTAssertTrue(hasDragRegion(in: contentView), "顶栏应挂载原生 OpticalTitlebarDragRegion")

        let headerPoint = NSPoint(x: frame.midX, y: frame.maxY - 16)
        controller.beginFrameGestureIfHit(at: headerPoint)
        controller.moveWindowWithFrameGesture(at: NSPoint(x: headerPoint.x + 40, y: headerPoint.y - 30))
        controller.endFrameGesture()
        XCTAssertEqual(controller.panelFrame, frame, "手势处理器不再用过时像素带截胡顶栏点击")
        XCTAssertEqual(session.phase?.translation, "你好，世界")
    }

    func testEnlargedPanelEdgeResizesThroughNativeEventMonitors() async throws {
        port = LifecycleStubPort(behavior: .deltas(["你好，世界"]))
        controller = TranslationPanelController(makeSession: { [unowned self] in self.makeSession() })
        let topAnchorY = (NSScreen.main?.visibleFrame.maxY ?? 900) - 80
        controller.show(
            captured: CapturedText(
                text: "hello world",
                method: .accessibility,
                frame: NSRect(x: 400, y: topAnchorY, width: 80, height: 16)
            ),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        controller.applyUserResize(toWidth: 650)
        controller.applyUserResize(to: 500)
        let frame = try XCTUnwrap(controller.panelFrame)
        let windowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let panel = try XCTUnwrap(NSApp.window(withWindowNumber: windowNumber))
        let start = NSPoint(x: frame.midX, y: frame.minY + 3)
        let end = NSPoint(x: start.x, y: start.y - 40)
        for (index, pair) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)].enumerated() {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: pair.0, location: panel.convertPoint(fromScreen: pair.1),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber, context: nil, eventNumber: index + 1,
                clickCount: 1, pressure: pair.0 == .leftMouseUp ? 0 : 1
            ))
            NSApp.sendEvent(event)
        }
        XCTAssertTrue(panel.isVisible, "真实事件监视器接收底边拖拽改高后窗口仍显示")
        XCTAssertEqual(controller.panelFrame?.maxY ?? 0, frame.maxY, accuracy: 0.5)
        XCTAssertGreaterThan(controller.panelFrame?.height ?? 0, frame.height)
        XCTAssertEqual(session.phase?.translation, "你好，世界")
    }

    func testNativeApplicationSwitchDoesNotHidePanel() async throws {
        let finder = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        let previous = NSWorkspace.shared.frontmostApplication
        defer { previous?.activate() }
        showPanel()
        await waitUntil { self.session.phase?.content == .done }
        let frame = try XCTUnwrap(controller.panelFrame)
        let windowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let panel = try XCTUnwrap(NSApp.window(withWindowNumber: windowNumber))
        XCTAssertFalse(panel.hidesOnDeactivate)
        NSApp.activate(ignoringOtherApps: true)
        await waitUntil { NSApp.isActive }
        finder.activate()
        await waitUntil { finder.isActive }
        XCTAssertTrue(panel.isVisible, "真实切换前台应用不能隐藏译文面板")
        XCTAssertEqual(controller.panelFrame, frame)
        XCTAssertEqual(session.phase?.translation, "你好，世界")
    }

    func testOutsideClickPreservesStreamingAndExplicitCloseCancels() async {
        showPanel(behavior: .hang)
        await waitUntil { self.port.calls == 1 }
        XCTAssertNotNil(controller.panelFrame, "切换应用时继续生成")
        XCTAssertNotNil(session.phase)
        XCTAssertFalse(port.hangCancelled)
        controller.dismiss()
        await waitUntil { self.port.hangCancelled }
        XCTAssertNil(controller.panelFrame)
        XCTAssertNil(session.phase)
    }

    func testDragUsesEventWindowCoordinatesAfterResize() async throws {
        showPanel()
        await waitUntil { self.session.phase?.content == .done }
        controller.applyUserResize(toWidth: 600)
        let frame = try XCTUnwrap(controller.panelFrame)
        let windowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let panel = try XCTUnwrap(NSApp.window(withWindowNumber: windowNumber))
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: frame.width - 3, y: 6),
            modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let start = TranslationPanelController.screenPoint(for: event)
        XCTAssertEqual(start.x, frame.maxX - 3)
        XCTAssertEqual(start.y, frame.minY + 6)
        controller.handleLocalMouseDown(at: start)
        controller.beginFrameGestureIfHit(at: start)
        controller.moveWindowWithFrameGesture(at: NSPoint(x: start.x + 40, y: start.y - 30))
        controller.endFrameGesture()
        XCTAssertEqual(controller.panelFrame?.width ?? 0, frame.width + 40, accuracy: 0.5)
        XCTAssertEqual(controller.panelFrame?.height ?? 0, frame.height + 30, accuracy: 0.5)
        XCTAssertEqual(session.phase?.translation, "你好，世界")
    }

    func testPinnedCompletedPanelSurvivesOutsideClick() async {
        showPanel()
        await waitUntil { self.session.phase?.content == .done }

        controller.togglePin()
        XCTAssertTrue(controller.isPinned)
        XCTAssertNotNil(controller.panelFrame, "主动钉住，点外保留")
        XCTAssertEqual(session.phase?.translation, "你好，世界", "译文完整保留")
        try? attachPanelSnapshot("翻译-钉住")
    }

    /// 新翻译替换已钉住的驻留面板（单面板，新替旧）：旧会话停止、新原文入新面板，
    /// 在位替换延续钉住状态与当前左上角位置；显式关闭后重开才恢复默认未钉住并跟新选区定位。
    func testNewTranslationStillReplacesLingeringPanelAndPreservesPinUntilExplicitClose() async throws {
        showPanel()
        await waitUntil { self.session.phase?.content == .done }
        controller.togglePin()
        XCTAssertTrue(controller.isPinned)
        let frameBeforeDrag = try XCTUnwrap(controller.panelFrame)
        let windowBeforeDrag = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.panelWindowNumber)))
        windowBeforeDrag.setFrameOrigin(NSPoint(x: frameBeforeDrag.minX + 120, y: frameBeforeDrag.minY + 40))
        let pinnedFrame = try XCTUnwrap(controller.panelFrame)
        XCTAssertNotNil(controller.panelFrame, "先确认驻留")

        let distantSelection = NSRect(x: 80, y: 520, width: 100, height: 18)
        controller.show(
            captured: CapturedText(text: "replacement", method: .accessibility, frame: distantSelection),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        let replacedFrame = try XCTUnwrap(controller.panelFrame)
        let replacedWindow = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.panelWindowNumber)))
        XCTAssertEqual(session.phase?.original, "replacement", "新翻译替换旧的（旧面板已随 show 先行销毁）")
        XCTAssertTrue(controller.isPinned, "在位替换延续钉住状态")
        XCTAssertEqual(replacedWindow.level, .floating, "在位替换保持置顶窗口层级")
        XCTAssertEqual(replacedFrame.minX, pinnedFrame.minX, accuracy: 0.5, "钉住面板在位替换保持原横坐标")
        XCTAssertEqual(replacedFrame.maxY, pinnedFrame.maxY, accuracy: 0.5, "钉住面板在位替换保持原顶边锚点")

        controller.dismiss()
        XCTAssertFalse(controller.isPinned)
        controller.show(
            captured: CapturedText(text: "after close", method: .accessibility, frame: distantSelection),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        let reopenedFrame = try XCTUnwrap(controller.panelFrame)
        let reopenedWindow = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.panelWindowNumber)))
        XCTAssertFalse(controller.isPinned, "显式关闭后重新弹出恢复默认未钉住")
        XCTAssertEqual(reopenedWindow.level, .normal)
        XCTAssertEqual(reopenedFrame.minX, distantSelection.minX, accuracy: 0.5, "未钉住新面板跟新选区定位")
    }

    /// 取词跳过或失败时仅弹出取词反馈条，不关闭或打断当前已打开的译文面板。
    func testSkippedOrFailedCapturePreservesOpenTranslationPanel() async throws {
        let port = LifecycleStubPort(behavior: .hang)
        controller = TranslationPanelController(makeSession: { [unowned self] in
            let next = TranslationSession(service: port, settings: { LLMSettings() })
            self.session = next
            return next
        })
        let feedback = CaptureResultPanelController(
            wait: { _ in try await Task.sleep(for: .seconds(60)) },
            reduceMotion: { true }
        )
        defer { feedback.dismiss() }
        let presenter = CapturePresenter(capturePanel: feedback, translationPanel: controller)

        presenter.present(.captured(CapturedText(text: "keep me", method: .accessibility)))
        await waitUntil { port.calls == 1 }
        let windowNumber = try XCTUnwrap(controller.panelWindowNumber)

        presenter.present(.skipped(.noSelection))
        XCTAssertTrue(feedback.isVisible, "跳过时弹出取词反馈条")
        XCTAssertEqual(controller.panelWindowNumber, windowNumber, "取词跳过不得关闭现有译文面板")
        XCTAssertFalse(port.hangCancelled, "取词跳过不得中断现有流式请求")
        XCTAssertEqual(session.phase?.original, "keep me")

        presenter.present(.failed(.accessibilityPermission))
        XCTAssertTrue(feedback.isVisible, "失败时弹出取词反馈条")
        XCTAssertEqual(controller.panelWindowNumber, windowNumber, "取词失败不得关闭现有译文面板")
        XCTAssertFalse(port.hangCancelled, "取词失败不得中断现有流式请求")
    }

    func testUnpinnedCompletedPanelPreservesResultAndLowersWindowLevel() async throws {
        showPanel()
        await waitUntil { self.session.phase?.content == .done }
        let windowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let panel = try XCTUnwrap(NSApp.window(withWindowNumber: windowNumber))
        XCTAssertEqual(panel.level, .normal)
        XCTAssertFalse(controller.isPinned)
        controller.togglePin()
        XCTAssertTrue(controller.isPinned)
        XCTAssertEqual(panel.level, .floating)
        controller.togglePin()
        XCTAssertFalse(controller.isPinned)
        XCTAssertEqual(panel.level, .normal)
        XCTAssertNotNil(controller.panelFrame)
        XCTAssertEqual(session.phase?.translation, "你好，世界")
        controller.togglePin()
        XCTAssertEqual(panel.level, .floating)
    }

    func testUnpinnedStreamContinuesWhenClickingAnotherWindow() async throws {
        showPanel(behavior: .hang)
        await waitUntil { self.port.calls == 1 }
        XCTAssertFalse(controller.isPinned)
        let frame = try XCTUnwrap(controller.panelFrame)
        controller.handleLocalMouseDown(at: NSPoint(x: frame.minX - 20, y: frame.midY))
        XCTAssertNotNil(controller.panelFrame)
        XCTAssertFalse(port.hangCancelled)
        XCTAssertEqual(session.phase?.content, .streaming)
    }

    func testOldReplacementCannotMarkNewPanelReplacedOrUnlockBeforeFinishing() async {
        for succeeds in [true, false] {
            let access = ClipboardLoanAccess()
            var replacementCalls: [String] = []
            var pending: CheckedContinuation<Result<ReplacementOutcome, ReplacementFailure>, Never>?
            let module = PanelReplacementModule(access: access) { captured, _ in
                replacementCalls.append(captured.text)
                return await withCheckedContinuation { pending = $0 }
            }
            port = LifecycleStubPort(behavior: .deltas(["translation"]))
            controller = TranslationPanelController(makeSession: { [unowned self] in self.makeSession() }, replacementModule: module)
            controller.show(captured: .init(text: "source A", method: .forced), action: .translate)
            await waitUntil { self.session.phase?.content == .done }
            controller.replaceOriginal()
            await waitUntil { pending != nil }
            controller.show(captured: .init(text: "source B", method: .forced), action: .translate)
            await waitUntil { self.session.phase?.content == .done }
            controller.replaceOriginal()
            XCTAssertEqual(replacementCalls, ["source A"], "B 不穿入 A 的借用，也不排队")
            pending?.resume(returning: succeeds ? .success(.verified) : .failure(.selectionChanged))
            pending = nil
            await waitUntil { !access.isOccupied }
            controller.replaceOriginal()
            await waitUntil { pending != nil }
            XCTAssertEqual(replacementCalls, ["source A", "source B"], "A 完成不能把 B 标成已替换")
            pending?.resume(returning: .success(.verified))
            pending = nil
            await waitUntil { !access.isOccupied }
            controller.replaceOriginal()
            XCTAssertEqual(replacementCalls, ["source A", "source B"], "B 成功不能再次替换")
            controller.dismiss()
        }
    }

    func testRetryShortcutIsFrozenDuringReplacementAndRestoredAfterCompletion() async throws {
        let access = ClipboardLoanAccess()
        var pending: CheckedContinuation<Result<ReplacementOutcome, ReplacementFailure>, Never>?
        let module = PanelReplacementModule(access: access) { _, _ in
            await withCheckedContinuation { pending = $0 }
        }
        port = LifecycleStubPort(behavior: .deltas(["translation"]))
        controller = TranslationPanelController(makeSession: { [unowned self] in self.makeSession() }, replacementModule: module)
        controller.show(captured: .init(text: "original text", method: .forced), action: .translate)
        controller.togglePin()
        await waitUntil { self.session.phase?.content == .done }
        controller.replaceOriginal()
        await waitUntil { pending != nil }
        let frame = try XCTUnwrap(controller.panelFrame)
        NSApp.activate(ignoringOtherApps: true)
        controller.handleLocalMouseDown(at: NSPoint(x: frame.midX, y: frame.midY))
        await waitUntil { self.controller.panelIsKeyWindow }
        let resultID = session.phase?.resultID
        let retry = PanelKeyRouting.Key(keyCode: 15, commandOnly: true)
        XCTAssertTrue(controller.handleKey(retry))
        XCTAssertEqual(session.phase?.resultID, resultID, "替换中 ⌘R 不重发")
        XCTAssertEqual(port.calls, 1)
        pending?.resume(returning: .success(.verified))
        pending = nil
        await waitUntil { !access.isOccupied }
        XCTAssertTrue(controller.handleKey(retry))
        XCTAssertNotEqual(session.phase?.resultID, resultID)
        await waitUntil { self.port.calls == 2 }
    }

    func testViewExecutionAndKeyboardShareModuleAndOldPanelCallbacksExpire() async throws {
        showPanel(text: "A", behavior: .deltas(["translation"]))
        await waitUntil { self.session.phase?.content == .done }
        let old = try XCTUnwrap(controller.execution)
        XCTAssertTrue(old.execute(.changeAction(.explain)), "视图交入的类型化意图走执行 interface")
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertTrue(controller.execution === old, "同面板重发沿用执行 module")
        XCTAssertEqual(session.phase?.action, .explain)

        controller.show(captured: .init(text: "B", method: .forced), action: .translate)
        await waitUntil { self.session.phase?.content == .done }
        let current = try XCTUnwrap(controller.execution)
        XCTAssertFalse(current === old)
        let resultID = session.phase?.resultID
        XCTAssertFalse(old.execute(.resend))
        XCTAssertFalse(old.execute(.replaceOriginal))
        XCTAssertEqual(session.phase?.resultID, resultID)

        let frame = try XCTUnwrap(controller.panelFrame)
        NSApp.activate(ignoringOtherApps: true)
        controller.handleLocalMouseDown(at: NSPoint(x: frame.midX, y: frame.midY))
        await waitUntil { self.controller.panelIsKeyWindow }
        XCTAssertTrue(controller.handleKey(.init(keyCode: 15, commandOnly: true)))
        XCTAssertTrue(controller.execution === current, "键盘不另建执行 module")
        XCTAssertNotEqual(session.phase?.resultID, resultID)
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.original, "B")
        controller.dismiss()
        XCTAssertNil(controller.execution)
        XCTAssertFalse(current.execute(.resend))
    }

    /// 回归 #65：原生 Menu 会抽取标签，标签内部的 onHover 不会注册鼠标跟踪区域。
    /// 用生产顶部菜单做原生宿主检查，不能只在普通 SwiftUI 标签上验证反馈。
    func testMoreMenuRegistersHoverAndKeepsFullIconTarget() async throws {
        let host = NSHostingView(rootView: PanelMoreMenu { Button("测试菜单项") {} })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 60),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        func trackingCount(_ view: NSView) -> Int {
            view.trackingAreas.count + view.subviews.reduce(0) { $0 + trackingCount($1) }
        }
        XCTAssertGreaterThan(trackingCount(host), 0, "更多菜单必须实际注册 hover 接收区域")
        XCTAssertEqual(host.fittingSize.width, 28, accuracy: 0.5)
        XCTAssertEqual(host.fittingSize.height, 28, accuracy: 0.5)
    }

    func testSelectionMenusRegisterHoverForActionProviderAndBothLanguages() async throws {
        for (appearance, title) in [(PanelMenuAppearance.text, "通俗解释"), (.inline, "通俗解释"),
                                    (.inline, "英语")] {
            let host = NSHostingView(rootView: PanelSelectionMenu(appearance: appearance) {
                Button("测试菜单项") {}
            } label: { Text(title).lineLimit(1) })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 60),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            func trackingCount(_ view: NSView) -> Int {
                view.trackingAreas.count + view.subviews.reduce(0) { $0 + trackingCount($1) }
            }
            XCTAssertGreaterThan(trackingCount(host), 0, "\(title)必须实际注册悬停接收区域")
            XCTAssertGreaterThanOrEqual(host.fittingSize.height, 28, "反馈高度不能缩回原生文字的固有高度")
        }
    }

    func testFailedResultRemainsVisibleAndRetryShortcutResubmits() async throws {
        showPanel(behavior: .fail("网络连接失败，请检查连接或稍后重试"))
        await waitUntil { self.session.phase?.content == .failed("网络连接失败，请检查连接或稍后重试") }
        try await Task.sleep(for: .milliseconds(150))
        try attachPanelSnapshot("翻译-失败")
        let frame = try XCTUnwrap(controller.panelFrame)
        NSApp.activate(ignoringOtherApps: true)
        controller.handleLocalMouseDown(at: NSPoint(x: frame.midX, y: frame.midY))
        await waitUntil { self.controller.panelIsKeyWindow }
        XCTAssertTrue(controller.handleKey(.init(keyCode: 15, commandOnly: true)))
        await waitUntil { self.port.calls == 2 }
        XCTAssertNotNil(controller.panelFrame, "重试沿用同一面板")
    }

    func testPinnedInPlaceReplaceReusesPanelShellWithoutDoubleWindowGhosting() async throws {
        await waitUntil { self.visibleFloatingPanels().isEmpty }
        port = LifecycleStubPort(behavior: .deltas(["译文内容"]))
        controller = TranslationPanelController(
            makeSession: { [unowned self] in self.makeSession() },
            reduceMotion: { false }
        )
        let firstSelection = NSRect(x: 420, y: 480, width: 90, height: 18)
        controller.show(
            captured: CapturedText(text: "first source", method: .accessibility, frame: firstSelection),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        controller.togglePin()
        controller.applyUserResize(toWidth: 600)

        let originalWindowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let originalWindow = try XCTUnwrap(NSApp.window(withWindowNumber: originalWindowNumber))
        let originalHosts = originalWindow.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> } ?? []
        XCTAssertEqual(originalHosts.count, 1)
        let originalHost = try XCTUnwrap(originalHosts.first)
        let originalSession = originalHost.rootView.session
        let originalSizing = try XCTUnwrap(controller.sizingModuleForTesting)
        let originalExecution = try XCTUnwrap(controller.execution)
        let pinnedFrame = try XCTUnwrap(controller.panelFrame)
        XCTAssertEqual(visibleFloatingPanels().map(\.windowNumber), [originalWindowNumber])

        let distantSelection = NSRect(x: 90, y: 560, width: 90, height: 18)
        controller.show(
            captured: CapturedText(text: "second source", method: .accessibility, frame: distantSelection),
            action: .translate
        )

        XCTAssertEqual(controller.panelWindowNumber, originalWindowNumber, "Pinned replace reuses the same NonActivatingPanel")
        XCTAssertEqual(visibleFloatingPanels().map(\.windowNumber), [originalWindowNumber], "Only one visible NonActivatingPanel exists during pinned replace")
        let replacedWindow = try XCTUnwrap(NSApp.window(withWindowNumber: originalWindowNumber))
        let replacedHosts = replacedWindow.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> } ?? []
        XCTAssertEqual(replacedHosts.count, 1, "Exactly one NSHostingView stays mounted immediately after replace")
        let replacedHost = try XCTUnwrap(replacedHosts.first)
        XCTAssertNotIdentical(replacedHost, originalHost, "Pinned replace mounts a fresh NSHostingView")
        XCTAssertNotIdentical(replacedHost.rootView.session, originalSession, "Pinned replace creates a fresh TranslationSession")
        XCTAssertNotIdentical(controller.sizingModuleForTesting, originalSizing, "Pinned replace creates a fresh PanelSizingModule")
        XCTAssertEqual(controller.sizingModuleForTesting?.mode, .auto)
        XCTAssertNil(originalSession.phase, "Prior session stops synchronously on replace")
        XCTAssertFalse(originalExecution.execute(.resend), "Prior execution module invalidates on replace")
        XCTAssertTrue(controller.isPinned)
        XCTAssertEqual(replacedWindow.level, .floating)

        let replacedFrame = try XCTUnwrap(controller.panelFrame)
        XCTAssertEqual(replacedFrame.minX, pinnedFrame.minX, accuracy: 0.5)
        XCTAssertEqual(replacedFrame.maxY, pinnedFrame.maxY, accuracy: 0.5)
        XCTAssertEqual(replacedFrame.width, pinnedFrame.width, accuracy: 0.5, "钉住面板在位替换应保留用户调整后的宽度")

        await waitUntil { self.session.phase?.content == .done }
        await waitUntil { (replacedWindow.contentView?.subviews.count ?? 0) == 1 }
        XCTAssertEqual(replacedWindow.contentView?.subviews.count, 1, "Crossfade snapshot overlay cleans up after animation completes")

        controller.dismiss()
        controller.show(
            captured: CapturedText(text: "fresh after dismiss", method: .accessibility, frame: firstSelection),
            action: .translate
        )
        XCTAssertEqual(try XCTUnwrap(controller.panelFrame).width, PanelSizing.initialWidth, accuracy: 0.5, "显式关闭后重开恢复默认宽度")
    }

    private func attachPanelSnapshot(_ name: String) throws {
        let panel = try XCTUnwrap(NSApp.windows.first {
            $0 is NonActivatingPanel && $0.isVisible && $0.frame == controller.panelFrame
        })
        let view = try XCTUnwrap(panel.contentView)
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
}

/// 两条可控的外部服务流：只按请求原文分发，增量与失败由测试驱动。
private struct LifecycleControlledPort: TranslationPort {
    let old: LLMStream
    let current: LLMStream

    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        text == "old source" ? old : current
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream { old }
}

/// 生命周期测试的端口替身：脚本化产出（增量/失败）或挂起（确定性保持流式态）。
final class LifecycleStubPort: TranslationPort, @unchecked Sendable {
    enum Behavior: Sendable {
        case deltas([String])
        case fail(String)
        /// 永不产出增量：保持流式态，只能被取消。
        case hang
    }

    private let behavior: Behavior
    private let lock = NSLock()
    private var streamCalls = 0
    private var hangTerminated = false

    init(behavior: Behavior) {
        self.behavior = behavior
    }

    /// `stream(text:…)` 被会话调用的次数：测试等到 1 再触发外部点击，
    /// 保证流已建立（取消未启动的 Task 不会终止流）。
    var calls: Int {
        lock.lock(); defer { lock.unlock() }
        return streamCalls
    }

    var hangCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return hangTerminated
    }

    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        lock.lock()
        streamCalls += 1
        lock.unlock()
        return LLMStream { continuation in
            switch behavior {
            case .deltas(let parts):
                Task { @MainActor in
                    for part in parts { continuation.yield(.text(part)) }
                    continuation.finish()
                }
            case .fail(let message):
                Task { @MainActor in
                    continuation.finish(throwing: LLMError(.network(message)))
                }
            case .hang:
                continuation.onTermination = { [weak self] _ in
                    self?.recordHangTermination()
                }
            }
        }
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        try stream(text: "", action: .translate, settings: settings)
    }

    private func recordHangTermination() {
        lock.lock(); defer { lock.unlock() }
        hangTerminated = true
    }
}

private final class ScreenshotImageOwner: @unchecked Sendable {}
