import AppKit
import XCTest
@testable import Glance

/// 真实多屏覆盖层、悬停选窗、放大镜/空格平移与锁定坐标边框集成验证。
@MainActor
final class ScreenshotCoordinatorIntegrationTests: ScreenshotCoordinatorTestCase {
    /// 注入两屏冻结图，真覆盖层从 B 屏反向拖选 → 真呈现器/面板会话与同图重试。
    /// 这是自动化的双窗口证据，不能冒充真实双屏硬件验收。
    func testRealMultiDisplayOverlayRoutesSelectedScreenAndCancellationToPanelEntry() async throws {
        await requireSoleGlanceInstance()
        let triggerPoint = CGPoint(x: 200, y: 200)
        let display = CaptureDisplay(id: 1,
            frame: CGRect(x: triggerPoint.x - 100, y: triggerPoint.y - 100, width: 400, height: 300), scale: 1)
        let other = CaptureDisplay(id: 2,
            frame: CGRect(x: triggerPoint.x + 400, y: triggerPoint.y - 100, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let region = RegionSelectWindowController(mouseLocation: { triggerPoint })
        let service = ScreenshotTranslationProbe()
        var detectionCalls = 0
        var session: TranslationSession?
        var presentedFrames: [CGRect?] = []
        var retainedViews: [RegionSelectOverlayView] = []
        let panel = TranslationPanelController(makeSession: {
            let next = TranslationSession(
                service: service,
                settings: { LLMSettings(screenshotTranslationMode: .vision) },
                recognizeImageText: { _ in detectionCalls += 1; return .empty }
            )
            session = next
            return next
        })
        defer { region.cancelSelection(); panel.dismiss() }
        let presenter = CapturePresenter(translationPanel: panel)
        let coordinator = ScreenshotCoordinator(capture: capture, regionSelect: region,
            displays: { [unowned self] in self.layout },
            presentImage: {
                presentedFrames.append($1)
                presenter.present(image: $0, selectionFrame: $1)
            },
            presentOutcome: { [unowned self] in self.outcomes.append($0) })
        for (index, action) in ["confirm", "esc", "right", "small"].enumerated() {
            let first = frozen(display, color: .red)
            let second = frozen(other, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1))
            let firstPixels = WeakBox(first.image)
            let secondPixels = WeakBox(second.image)
            let firstCall = index * 2 + 1
            await begin(coordinator, call: firstCall)
            capture.finish(call: firstCall, with: first)
            await waitUntil { self.capture.calls.count == firstCall + 1 }
            XCTAssertFalse(NSApp.windows.contains { $0.contentView is RegionSelectOverlayView }, "B 准备前不能展示 A 覆盖层")
            capture.finish(call: firstCall + 1, with: second)
            await waitUntil { NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.count == 2 }
            let overlays = NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
            let firstOverlay = try XCTUnwrap(overlays.first { $0.frame == display.frame })
            let secondOverlay = try XCTUnwrap(overlays.first { $0.frame == other.frame })
            let firstView = try XCTUnwrap(firstOverlay.contentView as? RegionSelectOverlayView)
            let secondView = try XCTUnwrap(secondOverlay.contentView as? RegionSelectOverlayView)
            retainedViews.append(contentsOf: [firstView, secondView])
            for (view, blue) in [(firstView, false), (secondView, true)] {
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let color = try XCTUnwrap(bitmap.colorAt(x: 5, y: 5)?.usingColorSpace(.deviceRGB))
                if blue {
                    XCTAssertGreaterThan(color.blueComponent - color.redComponent, 0.5, "B 覆盖层显示自己的蓝色底图")
                } else {
                    XCTAssertGreaterThan(color.redComponent - color.blueComponent, 0.5, "A 覆盖层显示自己的红色底图")
                }
            }
            if action == "esc" {
                // Esc 在未选中的 A 覆盖窗口同样取消全部屏幕。
                firstView.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: firstOverlay.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
            } else if action == "right" {
                secondView.rightMouseDown(with: try makeMouseEvent(.rightMouseDown, at: CGPoint(x: 50, y: 50), in: secondOverlay))
            } else {
                if action == "confirm" { capture.nextColor = .green }
                NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 200, y: 100), in: secondOverlay))
                secondView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 200, y: 100), in: secondOverlay))
                let end = action == "small" ? CGPoint(x: 198, y: 98) : CGPoint(x: 50, y: 30)
                secondView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: end, in: secondOverlay))
                secondView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: end, in: secondOverlay))
            }
            await waitUntil { first.image == nil && second.image == nil }
            await waitUntil { firstPixels.value == nil && secondPixels.value == nil }
            XCTAssertNil(firstPixels.value, "保留 A 旧 view 也不能持有未选中底图")
            XCTAssertNil(secondPixels.value, "保留 B 旧 view 也不能持有选中底图")
            for overlay in overlays {
                XCTAssertFalse(overlay.isVisible)
                XCTAssertNil(overlay.contentView)
            }
            if action == "confirm" {
                await waitUntil { session?.phase?.content == .done }
                XCTAssertEqual(presentedFrames, [CGRect(x: triggerPoint.x + 450, y: triggerPoint.y - 70, width: 150, height: 70)])
                XCTAssertEqual(session?.phase?.origin, .screenshot)
                let independent = try XCTUnwrap(session?.phase?.image)
                XCTAssertEqual(independent.pixelSize, CGSize(width: 300, height: 140))
                try assertColor(independent, red: 0, blue: 1)
                let encoded = independent.pngData
                XCTAssertEqual(session?.phase?.translation, "frozen translation")
                session?.resend()
                await waitUntil { service.calls == 2 && session?.phase?.content == .done }
                XCTAssertEqual(service.images.map(\.pngData), [encoded, encoded], "两屏释放后仍使用同一独立选区图重试")
                XCTAssertEqual(capture.calls, [display, other], "确认和重试不能再截图变化后的源画面")
                panel.dismiss()
                XCTAssertTrue(independent.pngData.isEmpty, "显式关闭清掉会话及保留相位的图片所有者")
                capture.nextColor = nil
            } else {
                XCTAssertNil(panel.panelFrame)
            }
            XCTAssertEqual(service.calls, 2, "取消不翻译")
            XCTAssertEqual(detectionCalls, 0, "取消不识字；固定目标图片翻译沿用既有行为")
        }
        XCTAssertEqual(retainedViews.count, 8)
        XCTAssertEqual(capture.calls, [display, other, display, other, display, other, display, other])
        XCTAssertEqual(capture.pendingCount, 0)
        XCTAssertTrue(outcomes.isEmpty)
    }

    func testHoverClickWindowCandidateOnSecondDisplayCropsFrozenImageAndIgnoresPostFreezeWindowMove() async throws {
        await requireSoleGlanceInstance()
        let triggerPoint = CGPoint(x: 200, y: 200)
        let displayA = CaptureDisplay(
            id: 1,
            frame: CGRect(x: triggerPoint.x - 100, y: triggerPoint.y - 100, width: 400, height: 300),
            scale: 1
        )
        let displayB = CaptureDisplay(
            id: 2,
            frame: CGRect(x: triggerPoint.x + 400, y: triggerPoint.y - 100, width: 300, height: 200),
            scale: 2
        )
        layout = [displayA, displayB]

        // 模拟准备阶段从 Quartz 窗口列表按每屏快照候选；准备完成后源窗口位置改变不影响已冻结候选。
        let primaryHeight = displayA.frame.maxY
        var liveWindowInfo: [[String: Any]] = [
            // Glance 自身窗口
            [
                kCGWindowOwnerPID as String: ProcessInfo.processInfo.processIdentifier,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowBounds as String: [
                    "X": displayB.frame.minX,
                    "Y": primaryHeight - displayB.frame.maxY,
                    "Width": displayB.frame.width,
                    "Height": displayB.frame.height,
                ],
            ],
            // B 屏等屏背景窗口（虽在前面也应后置）
            [
                kCGWindowOwnerPID as String: pid_t(401),
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowBounds as String: [
                    "X": displayB.frame.minX,
                    "Y": primaryHeight - displayB.frame.maxY,
                    "Width": displayB.frame.width,
                    "Height": displayB.frame.height,
                ],
            ],
            // A 屏普通窗口
            [
                kCGWindowOwnerPID as String: pid_t(402),
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowBounds as String: [
                    "X": displayA.frame.minX + 20,
                    "Y": primaryHeight - (displayA.frame.minY + 140),
                    "Width": CGFloat(150),
                    "Height": CGFloat(100),
                ],
            ],
            // 跨 A/B 边界进入 B 屏的窗口：与 B 交集为 (displayB.minX, displayB.minY + 30, 120, 80)
            [
                kCGWindowOwnerPID as String: pid_t(403),
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowBounds as String: [
                    "X": displayB.frame.minX - 60,
                    "Y": primaryHeight - (displayB.frame.minY + 110),
                    "Width": CGFloat(180),
                    "Height": CGFloat(80),
                ],
            ],
        ]

        let candidatesA = ScreenCaptureKitCapturer.snapshotCandidates(
            for: displayA,
            in: layout,
            windowInfo: liveWindowInfo
        )
        let candidatesB = ScreenCaptureKitCapturer.snapshotCandidates(
            for: displayB,
            in: layout,
            windowInfo: liveWindowInfo
        )

        let region = RegionSelectWindowController(mouseLocation: { triggerPoint })
        let service = ScreenshotTranslationProbe()
        var session: TranslationSession?
        var presentedFrames: [CGRect?] = []
        let panel = TranslationPanelController(makeSession: {
            let next = TranslationSession(
                service: service,
                settings: { LLMSettings() },
                recognizeImageText: { _ in .text("window text") }
            )
            session = next
            return next
        })
        defer { region.cancelSelection(); panel.dismiss() }
        let presenter = CapturePresenter(translationPanel: panel)
        let coordinator = ScreenshotCoordinator(
            capture: capture,
            regionSelect: region,
            displays: { [unowned self] in self.layout },
            presentImage: {
                presentedFrames.append($1)
                presenter.present(image: $0, selectionFrame: $1)
            },
            presentOutcome: { [unowned self] in self.outcomes.append($0) }
        )

        let first = FrozenScreen(
            display: displayA,
            image: frozen(displayA, color: .red).image!,
            windowCandidates: candidatesA
        )
        let second = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!,
            windowCandidates: candidatesB
        )
        let firstPixels = WeakBox(first.image)
        let secondPixels = WeakBox(second.image)

        await begin(coordinator, call: 1)
        capture.finish(call: 1, with: first)
        await waitUntil { self.capture.calls.count == 2 }
        capture.finish(call: 2, with: second)
        await waitUntil { NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.count == 2 }

        // 冻结完成后源窗口已移走、源画面已变绿；已打开的覆盖层必须保持冻结时的候选与底图
        liveWindowInfo.removeAll()
        capture.nextColor = .green

        let overlays = NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
        let overlayA = try XCTUnwrap(overlays.first { $0.frame == displayA.frame })
        let overlayB = try XCTUnwrap(overlays.first { $0.frame == displayB.frame })
        let viewA = try XCTUnwrap(overlayA.contentView as? RegionSelectOverlayView)
        let viewB = try XCTUnwrap(overlayB.contentView as? RegionSelectOverlayView)

        // 先在 A 屏悬停命中 A 屏候选
        NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 60, y: 80), in: overlayA))
        XCTAssertEqual(viewA.highlightedRect, CGRect(x: 20, y: 40, width: 150, height: 100))
        XCTAssertNil(viewB.highlightedRect)

        // 选择开始前移到 B 屏跨屏窗口上：A 屏高亮清空，B 屏高亮交集区域
        NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 50, y: 60), in: overlayB))
        XCTAssertNil(viewA.highlightedRect)
        XCTAssertEqual(viewB.highlightedRect, CGRect(x: 0, y: 30, width: 120, height: 80))

        // 在 B 屏点击确认该候选窗口
        viewB.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 50, y: 60), in: overlayB))
        viewB.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: CGPoint(x: 50, y: 60), in: overlayB))

        await waitUntil { session?.phase?.content == .done }
        await waitUntil { first.image == nil && second.image == nil }
        await waitUntil { firstPixels.value == nil && secondPixels.value == nil }

        let expectedGlobalRect = CGRect(
            x: displayB.frame.minX,
            y: displayB.frame.minY + 30,
            width: 120,
            height: 80
        )
        XCTAssertEqual(presentedFrames, [expectedGlobalRect], "点击选窗的输出矩形与面板定位一致")
        let cropped = try XCTUnwrap(session?.phase?.image)
        XCTAssertEqual(cropped.pixelSize, CGSize(width: 240, height: 160), "按 B 屏 2× 底图裁取交集尺寸")
        try assertColor(cropped, red: 0, blue: 1)
        XCTAssertEqual(capture.calls, [displayA, displayB], "点击选窗确认不得再次捕获")
        XCTAssertNil(firstPixels.value)
        XCTAssertNil(secondPixels.value)
        XCTAssertTrue(outcomes.isEmpty)
        panel.dismiss()
        capture.nextColor = nil

        // 第二轮：在 B 屏按下开始选择后跨屏拖入 A 屏，所属屏保持为 B，不切回 A 底图，收束在 B 左边缘并清全部底图
        let nextA = FrozenScreen(
            display: displayA,
            image: frozen(displayA, color: .red).image!,
            windowCandidates: candidatesA
        )
        let nextB = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!,
            windowCandidates: candidatesB
        )
        let nextAPixels = WeakBox(nextA.image)
        let nextBPixels = WeakBox(nextB.image)
        await begin(coordinator, call: 3)
        capture.finish(call: 3, with: nextA)
        await waitUntil { self.capture.calls.count == 4 }
        capture.finish(call: 4, with: nextB)
        await waitUntil { NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.count == 2 }
        capture.nextColor = .green

        let nextOverlays = NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
        let nextOverlayA = try XCTUnwrap(nextOverlays.first { $0.frame == displayA.frame })
        let nextOverlayB = try XCTUnwrap(nextOverlays.first { $0.frame == displayB.frame })
        let nextViewB = try XCTUnwrap(nextOverlayB.contentView as? RegionSelectOverlayView)

        NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 80, y: 90), in: nextOverlayB))
        nextViewB.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 80, y: 90), in: nextOverlayB))
        // 按下绑定 B 后，即使拖动事件落在 A 覆盖窗上，也必须保持 B 为唯一所属屏并收束到 B 的左边缘
        NSApp.sendEvent(try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 100, y: 150), in: nextOverlayA))
        NSApp.sendEvent(try makeMouseEvent(.leftMouseUp, at: CGPoint(x: 100, y: 150), in: nextOverlayA))

        await waitUntil { self.capture.calls.count == 4 && nextA.image == nil && nextB.image == nil }
        await waitUntil { nextAPixels.value == nil && nextBPixels.value == nil }
        await waitUntil { presentedFrames.count == 2 && session?.phase?.content == .done }

        let clampedOnB = CGRect(
            x: displayB.frame.minX,
            y: displayB.frame.minY + 90,
            width: 80,
            height: 60
        )
        XCTAssertEqual(presentedFrames.last, clampedOnB)
        let secondCropped = try XCTUnwrap(session?.phase?.image)
        XCTAssertEqual(secondCropped.pixelSize, CGSize(width: 160, height: 120))
        try assertColor(secondCropped, red: 0, blue: 1)
        XCTAssertEqual(capture.calls, [displayA, displayB, displayA, displayB])
        XCTAssertNil(nextAPixels.value)
        XCTAssertNil(nextBPixels.value)
        XCTAssertTrue(outcomes.isEmpty)
    }

    func testTriggerOnFirstDisplayThenFreeformMagnifierAndSpacebarPanOnSecondDisplayCropsFrozenImageAndReleasesAllChains() async throws {
        await requireSoleGlanceInstance()
        let triggerPoint = CGPoint(x: 200, y: 200)
        let displayA = CaptureDisplay(
            id: 1,
            frame: CGRect(x: triggerPoint.x - 100, y: triggerPoint.y - 100, width: 400, height: 300),
            scale: 1
        )
        // B 屏使用负坐标与 2× Retina 缩放，且与 A 屏不重叠
        let displayB = CaptureDisplay(
            id: 2,
            frame: CGRect(x: -600, y: -300, width: 320, height: 240),
            scale: 2
        )
        layout = [displayA, displayB]

        let candidatesB = [
            WindowCandidate(
                frame: CGRect(x: displayB.frame.minX + 40, y: displayB.frame.minY + 40, width: 200, height: 150),
                ownerPID: 501
            )
        ]

        let region = RegionSelectWindowController(mouseLocation: { triggerPoint })
        let service = ScreenshotTranslationProbe()
        var session: TranslationSession?
        var presentedFrames: [CGRect?] = []
        var retainedViews: [RegionSelectOverlayView] = []
        let panel = TranslationPanelController(makeSession: {
            let next = TranslationSession(
                service: service,
                settings: { LLMSettings() },
                recognizeImageText: { _ in .text("freeform text") }
            )
            session = next
            return next
        })
        defer { region.cancelSelection(); panel.dismiss() }
        let presenter = CapturePresenter(translationPanel: panel)
        let coordinator = ScreenshotCoordinator(
            capture: capture,
            regionSelect: region,
            displays: { [unowned self] in self.layout },
            presentImage: {
                presentedFrames.append($1)
                presenter.present(image: $0, selectionFrame: $1)
            },
            presentOutcome: { [unowned self] in self.outcomes.append($0) }
        )

        let first = FrozenScreen(display: displayA, image: frozen(displayA, color: .red).image!)
        let second = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!,
            windowCandidates: candidatesB
        )
        let firstPixels = WeakBox(first.image)
        let secondPixels = WeakBox(second.image)

        await begin(coordinator, call: 1)
        capture.finish(call: 1, with: first)
        await waitUntil { self.capture.calls.count == 2 }
        capture.finish(call: 2, with: second)
        await waitUntil { NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.count == 2 }
        capture.nextColor = .green

        let overlays = NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
        let overlayA = try XCTUnwrap(overlays.first { $0.frame == displayA.frame })
        let overlayB = try XCTUnwrap(overlays.first { $0.frame == displayB.frame })
        let viewA = try XCTUnwrap(overlayA.contentView as? RegionSelectOverlayView)
        let viewB = try XCTUnwrap(overlayB.contentView as? RegionSelectOverlayView)
        retainedViews.append(contentsOf: [viewA, viewB])

        func makeSpaceEvent(_ type: NSEvent.EventType, in window: NSWindow) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: " ", charactersIgnoringModifiers: " ",
                isARepeat: false, keyCode: 49
            ))
        }

        // 选择前先在 A 屏移动，再移到 B 屏：旧屏放大镜与高亮清空，B 屏显示放大镜与窗口候选高亮
        NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 80, y: 80), in: overlayA))
        XCTAssertNotNil(viewA.magnifierRect)
        XCTAssertNil(viewB.magnifierRect)

        NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 180, y: 150), in: overlayB))
        XCTAssertNil(viewA.magnifierRect)
        XCTAssertNotNil(viewB.magnifierRect)
        XCTAssertEqual(viewB.highlightedRect, CGRect(x: 40, y: 40, width: 200, height: 150))

        // 在 B 屏按下并反向拖选至 (80, 70) 进入自由选区 (80, 70, 100, 80)
        viewB.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 180, y: 150), in: overlayB))
        viewB.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 80, y: 70), in: overlayB))
        XCTAssertEqual(viewB.highlightedRect, CGRect(x: 80, y: 70, width: 100, height: 80))

        // 按住空格跨屏越界拖到 A 屏覆盖窗：整框收束在 B 屏右上角 (220, 160, 100, 80)，宽高不变，放大镜仍限 B 屏且避让边缘
        NSApp.sendEvent(try makeSpaceEvent(.keyDown, in: overlayB))
        NSApp.sendEvent(try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 200, y: 250), in: overlayA))
        XCTAssertEqual(viewB.highlightedRect, CGRect(x: 220, y: 160, width: 100, height: 80))
        XCTAssertNil(viewA.magnifierRect)
        XCTAssertEqual(viewB.magnifierRect, CGRect(x: 188, y: 108, width: 112, height: 112))

        // 仍按住空格移回 B 屏内 (120, 100)（相对平移起点 (80, 70) 位移 +40, +30）：选区平移到 (120, 100, 100, 80)
        viewB.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 120, y: 100), in: overlayB))
        XCTAssertEqual(viewB.highlightedRect, CGRect(x: 120, y: 100, width: 100, height: 80))

        // 松开空格后从已移动锚点 (220, 180) 反向拖至 (290, 230) 继续调整并松开确认
        NSApp.sendEvent(try makeSpaceEvent(.keyUp, in: overlayB))
        viewB.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 290, y: 230), in: overlayB))
        XCTAssertEqual(viewB.highlightedRect, CGRect(x: 220, y: 180, width: 70, height: 50))
        viewB.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: CGPoint(x: 290, y: 230), in: overlayB))

        await waitUntil { session?.phase?.content == .done }
        await waitUntil { first.image == nil && second.image == nil }
        await waitUntil { firstPixels.value == nil && secondPixels.value == nil }

        let expectedGlobalRect = CGRect(
            x: displayB.frame.minX + 220,
            y: displayB.frame.minY + 180,
            width: 70,
            height: 50
        )
        XCTAssertEqual(presentedFrames, [expectedGlobalRect])
        let cropped = try XCTUnwrap(session?.phase?.image)
        XCTAssertEqual(cropped.pixelSize, CGSize(width: 140, height: 100), "按 B 屏 2× 原生像素裁取平移与调整后的选区")
        try assertColor(cropped, red: 0, blue: 1)
        XCTAssertEqual(capture.calls, [displayA, displayB], "确认不重新截图")
        XCTAssertNil(firstPixels.value, "保留旧视图也不能持有未选屏底图")
        XCTAssertNil(secondPixels.value, "保留旧视图也不能持有选中屏底图或放大镜缓存")
        XCTAssertTrue(retainedViews.allSatisfy { $0.magnifierRect == nil && $0.highlightedRect == nil })
        XCTAssertTrue(outcomes.isEmpty)
        panel.dismiss()
        XCTAssertTrue(cropped.pngData.isEmpty)
        capture.nextColor = nil

        // 第二轮：在按住空格平移与显示放大镜期间发生显示器变更，立即结束辅助操作并清理全部屏幕底图与放大镜持有链
        let secondRoundA = FrozenScreen(display: displayA, image: frozen(displayA, color: .red).image!)
        let secondRoundB = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!,
            windowCandidates: candidatesB
        )
        let secondRoundAPixels = WeakBox(secondRoundA.image)
        let secondRoundBPixels = WeakBox(secondRoundB.image)
        await begin(coordinator, call: 3)
        capture.finish(call: 3, with: secondRoundA)
        await waitUntil { self.capture.calls.count == 4 }
        capture.finish(call: 4, with: secondRoundB)
        await waitUntil { NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.count == 2 }

        let nextOverlays = NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
        let nextOverlayB = try XCTUnwrap(nextOverlays.first { $0.frame == displayB.frame })
        let nextViews = try nextOverlays.map { try XCTUnwrap($0.contentView as? RegionSelectOverlayView) }
        let nextViewB = try XCTUnwrap(nextOverlayB.contentView as? RegionSelectOverlayView)
        retainedViews.append(contentsOf: nextViews)

        nextViewB.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 180, y: 150), in: nextOverlayB))
        nextViewB.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 80, y: 70), in: nextOverlayB))
        NSApp.sendEvent(try makeSpaceEvent(.keyDown, in: nextOverlayB))
        nextViewB.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 100, y: 90), in: nextOverlayB))
        XCTAssertNotNil(nextViewB.magnifierRect)
        XCTAssertEqual(nextViewB.highlightedRect, CGRect(x: 100, y: 90, width: 100, height: 80))

        layout = [displayA]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        await waitUntil { secondRoundA.image == nil && secondRoundB.image == nil }
        await waitUntil { secondRoundAPixels.value == nil && secondRoundBPixels.value == nil }
        XCTAssertNil(secondRoundAPixels.value)
        XCTAssertNil(secondRoundBPixels.value)
        XCTAssertTrue(retainedViews.allSatisfy { $0.magnifierRect == nil && $0.highlightedRect == nil })
        XCTAssertEqual(presentedFrames.count, 1, "辅助操作期间被显示器变更中断不得呈现新结果")
        XCTAssertEqual(outcomes, [.failed(.screenCaptureFailed("显示器已变更，请重新截图"))])
    }

    func testRepeatedLockedBorderTeardown() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        defer { controller.hideLockedRegion() }
        for _ in 0..<20 {
            controller.showLockedRegion(rect, on: display, onMove: { _ in }, onClose: { })
            let window = try XCTUnwrap(controller.lockedBorderWindow)
            let view = try XCTUnwrap(window.contentView as? RegionLockBorderView)
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
            controller.hideLockedRegion()
            XCTAssertNil(controller.lockedBorderWindow)
            XCTAssertNil(view.onMove)
            XCTAssertNil(view.onClose)
        }
    }

    func testLockRegionFromHoverOrFreeformThenMoveBorderRecaptureLatestCancelInFlightOnUnlockAndHandlePermissionAndDisplayChanges() async throws {
        await requireSoleGlanceInstance()
        let triggerPoint = CGPoint(x: 200, y: 200)
        let displayAOrigin = CGPoint(x: triggerPoint.x - 100, y: triggerPoint.y - 100)
        let displayA = CaptureDisplay(id: 31, frame: CGRect(origin: displayAOrigin, size: CGSize(width: 400, height: 300)), scale: 1)
        let displayBOrigin = CGPoint(x: displayA.frame.minX - 600, y: displayA.frame.minY + 50)
        let displayB = CaptureDisplay(id: 32, frame: CGRect(origin: displayBOrigin, size: CGSize(width: 500, height: 400)), scale: 2)
        XCTAssertTrue(displayA.frame.contains(triggerPoint))
        layout = [displayA, displayB]

        let regionSelect = RegionSelectWindowController(mouseLocation: { triggerPoint })
        let translationProbe = ScreenshotTranslationProbe()
        var detectCalls = 0
        var session: TranslationSession?
        let panel = TranslationPanelController(makeSession: {
            let created = TranslationSession(
                service: translationProbe,
                settings: { LLMSettings() },
                recognizeImageText: { _ in
                    detectCalls += 1
                    return .text("locked text")
                }
            )
            session = created
            return created
        })
        defer {
            regionSelect.cancelSelection()
            regionSelect.hideLockedRegion()
            panel.dismiss()
        }
        let presenter = CapturePresenter(translationPanel: panel)

        var presentedFrames: [CGRect?] = []
        let coordinator = ScreenshotCoordinator(
            capture: capture,
            regionSelect: regionSelect,
            isEnabled: { [unowned self] in self.enabled },
            displays: { [unowned self] in self.layout },
            presentImage: { image, frame in
                presentedFrames.append(frame)
                presenter.present(image: image, selectionFrame: frame)
            },
            presentOutcome: { [unowned self] in self.outcomes.append($0) }
        )

        func makeDKeyEvent(in window: NSWindow) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: "d", charactersIgnoringModifiers: "d",
                isARepeat: false, keyCode: 2
            ))
        }

        // 1. A 屏触发，移至 B 屏悬停跨屏窗口按 D 锁定：不翻译、不识字，释放 A/B 全部冻结底图，显示 B 屏可移动锁定边框
        let initialCandidatesB = [
            WindowCandidate(
                frame: CGRect(x: displayB.frame.minX - 100, y: displayB.frame.minY + 50, width: 350, height: 200),
                ownerPID: 501
            )
        ]
        let freezeA = FrozenScreen(display: displayA, image: frozen(displayA, color: .red).image!)
        let freezeB = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!,
            windowCandidates: initialCandidatesB
        )
        let freezeAPixels = WeakBox(freezeA.image)
        let freezeBPixels = WeakBox(freezeB.image)

        await begin(coordinator, call: 1)
        capture.finish(call: 1, with: freezeA)
        await waitUntil { self.capture.calls.count == 2 }
        capture.finish(call: 2, with: freezeB)
        await waitUntil { NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.count == 2 }

        let overlays = NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
        let overlayA = try XCTUnwrap(overlays.first { $0.frame == displayA.frame })
        let overlayB = try XCTUnwrap(overlays.first { $0.frame == displayB.frame })
        let retainedOverlayViews = try overlays.map { try XCTUnwrap($0.contentView as? RegionSelectOverlayView) }

        NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 100, y: 100), in: overlayA))
        NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 80, y: 120), in: overlayB))
        NSApp.sendEvent(try makeDKeyEvent(in: overlayB))

        let initialLockedRect = CGRect(x: displayB.frame.minX, y: displayB.frame.minY + 50, width: 250, height: 200)
        await waitUntil { coordinator.isRegionLocked }
        await waitUntil { freezeA.image == nil && freezeB.image == nil }
        await waitUntil { freezeAPixels.value == nil && freezeBPixels.value == nil }
        XCTAssertNil(freezeAPixels.value, "按 D 退出选择必须释放未选屏底图")
        XCTAssertNil(freezeBPixels.value, "按 D 退出选择必须释放选中屏底图")
        XCTAssertTrue(retainedOverlayViews.allSatisfy { $0.magnifierRect == nil && $0.highlightedRect == nil })
        XCTAssertEqual(detectCalls, 0, "按 D 只锁定位置，本次零识字")
        XCTAssertEqual(translationProbe.calls, 0, "按 D 只锁定位置，本次零翻译")
        XCTAssertTrue(presentedFrames.isEmpty)
        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertTrue(coordinator.isRegionLocked)

        let borderWin = try XCTUnwrap(regionSelect.lockedBorderWindow)
        let borderView = try XCTUnwrap(borderWin.contentView as? RegionLockBorderView)
        XCTAssertTrue(borderWin.isVisible)
        XCTAssertEqual(borderWin.frame, initialLockedRect)

        // 2. 拖动锁定边框：保持 250 × 200 尺寸且收束在 B 屏内，不跨屏到 A
        borderView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 30, y: 30), in: borderWin))
        borderView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 900, y: 700), in: borderWin))
        borderView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: CGPoint(x: 900, y: 700), in: borderWin))
        let topRightClampedRect = CGRect(x: displayB.frame.maxX - 250, y: displayB.frame.maxY - 200, width: 250, height: 200)
        XCTAssertEqual(borderWin.frame, topRightClampedRect, "越界拖动必须收束在 B 屏右上角")

        // 再拖到 B 屏内的 (displayB.minX + 80, displayB.minY + 90, 250, 200)
        borderView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 30, y: 30), in: borderWin))
        borderView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: -140, y: -80), in: borderWin))
        borderView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: CGPoint(x: -140, y: -80), in: borderWin))
        let movedLockedRect = CGRect(x: displayB.frame.minX + 80, y: displayB.frame.minY + 90, width: 250, height: 200)
        XCTAssertEqual(borderWin.frame, movedLockedRect)

        // 3. 锁定状态下鼠标仍在 A 屏，连续两次按快捷键：只重抓 B 屏最新内容，不准备 A 屏、不弹覆盖窗，两次返回不同颜色内容
        XCTAssertTrue(displayA.frame.contains(triggerPoint), "重抓触发时鼠标位于 A 屏")
        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 3 }
        XCTAssertEqual(capture.calls.last, displayB, "锁定重抓只捕获锁定屏 B，不捕获 A")
        XCTAssertTrue(NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.isEmpty, "锁定重抓不显示冻结选择覆盖层")
        let lockedCapture1 = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!
        )
        let lockedCapture1Pixels = WeakBox(lockedCapture1.image)
        capture.finish(call: 3, with: lockedCapture1)
        await waitUntil { presentedFrames.count == 1 && session?.phase?.content == .done }
        await waitUntil { lockedCapture1.image == nil && lockedCapture1Pixels.value == nil }
        XCTAssertEqual(presentedFrames, [movedLockedRect])
        let firstRecaptured = try XCTUnwrap(session?.phase?.image)
        XCTAssertEqual(firstRecaptured.pixelSize, CGSize(width: 500, height: 400))
        try assertColor(firstRecaptured, red: 0, blue: 1)
        XCTAssertNil(lockedCapture1Pixels.value, "锁定重抓完成后必须立即释放整屏底图")
        XCTAssertTrue(coordinator.isRegionLocked, "重抓完成后继续保持锁定与边框")
        XCTAssertTrue(borderWin.isVisible)

        // 第二次触发：源窗口已移动且源画面变为纯红，只按已锁定的屏幕坐标重抓最新画面，不随源窗口移动
        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 4 }
        XCTAssertEqual(capture.calls.last, displayB)
        let lockedCapture2 = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)).image!,
            windowCandidates: [
                WindowCandidate(
                    frame: CGRect(x: displayB.frame.minX + 220, y: displayB.frame.minY + 170, width: 350, height: 200),
                    ownerPID: 501
                )
            ]
        )
        let lockedCapture2Pixels = WeakBox(lockedCapture2.image)
        capture.finish(call: 4, with: lockedCapture2)
        await waitUntil { presentedFrames.count == 2 && translationProbe.calls == 2 }
        await waitUntil { lockedCapture2.image == nil && lockedCapture2Pixels.value == nil }
        XCTAssertEqual(presentedFrames.last ?? nil, movedLockedRect, "源窗口移动不得改变已锁定坐标")
        let secondRecaptured = try XCTUnwrap(session?.phase?.image)
        try assertColor(secondRecaptured, red: 1, blue: 0)
        XCTAssertNil(lockedCapture2Pixels.value)

        // 4. 在飞重抓被新重抓替代：验证被替代旧重抓的迟到成功与迟到失败均不会呈现或报错，且旧底图立即释放
        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 5 }
        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 6 }
        let supersededSuccess = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!
        )
        let supersededSuccessPixels = WeakBox(supersededSuccess.image)
        capture.finish(call: 5, with: supersededSuccess)
        await settle()
        await waitUntil { supersededSuccess.image == nil && supersededSuccessPixels.value == nil }
        XCTAssertNil(supersededSuccessPixels.value, "被新重抓替代的迟到成功底图必须释放")
        XCTAssertEqual(presentedFrames.count, 2, "被替代的迟到成功不得呈现")

        // 再次触发替代 call 6，令 call 6 迟到失败（nil），call 7 正常成功
        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 7 }
        capture.finish(call: 6, with: nil)
        await settle()
        XCTAssertTrue(outcomes.isEmpty, "被新重抓替代的迟到失败不得报错")
        let replacementSuccess = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!
        )
        let replacementSuccessPixels = WeakBox(replacementSuccess.image)
        capture.finish(call: 7, with: replacementSuccess)
        await waitUntil { presentedFrames.count == 3 && translationProbe.calls == 3 }
        await waitUntil { replacementSuccess.image == nil && replacementSuccessPixels.value == nil }
        XCTAssertNil(replacementSuccessPixels.value)

        // 5. 权限失败：给出准确引导并保留已锁定坐标与边框
        capture.authorized = false
        coordinator.selectAndTranslate()
        XCTAssertEqual(capture.calls.count, 7, "权限门禁失败零捕获")
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])
        XCTAssertTrue(coordinator.isRegionLocked, "权限失败保留有效锁定坐标")
        XCTAssertEqual(borderWin.frame, movedLockedRect)
        XCTAssertTrue(borderWin.isVisible)
        outcomes.removeAll()
        capture.authorized = true

        // 6. 重抓在飞期间点击边框关闭按钮：作废在飞捕获防止迟到成功呈现，已显示译文继续保留
        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 8 }
        let closePoint = CGPoint(x: borderView.closeButtonRect.midX, y: borderView.closeButtonRect.midY)
        borderView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: closePoint, in: borderWin))
        borderView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: closePoint, in: borderWin))
        XCTAssertFalse(coordinator.isRegionLocked)
        XCTAssertNil(regionSelect.lockedBorderWindow)

        let lateCapture = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!
        )
        let lateCapturePixels = WeakBox(lateCapture.image)
        capture.finish(call: 8, with: lateCapture)
        await settle()
        await waitUntil { lateCapture.image == nil && lateCapturePixels.value == nil }
        XCTAssertNil(lateCapturePixels.value, "解除锁定后迟到返回的底图必须释放")
        XCTAssertEqual(presentedFrames.count, 3, "解除锁定作废在飞捕获，迟到成功不得呈现")
        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertEqual(session?.phase?.content, .done, "已显示译文在解除锁定时继续保留")

        // 7. 解除锁定后下次快捷键恢复 #83 各屏冻结准备与跨屏选择：先移到 B 再移回 A 正常自由框选完成截图
        let reopenA = FrozenScreen(
            display: displayA,
            image: frozen(displayA, color: NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)).image!
        )
        let reopenB = FrozenScreen(
            display: displayB,
            image: frozen(displayB, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)).image!
        )
        await begin(coordinator, call: 9)
        capture.finish(call: 9, with: reopenA)
        await waitUntil { self.capture.calls.count == 10 }
        capture.finish(call: 10, with: reopenB)
        await waitUntil { NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.count == 2 }

        let restoredOverlays = NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
        let restoredOverlayA = try XCTUnwrap(restoredOverlays.first { $0.frame == displayA.frame })
        let restoredOverlayB = try XCTUnwrap(restoredOverlays.first { $0.frame == displayB.frame })
        let restoredViewA = try XCTUnwrap(restoredOverlayA.contentView as? RegionSelectOverlayView)
        NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 60, y: 60), in: restoredOverlayB))
        NSApp.sendEvent(try makeMouseEvent(.mouseMoved, at: CGPoint(x: 60, y: 60), in: restoredOverlayA))
        restoredViewA.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 40, y: 50), in: restoredOverlayA))
        restoredViewA.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 120, y: 110), in: restoredOverlayA))
        restoredViewA.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: CGPoint(x: 120, y: 110), in: restoredOverlayA))
        await waitUntil { presentedFrames.count == 4 && translationProbe.calls == 4 }
        XCTAssertEqual(
            presentedFrames.last ?? nil,
            CGRect(x: displayA.frame.minX + 40, y: displayA.frame.minY + 50, width: 80, height: 60),
            "解除锁定后必须完整恢复跨屏普通冻结框选"
        )
        XCTAssertFalse(coordinator.isRegionLocked)

        // 8. 再次自由框选按 D 锁定 B 屏 → 测试菜单“解除截图区域锁定”（coordinator.unlockRegion()）作废在飞重抓的迟到失败（nil）
        let secondLockA = FrozenScreen(display: displayA, image: frozen(displayA, color: .red).image!)
        let secondLockB = FrozenScreen(display: displayB, image: frozen(displayB, color: .blue).image!)
        await begin(coordinator, call: 11)
        capture.finish(call: 11, with: secondLockA)
        await waitUntil { self.capture.calls.count == 12 }
        capture.finish(call: 12, with: secondLockB)
        await waitUntil { NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.count == 2 }

        let secondLockOverlays = NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
        let secondLockOverlayB = try XCTUnwrap(secondLockOverlays.first { $0.frame == displayB.frame })
        let secondLockViewB = try XCTUnwrap(secondLockOverlayB.contentView as? RegionSelectOverlayView)
        secondLockViewB.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 50, y: 60), in: secondLockOverlayB))
        secondLockViewB.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 150, y: 140), in: secondLockOverlayB))
        NSApp.sendEvent(try makeDKeyEvent(in: secondLockOverlayB))
        await waitUntil { coordinator.isRegionLocked }
        XCTAssertEqual(
            regionSelect.lockedBorderWindow?.frame,
            CGRect(x: displayB.frame.minX + 50, y: displayB.frame.minY + 60, width: 100, height: 80)
        )

        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 13 }
        coordinator.unlockRegion()
        XCTAssertFalse(coordinator.isRegionLocked, "菜单解除截图区域锁定应立即清除锁定状态")
        XCTAssertNil(regionSelect.lockedBorderWindow, "菜单解除截图区域锁定应立即拆除边框")
        capture.finish(call: 13, with: nil)
        await settle()
        XCTAssertTrue(outcomes.isEmpty, "菜单解除锁定后迟到失败不得报错")

        // 9. 再次锁定后重抓在飞期间发生显示器断开/布局改变：取消在飞操作、解除锁定并提示重新截图，不自动重截
        let thirdLockA = FrozenScreen(display: displayA, image: frozen(displayA, color: .red).image!)
        let thirdLockB = FrozenScreen(display: displayB, image: frozen(displayB, color: .blue).image!)
        await begin(coordinator, call: 14)
        capture.finish(call: 14, with: thirdLockA)
        await waitUntil { self.capture.calls.count == 15 }
        capture.finish(call: 15, with: thirdLockB)
        await waitUntil { NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }.count == 2 }
        let thirdLockOverlays = NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
        let thirdLockOverlayB = try XCTUnwrap(thirdLockOverlays.first { $0.frame == displayB.frame })
        let thirdLockViewB = try XCTUnwrap(thirdLockOverlayB.contentView as? RegionSelectOverlayView)
        thirdLockViewB.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 50, y: 60), in: thirdLockOverlayB))
        thirdLockViewB.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 150, y: 140), in: thirdLockOverlayB))
        NSApp.sendEvent(try makeDKeyEvent(in: thirdLockOverlayB))
        await waitUntil { coordinator.isRegionLocked }

        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 16 }
        layout = [displayA]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertFalse(coordinator.isRegionLocked, "显示器变更必须解除锁定")
        XCTAssertNil(regionSelect.lockedBorderWindow, "显示器变更必须拆除锁定边框")
        XCTAssertEqual(outcomes, [.failed(.screenCaptureFailed("显示器已变更，请重新截图"))])
        capture.finish(call: 16, with: nil)
        await settle()
        XCTAssertEqual(outcomes.count, 1, "已作废的在飞捕获失败不得重复报错")
        XCTAssertEqual(capture.calls.count, 16, "显示器变更后不自动重截")
    }

    /// 工单 #115 回归：锁定区域位于物理屏顶部菜单栏带或高于 visibleFrame.maxY 时，可视边框不得被 AppKit 向下夹取偏移。
    func testLockedBorderNearMenuBarTopEdgeIsNotClampedByVisibleFrame() async throws {
        await requireSoleGlanceInstance()
        let hostScreen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let fullFrame = hostScreen.frame
        let display = CaptureDisplay(id: 91, frame: fullFrame, scale: hostScreen.backingScaleFactor)
        let topBandRect = CGRect(
            x: fullFrame.minX + 40,
            y: fullFrame.maxY - 120,
            width: 240,
            height: 120
        )
        let controller = RegionSelectWindowController(mouseLocation: { CGPoint(x: fullFrame.midX, y: fullFrame.midY) })
        defer { controller.hideLockedRegion() }

        var movedRects: [CGRect] = []
        controller.showLockedRegion(topBandRect, on: display, onMove: { movedRects.append($0) }, onClose: {})
        let borderWindow = try XCTUnwrap(controller.lockedBorderWindow)
        XCTAssertEqual(borderWindow.frame, topBandRect, "顶部菜单栏区域锁定边框不得被 visibleFrame 向下夹取")

        let borderView = try XCTUnwrap(borderWindow.contentView as? RegionLockBorderView)
        borderView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: CGPoint(x: 40, y: 40), in: borderWindow))
        borderView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, at: CGPoint(x: 80, y: 180), in: borderWindow))
        borderView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: CGPoint(x: 80, y: 180), in: borderWindow))

        let expectedDragged = CGRect(
            x: topBandRect.minX + 40,
            y: fullFrame.maxY - 120,
            width: 240,
            height: 120
        )
        XCTAssertEqual(borderWindow.frame, expectedDragged, "向顶边拖动后边框仍应贴齐 display.frame.maxY")
        XCTAssertEqual(movedRects.last, expectedDragged)
    }

    private func makeMouseEvent(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
    }
}

extension FrozenScreen {
    convenience init(
        display: CaptureDisplay,
        image: CGImage,
        windowCandidates: [WindowCandidate],
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) {
        self.init(
            display: display,
            image: image,
            windowCandidates: RegionClamp.windowCandidates(
                from: windowCandidates,
                in: display.frame,
                excludingPID: excludingPID
            )
        )
    }
}
