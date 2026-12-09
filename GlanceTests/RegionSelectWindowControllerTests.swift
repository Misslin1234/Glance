import AppKit
import XCTest
@testable import Glance

/// 通过 RegionSelectPort 和真实覆盖视图的 AppKit 事件验证多屏选择，不读取控制器内部状态。
/// 注入的两屏是可控布局；这些自动化不冒充真实双屏、Spaces 或系统录屏权限验收。
@MainActor
final class RegionSelectWindowControllerTests: XCTestCase {
    private let displays = [
        CaptureDisplay(id: 11, frame: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 2),
        CaptureDisplay(id: 22, frame: CGRect(x: -600, y: 50, width: 500, height: 400), scale: 1),
    ]

    private func frozenScreens(windowCandidates: [WindowCandidate] = []) -> [FrozenScreen] {
        displays.enumerated().map { index, display in
            let context = CGContext(data: nil, width: Int(display.frame.width * display.scale),
                height: Int(display.frame.height * display.scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor((index == 0 ? NSColor.red : NSColor.blue).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
            return FrozenScreen(display: display, image: context.makeImage()!, windowCandidates: windowCandidates)
        }
    }

    private var overlayWindows: [NSWindow] {
        NSApp.windows.filter { $0.contentView is RegionSelectOverlayView }
    }

    private func window(for display: CaptureDisplay) throws -> NSWindow {
        try XCTUnwrap(overlayWindows.first { $0.frame == display.frame })
    }

    private func view(in window: NSWindow) throws -> RegionSelectOverlayView {
        try XCTUnwrap(window.contentView as? RegionSelectOverlayView)
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }

    private func assertReleased(_ windows: [NSWindow], views: [RegionSelectOverlayView],
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(overlayWindows.isEmpty, file: file, line: line)
        for window in windows {
            XCTAssertFalse(window.isVisible, file: file, line: line)
            XCTAssertNil(window.contentView, file: file, line: line)
        }
        for view in views {
            XCTAssertNil(view.onEvent, file: file, line: line)
            XCTAssertNil(view.highlightedRect, file: file, line: line)
            XCTAssertNil(view.magnifierRect, file: file, line: line)
            XCTAssertNil(view.layer?.contents, file: file, line: line)
        }
    }

    func testAllScreensOpenAndSelectionCanBeginOnSecondDisplay() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        let screens = frozenScreens()
        defer { controller.cancelSelection(); screens.forEach { $0.releasePixels() } }
        let task = Task { await controller.selectRegion(in: screens) }
        await waitUntil { self.overlayWindows.count == 2 }
        let windows = try displays.map { try window(for: $0) }
        let views = try windows.map { try view(in: $0) }
        XCTAssertTrue(windows.allSatisfy(\.isVisible))
        // A/B 各显示本屏冻结色块；混合缩放不改变各自的点坐标覆盖范围。
        for (index, view) in views.enumerated() {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let color = try XCTUnwrap(bitmap.colorAt(x: 5, y: 5)?.usingColorSpace(.deviceRGB))
            let expected = index == 0 ? color.redComponent - color.blueComponent : color.blueComponent - color.redComponent
            XCTAssertGreaterThan(expected, 0.5)
        }
        views[1].mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 240, y: 180), in: windows[1]))
        views[1].mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 40, y: 30), in: windows[1]))
        views[1].mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 40, y: 30), in: windows[1]))
        let result = await task.value
        XCTAssertEqual(result, RegionSelection(displayID: 22, globalRect: CGRect(x: -560, y: 80, width: 200, height: 150)))
        assertReleased(windows, views: views)
    }

    func testMouseDownBindsOwnerAndCrossScreenDragClampsToIt() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        let screens = frozenScreens()
        defer { controller.cancelSelection(); screens.forEach { $0.releasePixels() } }
        let task = Task { await controller.selectRegion(in: screens) }
        await waitUntil { self.overlayWindows.count == 2 }
        let a = try window(for: displays[0])
        let b = try window(for: displays[1])
        let aView = try view(in: a)
        let bView = try view(in: b)
        aView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 120), in: a))
        bView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 10, y: 10), in: b))
        bView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 100, y: 100), in: b))
        XCTAssertEqual(overlayWindows.count, 2, "另一屏不能夺走已开始的选区")
        aView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: -400, y: 250), in: a))
        aView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: -400, y: 250), in: a))
        let result = await task.value
        XCTAssertEqual(result, RegionSelection(displayID: 11, globalRect: CGRect(x: 0, y: 120, width: 100, height: 130)))
        assertReleased([a, b], views: [aView, bView])
    }

    func testCrossWindowEventsRemainOwnedByDisplayWhereMouseWentDown() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        let screens = frozenScreens()
        defer { controller.cancelSelection(); screens.forEach { $0.releasePixels() } }
        let task = Task { await controller.selectRegion(in: screens) }
        await waitUntil { self.overlayWindows.count == 2 }
        let a = try window(for: displays[0])
        let b = try window(for: displays[1])
        NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 400, y: 100), in: b))
        let bView = try view(in: b)
        bView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 400, y: 100), in: b))
        // 事件由 A 窗口收到，坐标属于 A；控制器应换成 B 局部点并收在 B 的右边缘。
        NSApp.sendEvent(try mouse(.leftMouseDragged, at: CGPoint(x: 200, y: 250), in: a))
        NSApp.sendEvent(try mouse(.leftMouseUp, at: CGPoint(x: 200, y: 250), in: a))
        await waitUntil { self.overlayWindows.isEmpty }
        controller.cancelSelection()
        let result = await task.value
        XCTAssertEqual(result, RegionSelection(displayID: 22, globalRect: CGRect(x: -200, y: 150, width: 100, height: 100)))
    }

    func testCancelFromAnyDisplayClosesEveryOverlay() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        defer { controller.cancelSelection() }
        for action in ["esc", "right", "small", "outside"] {
            let screens = frozenScreens()
            let task = Task { await controller.selectRegion(in: screens) }
            await waitUntil { self.overlayWindows.count == 2 }
            let windows = try displays.map { try window(for: $0) }
            let views = try windows.map { try view(in: $0) }
            let cancelWindow = windows[1]
            let cancelView = views[1]
            if action == "esc" {
                cancelView.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: cancelWindow.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
            } else if action == "right" {
                cancelView.rightMouseDown(with: try mouse(.rightMouseDown, at: CGPoint(x: 20, y: 20), in: cancelWindow))
            } else if action == "small" {
                cancelView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 20, y: 20), in: cancelWindow))
                cancelView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 25, y: 100), in: cancelWindow))
            } else {
                cancelView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: -1, y: 20), in: cancelWindow))
            }
            let result = await task.value
            XCTAssertNil(result)
            assertReleased(windows, views: views)
            screens.forEach { $0.releasePixels() }
        }
    }

    func testConfirmReleasesSelectedAndUnselectedViewImagesEvenWhenViewsAreRetained() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        let screens = frozenScreens()
        let aPixels = WeakBox(screens[0].image)
        let bPixels = WeakBox(screens[1].image)
        defer { controller.cancelSelection(); screens.forEach { $0.releasePixels() } }
        let task = Task { await controller.selectRegion(in: screens) }
        await waitUntil { self.overlayWindows.count == 2 }
        let windows = try displays.map { try window(for: $0) }
        let views = try windows.map { try view(in: $0) }
        let retainedCallbacks = views.map(\.onEvent)
        views[1].mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 20, y: 20), in: windows[1]))
        views[1].mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 100, y: 80), in: windows[1]))
        let selection = await task.value
        let result = try XCTUnwrap(selection)
        // 确认返回后仍能裁图；协调器随后清底图，保留独立选区图供会话重试。
        let independent = try XCTUnwrap(screens[1].crop(result.globalRect))
        XCTAssertNotNil(independent.cgImage)
        screens.forEach { $0.releasePixels() }
        // AppKit 绘图事务可以借持像素至本轮事件收尾；按释放探针等待，不用固定延时。
        await waitUntil { aPixels.value == nil && bPixels.value == nil }
        XCTAssertNil(aPixels.value)
        XCTAssertNil(bPixels.value)
        XCTAssertFalse(independent.pngData.isEmpty)
        independent.releasePixels()
        XCTAssertNil(independent.cgImage)
        XCTAssertTrue(independent.pngData.isEmpty)
        assertReleased(windows, views: views)
        withExtendedLifetime(retainedCallbacks) {}
    }

    func testReplacementRejectsOldCallbacksAndLateTaskCancellation() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        let oldScreens = frozenScreens()
        let newScreens = frozenScreens()
        defer { controller.cancelSelection(); (oldScreens + newScreens).forEach { $0.releasePixels() } }
        let oldTask = Task { await controller.selectRegion(in: oldScreens) }
        await waitUntil { self.overlayWindows.count == 2 }
        let oldWindows = try displays.map { try window(for: $0) }
        let oldViews = try oldWindows.map { try view(in: $0) }
        let staleEventA = oldViews[0].onEvent
        let staleEventB = oldViews[1].onEvent
        let newTask = Task { await controller.selectRegion(in: newScreens) }
        let oldResult = await oldTask.value
        XCTAssertNil(oldResult)
        await waitUntil { self.overlayWindows.count == 2 && self.overlayWindows.allSatisfy { !oldWindows.contains($0) } }
        oldScreens.forEach { $0.releasePixels() }
        staleEventA?(.mouseDown(CGPoint(x: 20, y: 20)))
        staleEventA?(.mouseUp(CGPoint(x: 120, y: 120)))
        staleEventB?(.cancel)
        oldTask.cancel()
        XCTAssertEqual(overlayWindows.count, 2)
        let b = try window(for: displays[1])
        let bView = try view(in: b)
        bView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 40, y: 30), in: b))
        bView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 100, y: 100), in: b))
        let newResult = await newTask.value
        XCTAssertEqual(newResult, RegionSelection(displayID: 22, globalRect: CGRect(x: -560, y: 80, width: 60, height: 70)))
        XCTAssertTrue(oldWindows.allSatisfy { !$0.isVisible && $0.contentView == nil })
        XCTAssertTrue(oldViews.allSatisfy { $0.onEvent == nil })
    }

    func testMissingOrEmptyFrozenInputNeverOpensPartialSelection() async {
        let controller = RegionSelectWindowController()
        defer { controller.cancelSelection() }
        let empty = await controller.selectRegion(in: [])
        XCTAssertNil(empty)
        let screens = frozenScreens()
        screens[1].releasePixels()
        let partial = await controller.selectRegion(in: screens)
        XCTAssertNil(partial)
        XCTAssertTrue(overlayWindows.isEmpty)
        screens[0].releasePixels()
    }

    func testPreCancelledSelectionCannotCloseNewerOverlays() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        let screens = frozenScreens()
        defer { controller.cancelSelection(); screens.forEach { $0.releasePixels() } }
        var releaseOldCall: CheckedContinuation<Void, Never>?
        let oldTask = Task {
            await withCheckedContinuation { releaseOldCall = $0 }
            return await controller.selectRegion(in: screens)
        }
        await waitUntil { releaseOldCall != nil }
        let newTask = Task { await controller.selectRegion(in: screens) }
        await waitUntil { self.overlayWindows.count == 2 }
        oldTask.cancel()
        releaseOldCall?.resume()
        let oldResult = await oldTask.value
        XCTAssertNil(oldResult)
        XCTAssertEqual(overlayWindows.count, 2)
        let b = try window(for: displays[1])
        let bView = try view(in: b)
        bView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 40, y: 30), in: b))
        bView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 100, y: 100), in: b))
        let newResult = await newTask.value
        XCTAssertEqual(newResult?.displayID, 22)
    }

    func testHoverHighlightsAcrossDisplaysAndClickSelectsClippedCandidate() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let candidates: [WindowCandidate] = [
            // Glance 自身窗口（即使在最前也应排除）
            WindowCandidate(frame: CGRect(x: 10, y: 10, width: 300, height: 200), ownerPID: selfPID),
            // A 屏等屏背景候选（排在普通窗口之前也应后置）
            WindowCandidate(frame: displays[0].frame, ownerPID: 200),
            // A 屏前景普通窗口与后景重叠窗口
            WindowCandidate(frame: CGRect(x: 40, y: 50, width: 160, height: 120), ownerPID: 201),
            WindowCandidate(frame: CGRect(x: 80, y: 70, width: 200, height: 150), ownerPID: 202),
            // B 屏跨屏窗口：全局 (-700, 100, 350, 200)，与 B (-600, 50, 500, 400) 交集为 (-600, 100, 250, 200)
            WindowCandidate(frame: CGRect(x: -700, y: 100, width: 350, height: 200), ownerPID: 301),
            // B 屏交集仅 4pt 宽的跨屏窗口：不足 6pt 最小范围，不可命中
            WindowCandidate(frame: CGRect(x: -104, y: 100, width: 100, height: 100), ownerPID: 302),
        ]
        let screens = frozenScreens(windowCandidates: candidates)
        defer { controller.cancelSelection(); screens.forEach { $0.releasePixels() } }
        let task = Task { await controller.selectRegion(in: screens) }
        await waitUntil { self.overlayWindows.count == 2 }
        let a = try window(for: displays[0])
        let b = try window(for: displays[1])
        let aView = try view(in: a)
        let bView = try view(in: b)

        // 悬停在 A 屏重叠处：命中前景窗口，B 屏无高亮
        NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 100, y: 100), in: a))
        XCTAssertEqual(aView.highlightedRect, CGRect(x: 40, y: 50, width: 160, height: 120))
        XCTAssertNil(bView.highlightedRect)

        // 悬停在 A 屏仅后景窗口覆盖处：命中后景窗口，不被等屏背景抢先
        NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 240, y: 180), in: a))
        XCTAssertEqual(aView.highlightedRect, CGRect(x: 80, y: 70, width: 200, height: 150))

        // 悬停在 A 屏普通窗口外：回落命中后置的等屏背景候选
        NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 15, y: 15), in: a))
        XCTAssertEqual(aView.highlightedRect, CGRect(x: 0, y: 0, width: 400, height: 300))

        // 选择开始前移到 B 屏跨屏窗口内：A 屏旧高亮清除，B 屏高亮当前屏交集
        NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 100, y: 120), in: b))
        XCTAssertNil(aView.highlightedRect, "跨屏移动后旧屏高亮不得残留")
        XCTAssertEqual(bView.highlightedRect, CGRect(x: 0, y: 50, width: 250, height: 200))
        XCTAssertTrue(bView.showsHint)
        XCTAssertFalse(aView.showsHint, "非当前鼠标所在屏不应显示提示条")
        XCTAssertTrue(bView.currentHintText.contains("点击选窗 / 拖动框选"))
        XCTAssertTrue(bView.currentHintText.contains("D 锁定"))
        XCTAssertTrue(bView.currentHintText.contains("Esc 取消"))

        // 悬停在 B 屏交集不足 6pt 的区域：无候选命中
        NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 498, y: 120), in: b))
        XCTAssertNil(bView.highlightedRect)

        // 移回 B 屏有效跨屏窗口并点击确认：返回 B 屏身份与交集全局坐标
        NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 100, y: 120), in: b))
        bView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 120), in: b))
        bView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 100, y: 120), in: b))
        let result = await task.value
        XCTAssertEqual(
            result,
            RegionSelection(displayID: 22, globalRect: CGRect(x: -600, y: 100, width: 250, height: 200))
        )
        assertReleased([a, b], views: [aView, bView])
    }

    func testDragBeyondSixPointsSwitchesToFreeformAndNeverFallsBackToWindowOnInvalidRelease() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        defer { controller.cancelSelection() }
        let candidates: [WindowCandidate] = [
            WindowCandidate(frame: CGRect(x: 40, y: 50, width: 200, height: 150), ownerPID: 201),
            // B 屏与屏幕交集仅 5pt 宽的跨屏候选：不足 6pt，不可点击确认
            WindowCandidate(frame: CGRect(x: -695, y: 100, width: 100, height: 120), ownerPID: 301),
        ]

        // 1. 在候选窗口内拖动超过 6pt 后切自由框选，若最终高度不足 6pt（或拖回起点附近）必须取消，不能退回整窗截图
        for endPoint in [CGPoint(x: 130, y: 103), CGPoint(x: 102, y: 102)] {
            let screens = frozenScreens(windowCandidates: candidates)
            let task = Task { await controller.selectRegion(in: screens) }
            await waitUntil { self.overlayWindows.count == 2 }
            let a = try window(for: displays[0])
            let b = try window(for: displays[1])
            let aView = try view(in: a)
            let bView = try view(in: b)

            aView.mouseMoved(with: try mouse(.mouseMoved, at: CGPoint(x: 100, y: 100), in: a))
            XCTAssertEqual(aView.highlightedRect, CGRect(x: 40, y: 50, width: 200, height: 150))
            // 直接向另一屏视图发 mouseMoved 也必须清掉旧屏悬停高亮
            bView.mouseMoved(with: try mouse(.mouseMoved, at: CGPoint(x: 100, y: 100), in: b))
            XCTAssertNil(aView.highlightedRect)
            XCTAssertNil(bView.highlightedRect)

            aView.mouseMoved(with: try mouse(.mouseMoved, at: CGPoint(x: 100, y: 100), in: a))
            aView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 100), in: a))
            // 未超过 6pt 时仍保持窗口候选高亮
            aView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 103, y: 104), in: a))
            XCTAssertEqual(aView.highlightedRect, CGRect(x: 40, y: 50, width: 200, height: 150))
            // 超过 6pt 后改为自由框选，提示切换为松开翻译
            aView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 130, y: 103), in: a))
            XCTAssertEqual(aView.highlightedRect, CGRect(x: 100, y: 100, width: 30, height: 3))
            XCTAssertTrue(aView.currentHintText.contains("松开翻译"))
            XCTAssertTrue(aView.currentHintText.contains("空格移动"))
            XCTAssertTrue(aView.currentHintText.contains("D 锁定"))
            aView.mouseDragged(with: try mouse(.leftMouseDragged, at: endPoint, in: a))
            aView.mouseUp(with: try mouse(.leftMouseUp, at: endPoint, in: a))

            let cancelled = await task.value
            XCTAssertNil(cancelled, "进入自由框选后若最终宽高不足 6pt 必须取消，不能退回整窗截图")
            assertReleased([a, b], views: [aView, bView])
            screens.forEach { $0.releasePixels() }
        }

        // 2. 无候选或跨屏交集不足 6pt 处点击取消，不自动整屏截图；无候选处反向拖选仍可成功
        do {
            let screens = frozenScreens(windowCandidates: candidates)
            let task = Task { await controller.selectRegion(in: screens) }
            await waitUntil { self.overlayWindows.count == 2 }
            let b = try window(for: displays[1])
            let bView = try view(in: b)
            // 点击交集仅 5pt 的区域：取消
            bView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 3, y: 120), in: b))
            bView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 3, y: 120), in: b))
            let result = await task.value
            XCTAssertNil(result)
            screens.forEach { $0.releasePixels() }
        }

        // 3. 在候选窗口内拖动超过 6pt 后跨屏反向拖选，收束在起始屏内并按自由框选结果返回
        do {
            let screens = frozenScreens(windowCandidates: candidates)
            let task = Task { await controller.selectRegion(in: screens) }
            await waitUntil { self.overlayWindows.count == 2 }
            let a = try window(for: displays[0])
            let aView = try view(in: a)
            aView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 100), in: a))
            aView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: -50, y: 20), in: a))
            XCTAssertEqual(aView.highlightedRect, CGRect(x: 0, y: 20, width: 100, height: 80))
            aView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: -50, y: 20), in: a))
            let result = await task.value
            XCTAssertEqual(result, RegionSelection(displayID: 11, globalRect: CGRect(x: 0, y: 20, width: 100, height: 80)))
            screens.forEach { $0.releasePixels() }
        }
    }

    func testMagnifierAndSpacebarPanningAcrossDisplaysPreserveSizeResumeResizeAndReleaseImages() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        let candidates: [WindowCandidate] = [
            WindowCandidate(frame: CGRect(x: -520, y: 150, width: 160, height: 120), ownerPID: 301)
        ]

        // A 屏 (2×) 红色底图但在局部点 (80, 90) 处画绿色块；B 屏 (1×, 负坐标) 蓝色底图但在局部点 (120, 140) 与右边缘画绿色块
        let pureGreen = NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1).cgColor
        let contextA = CGContext(
            data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        contextA.setFillColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1).cgColor)
        contextA.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        contextA.setFillColor(pureGreen)
        contextA.fill(CGRect(x: 140, y: 160, width: 40, height: 40))

        let contextB = CGContext(
            data: nil, width: 500, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        contextB.setFillColor(NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1).cgColor)
        contextB.fill(CGRect(x: 0, y: 0, width: 500, height: 400))
        contextB.setFillColor(pureGreen)
        contextB.fill(CGRect(x: 106, y: 126, width: 28, height: 28))
        contextB.fill(CGRect(x: 472, y: 0, width: 28, height: 400))

        let screens = [
            FrozenScreen(display: displays[0], image: contextA.makeImage()!, windowCandidates: candidates),
            FrozenScreen(display: displays[1], image: contextB.makeImage()!, windowCandidates: candidates),
        ]
        let aPixels = WeakBox(screens[0].image)
        let bPixels = WeakBox(screens[1].image)
        defer { controller.cancelSelection(); screens.forEach { $0.releasePixels() } }

        let task = Task { await controller.selectRegion(in: screens) }
        await waitUntil { self.overlayWindows.count == 2 }
        let a = try window(for: displays[0])
        let b = try window(for: displays[1])
        let aView = try view(in: a)
        let bView = try view(in: b)

        func makeSpaceEvent(_ type: NSEvent.EventType, in window: NSWindow, isRepeat: Bool = false) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: " ", charactersIgnoringModifiers: " ",
                isARepeat: isRepeat, keyCode: 49
            ))
        }

        func renderedColor(in view: NSView, at point: CGPoint) throws -> NSColor {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let px = Int((point.x / view.bounds.width * CGFloat(bitmap.pixelsWide)).rounded())
            let py = Int(((view.bounds.height - point.y) / view.bounds.height * CGFloat(bitmap.pixelsHigh)).rounded())
            return try XCTUnwrap(bitmap.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB))
        }

        // 1. 选择开始前：鼠标在 A 屏 (80, 90) 时 A 显示放大镜且取 A 底图的绿色块，B 不显示放大镜
        NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 80, y: 90), in: a))
        let aLoupe = try XCTUnwrap(aView.magnifierRect)
        XCTAssertEqual(aLoupe, CGRect(x: 100, y: 110, width: 112, height: 112))
        XCTAssertNil(bView.magnifierRect)
        let loupeColorA = try renderedColor(in: aView, at: CGPoint(x: aLoupe.midX, y: aLoupe.midY))
        XCTAssertGreaterThan(loupeColorA.greenComponent, 0.7, "A 屏放大镜中心必须显示光标处绿色块而非底下的红色背景")
        XCTAssertGreaterThan(loupeColorA.greenComponent, loupeColorA.redComponent)

        // 2. 选择开始前移到 B 屏 (120, 140)：移除 A 旧放大镜，B 屏放大镜显示 B 底图的绿色块
        NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 120, y: 140), in: b))
        XCTAssertNil(aView.magnifierRect, "切换屏幕后必须移除旧屏放大镜显示")
        let bLoupe = try XCTUnwrap(bView.magnifierRect)
        XCTAssertEqual(bLoupe, CGRect(x: 140, y: 160, width: 112, height: 112))
        let loupeColorB = try renderedColor(in: bView, at: CGPoint(x: bLoupe.midX, y: bLoupe.midY))
        XCTAssertGreaterThan(loupeColorB.greenComponent, 0.7, "B 屏放大镜中心必须显示 B 光标处绿色块而非底下的蓝色背景")
        XCTAssertGreaterThan(loupeColorB.greenComponent, loupeColorB.blueComponent)

        // 3. 没有有效自由选区（悬停或按下后尚未超出 6pt 阈值）时按空格不凭空建立自由范围、不移动候选窗口
        NSApp.sendEvent(try makeSpaceEvent(.keyDown, in: b))
        NSApp.sendEvent(try makeSpaceEvent(.keyUp, in: b))
        XCTAssertEqual(bView.highlightedRect, CGRect(x: 80, y: 100, width: 160, height: 120))

        bView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 120, y: 140), in: b))
        NSApp.sendEvent(try makeSpaceEvent(.keyDown, in: b))
        bView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 123, y: 142), in: b))
        NSApp.sendEvent(try makeSpaceEvent(.keyUp, in: b))
        XCTAssertEqual(bView.highlightedRect, CGRect(x: 80, y: 100, width: 160, height: 120), "未进入自由框选时按空格不平移窗口候选")

        // 4. 在 B 屏反向拖选至 (40, 60) 进入自由框选：选区为 (40, 60, 80, 80)
        bView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 40, y: 60), in: b))
        XCTAssertEqual(bView.highlightedRect, CGRect(x: 40, y: 60, width: 80, height: 80))

        // 5. 按住空格（含长按重复 keyDown）平移：宽高保持 80 × 80 不变
        NSApp.sendEvent(try makeSpaceEvent(.keyDown, in: b))
        NSApp.sendEvent(try makeSpaceEvent(.keyDown, in: b, isRepeat: true))
        bView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 100, y: 110), in: b))
        XCTAssertEqual(bView.highlightedRect, CGRect(x: 100, y: 110, width: 80, height: 80))

        // 6. 按住空格跨屏越界拖到 A 屏窗口上：选区整框收束在 B 屏右上角 (420, 320, 80, 80)，宽高不变、不迁往 A 屏，放大镜避让边缘并仍取 B 底图右缘绿色块
        NSApp.sendEvent(try mouse(.leftMouseDragged, at: CGPoint(x: 200, y: 500), in: a))
        XCTAssertEqual(bView.highlightedRect, CGRect(x: 420, y: 320, width: 80, height: 80), "越界移动整框收束在起始屏内，不裁边、不变小")
        XCTAssertNil(aView.highlightedRect)
        XCTAssertNil(aView.magnifierRect, "跨屏拖动不得在另一屏显示放大镜")
        let edgeLoupe = try XCTUnwrap(bView.magnifierRect)
        XCTAssertEqual(edgeLoupe, CGRect(x: 368, y: 268, width: 112, height: 112), "靠近右上边缘时只移动放大镜自身位置")
        let edgeLoupeColor = try renderedColor(in: bView, at: CGPoint(x: edgeLoupe.midX, y: edgeLoupe.midY))
        XCTAssertGreaterThan(edgeLoupeColor.greenComponent, 0.7, "跨屏拖动时放大镜仍取 B 屏右缘绿色像素，不读 A 屏红色底图")
        XCTAssertGreaterThan(edgeLoupeColor.greenComponent, edgeLoupeColor.redComponent)
        XCTAssertGreaterThan(edgeLoupeColor.greenComponent, edgeLoupeColor.blueComponent)

        // 7. 仍按住空格移回 B 屏内 (140, 160)（相对平移起点 (40, 60) 位移 +100, +100）：选区来到 (140, 160, 80, 80)
        bView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 140, y: 160), in: b))
        XCTAssertEqual(bView.highlightedRect, CGRect(x: 140, y: 160, width: 80, height: 80))

        // 8. 松开空格后从已移动范围 (锚点已移至 220, 240) 继续调整，并支持再次反向拖动越过锚点至 (310, 300)
        NSApp.sendEvent(try makeSpaceEvent(.keyUp, in: b))
        bView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 110, y: 120), in: b))
        XCTAssertEqual(bView.highlightedRect, CGRect(x: 110, y: 120, width: 110, height: 120))
        bView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 310, y: 300), in: b))
        XCTAssertEqual(bView.highlightedRect, CGRect(x: 220, y: 240, width: 90, height: 60))

        // 9. 松开鼠标完成选择：返回 B 屏身份与全局坐标 (-600 + 220 = -380, 50 + 240 = 290, 90, 60)，并清理全部底图与放大镜
        bView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 310, y: 300), in: b))
        let result = await task.value
        XCTAssertEqual(
            result,
            RegionSelection(displayID: 22, globalRect: CGRect(x: -380, y: 290, width: 90, height: 60))
        )
        screens.forEach { $0.releasePixels() }
        await waitUntil { aPixels.value == nil && bPixels.value == nil }
        XCTAssertNil(aPixels.value)
        XCTAssertNil(bPixels.value)
        assertReleased([a, b], views: [aView, bView])

        // 10. 按住空格移动选区期间按 Esc 或右键取消：结束辅助操作，返回 nil，并释放所有屏幕底图、放大镜及覆盖窗
        for cancelAction in [
            { (win: NSWindow, v: RegionSelectOverlayView) throws in
                let esc = try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: win.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53
                ))
                v.keyDown(with: esc)
            },
            { (win: NSWindow, v: RegionSelectOverlayView) throws in
                v.rightMouseDown(with: try self.mouse(.rightMouseDown, at: CGPoint(x: 90, y: 90), in: win))
            }
        ] {
            let cancelScreens = frozenScreens(windowCandidates: candidates)
            let cancelAPixels = WeakBox(cancelScreens[0].image)
            let cancelBPixels = WeakBox(cancelScreens[1].image)
            let cancelTask = Task { await controller.selectRegion(in: cancelScreens) }
            await waitUntil { self.overlayWindows.count == 2 }
            let ca = try window(for: displays[0])
            let cb = try window(for: displays[1])
            let caView = try view(in: ca)
            let cbView = try view(in: cb)

            cbView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 60, y: 60), in: cb))
            cbView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 140, y: 140), in: cb))
            NSApp.sendEvent(try makeSpaceEvent(.keyDown, in: cb))
            cbView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 180, y: 170), in: cb))
            XCTAssertEqual(cbView.highlightedRect, CGRect(x: 100, y: 90, width: 80, height: 80))
            XCTAssertNotNil(cbView.magnifierRect)

            try cancelAction(ca, caView)
            let cancelled = await cancelTask.value
            XCTAssertNil(cancelled)
            cancelScreens.forEach { $0.releasePixels() }
            await waitUntil { cancelAPixels.value == nil && cancelBPixels.value == nil }
            XCTAssertNil(cancelAPixels.value)
            XCTAssertNil(cancelBPixels.value)
            assertReleased([ca, cb], views: [caView, cbView])
        }
    }

    func testPressingDLocksHoverOrFreeformSelectionAndMovableBorderStaysWithinDisplayAndCloses() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        defer {
            controller.cancelSelection()
            controller.hideLockedRegion()
        }
        let candidates: [WindowCandidate] = [
            // B 屏跨屏窗口：全局 (-700, 100, 350, 200)，在 B (-600, 50, 500, 400) 内交集为 (-600, 100, 250, 200)
            WindowCandidate(frame: CGRect(x: -700, y: 100, width: 350, height: 200), ownerPID: 301)
        ]

        func makeDKeyEvent(in window: NSWindow) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: "d", charactersIgnoringModifiers: "d",
                isARepeat: false, keyCode: 2
            ))
        }

        // 1. 悬停跨屏窗口按 D：无有效候选处按 D 不退出，有效悬停处按 D 返回 B 屏交集的 .lock 结果并拆全部覆盖窗、释放全部底图
        do {
            let screens = frozenScreens(windowCandidates: candidates)
            let aPixels = WeakBox(screens[0].image)
            let bPixels = WeakBox(screens[1].image)
            let task = Task { await controller.selectRegion(in: screens) }
            await waitUntil { self.overlayWindows.count == 2 }
            let a = try window(for: displays[0])
            let b = try window(for: displays[1])
            let aView = try view(in: a)
            let bView = try view(in: b)

            // 在 A 屏无候选处悬停并按 D：无有效范围，不得锁定或退出选择
            NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 100, y: 100), in: a))
            XCTAssertNil(aView.highlightedRect)
            NSApp.sendEvent(try makeDKeyEvent(in: a))
            XCTAssertEqual(overlayWindows.count, 2, "无有效悬停或选区时按 D 不得退出选择")

            // 移到 B 屏跨屏窗口上悬停并按 D：锁定 B 屏内交集 (-600, 100, 250, 200)
            NSApp.sendEvent(try mouse(.mouseMoved, at: CGPoint(x: 80, y: 120), in: b))
            XCTAssertEqual(bView.highlightedRect, CGRect(x: 0, y: 50, width: 250, height: 200))
            NSApp.sendEvent(try makeDKeyEvent(in: b))

            let locked = await task.value
            XCTAssertEqual(
                locked,
                RegionSelection(
                    displayID: 22,
                    globalRect: CGRect(x: -600, y: 100, width: 250, height: 200),
                    action: .lock
                )
            )
            screens.forEach { $0.releasePixels() }
            await waitUntil { aPixels.value == nil && bPixels.value == nil }
            XCTAssertNil(aPixels.value)
            XCTAssertNil(bPixels.value)
            assertReleased([a, b], views: [aView, bView])
        }

        // 2. 自由框选按 D：不足 6pt 时按 D 不锁定，达到 6pt 后按 D 返回起始屏自由选区 .lock 结果
        do {
            let screens = frozenScreens()
            let aPixels = WeakBox(screens[0].image)
            let bPixels = WeakBox(screens[1].image)
            let task = Task { await controller.selectRegion(in: screens) }
            await waitUntil { self.overlayWindows.count == 2 }
            let a = try window(for: displays[0])
            let b = try window(for: displays[1])
            let aView = try view(in: a)
            let bView = try view(in: b)

            bView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 150, y: 150), in: b))
            // 拖动超过 6pt 进入自由框选，但高仅 3pt（不足 6pt）：按 D 不锁定
            bView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 180, y: 153), in: b))
            NSApp.sendEvent(try makeDKeyEvent(in: b))
            XCTAssertEqual(overlayWindows.count, 2, "自由选区宽高不足 6pt 时按 D 不得锁定")

            // 反向加空格平移到有效范围 (90, 80, 90, 70) 后按 D 锁定
            bView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 60, y: 80), in: b))
            XCTAssertEqual(bView.highlightedRect, CGRect(x: 60, y: 80, width: 90, height: 70))
            NSApp.sendEvent(try makeDKeyEvent(in: b))

            let locked = await task.value
            XCTAssertEqual(
                locked,
                RegionSelection(
                    displayID: 22,
                    globalRect: CGRect(x: -540, y: 130, width: 90, height: 70),
                    action: .lock
                )
            )
            screens.forEach { $0.releasePixels() }
            await waitUntil { aPixels.value == nil && bPixels.value == nil }
            XCTAssertNil(aPixels.value)
            XCTAssertNil(bPixels.value)
            assertReleased([a, b], views: [aView, bView])
        }

        // 3. 显示可移动锁定边框：不支持缩放，拖动保持尺寸且收束在 B 屏内，点击关闭按钮解除锁定并拆窗
        var movedRects: [CGRect] = []
        var closeCount = 0
        let initialLockedRect = CGRect(x: -540, y: 130, width: 90, height: 70)
        controller.showLockedRegion(
            initialLockedRect,
            on: displays[1],
            onMove: { movedRects.append($0) },
            onClose: { closeCount += 1 }
        )

        let borderWin = try XCTUnwrap(controller.lockedBorderWindow)
        let borderView = try XCTUnwrap(borderWin.contentView as? RegionLockBorderView)
        XCTAssertTrue(borderWin.isVisible)
        XCTAssertEqual(borderWin.frame, initialLockedRect)
        XCTAssertFalse(borderWin.styleMask.contains(.resizable), "锁定边框不支持原生缩放")

        // 在 B 屏内正常拖动 (+40, +30) -> (-500, 160, 90, 70)
        borderView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 20, y: 20), in: borderWin))
        borderView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 60, y: 50), in: borderWin))
        borderView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 60, y: 50), in: borderWin))
        XCTAssertEqual(borderWin.frame, CGRect(x: -500, y: 160, width: 90, height: 70))
        XCTAssertEqual(movedRects.last, CGRect(x: -500, y: 160, width: 90, height: 70))

        // 尝试向 A 屏（右上方越界 +800, +600）拖动：整框收束在 B 屏右上角 (-190, 380, 90, 70)，尺寸不变、不跨屏
        borderView.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 20, y: 20), in: borderWin))
        borderView.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 820, y: 620), in: borderWin))
        borderView.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 820, y: 620), in: borderWin))
        XCTAssertEqual(borderWin.frame, CGRect(x: -190, y: 380, width: 90, height: 70))
        XCTAssertEqual(movedRects.last, CGRect(x: -190, y: 380, width: 90, height: 70))

        // 点击边框上的关闭按钮：触发 onClose 并拆掉边框窗
        let closePoint = CGPoint(x: borderView.closeButtonRect.midX, y: borderView.closeButtonRect.midY)
        borderView.mouseDown(with: try mouse(.leftMouseDown, at: closePoint, in: borderWin))
        borderView.mouseUp(with: try mouse(.leftMouseUp, at: closePoint, in: borderWin))
        XCTAssertEqual(closeCount, 1)
        XCTAssertNil(controller.lockedBorderWindow)
        XCTAssertFalse(borderWin.isVisible)
        XCTAssertNil(borderWin.contentView)
    }

    func testOverlayAutoCancelsOnWorkspaceSpaceChangeAndSleep() async throws {
        await requireSoleGlanceInstance()
        let controller = RegionSelectWindowController()
        defer { controller.cancelSelection() }

        for notificationName in [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.willSleepNotification,
        ] {
            let screens = frozenScreens()
            let task = Task { await controller.selectRegion(in: screens) }
            await waitUntil { self.overlayWindows.count == 2 }
            let windows = try displays.map { try window(for: $0) }
            let views = try windows.map { try view(in: $0) }

            NSWorkspace.shared.notificationCenter.post(name: notificationName, object: NSWorkspace.shared)
            let result = await task.value
            XCTAssertNil(result, "\(notificationName.rawValue) 必须自动取消覆盖层避免卡死")
            assertReleased(windows, views: views)
            screens.forEach { $0.releasePixels() }
        }
    }
}

final class WeakBox<T: AnyObject> {
    weak var value: T?

    init(_ value: T?) {
        self.value = value
    }
}
