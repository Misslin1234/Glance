import AppKit
import XCTest
@testable import Glance

/// #83：从截图意图到面板入口验证冻结内容、门禁、取消、迟到与资源释放。
@MainActor
class ScreenshotCoordinatorTestCase: XCTestCase {
    var capture: FrozenCaptureStub!
    var selection: FrozenSelectionStub!
    var images: [CapturedImage] = []
    var frames: [CGRect?] = []
    var outcomes: [CaptureOutcome] = []
    var enabled = true
    var layout: [CaptureDisplay] = []
    let display = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 1)
    let rect = CGRect(x: 10, y: 20, width: 100, height: 50)

    override func setUp() async throws {
        try await super.setUp()
        capture = FrozenCaptureStub()
        selection = FrozenSelectionStub()
        images = []; frames = []; outcomes = []
        enabled = true
        layout = [display]
    }

    func coordinator(arbiter: IntentArbiter = IntentArbiter(),
                             preWarm: (any ConnectionPreWarmPort)? = nil,
                             isEnabled: (() -> Bool)? = nil,
                             present: ((CapturedImage, CGRect?) -> Void)? = nil) -> ScreenshotCoordinator {
        ScreenshotCoordinator(capture: capture, regionSelect: selection,
            arbiter: arbiter,
            preWarm: preWarm,
            isEnabled: isEnabled ?? { [unowned self] in self.enabled },
            displays: { [unowned self] in self.layout },
            presentImage: present ?? { [unowned self] in self.images.append($0); self.frames.append($1) },
            presentOutcome: { [unowned self] in self.outcomes.append($0) })
    }

    func frozen(_ display: CaptureDisplay? = nil, color: NSColor = .red,
                        pixelSize: CGSize? = nil) -> FrozenScreen {
        let display = display ?? self.display
        let size = pixelSize ?? CGSize(width: display.frame.width * display.scale, height: display.frame.height * display.scale)
        let context = CGContext(data: nil, width: Int(size.width),
            height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return FrozenScreen(display: display, image: context.makeImage()!)
    }

    func assertColor(_ image: CapturedImage, red: CGFloat, blue: CGFloat,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: image.pngData), file: file, line: line)
        XCTAssertEqual(bitmap.bitsPerSample, 8, file: file, line: line)
        XCTAssertGreaterThanOrEqual(bitmap.samplesPerPixel, 3, file: file, line: line)
        // 比较 PNG 的编码像素；NSColor 转设备色会引入当前显示器配置文件的色彩转换。
        var channels = [Int](repeating: 0, count: bitmap.samplesPerPixel)
        bitmap.getPixel(&channels, atX: 0, y: 0)
        XCTAssertEqual(CGFloat(channels[0]) / 255, red, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(CGFloat(channels[2]) / 255, blue, accuracy: 0.01, file: file, line: line)
    }

    func begin(_ coordinator: ScreenshotCoordinator, call: Int = 1) async {
        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count >= call }
    }

    func select(_ coordinator: ScreenshotCoordinator, screen: FrozenScreen? = nil, call: Int = 1) async {
        await begin(coordinator, call: call)
        capture.finish(call: call, with: screen ?? frozen())
        await waitUntil { self.selection.calls == call }
    }

    func selectAll(_ coordinator: ScreenshotCoordinator, screens: [FrozenScreen]) async {
        let start = capture.calls.count
        let selectionCall = selection.calls + 1
        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count >= start + screens.count }
        for (index, screen) in screens.enumerated() {
            capture.finish(call: start + index + 1, with: screen)
        }
        await waitUntil { self.selection.calls == selectionCall }
    }

    func settle() async { for _ in 0..<30 { await Task.yield() } }
}

@MainActor
final class ScreenshotCoordinatorTests: ScreenshotCoordinatorTestCase {
    func testCancelledSelectionCapturesFrozenScreenOnceWithoutPresenting() async {
        let coordinator = coordinator()
        let screen = frozen()
        await select(coordinator, screen: screen)
        selection.finish(nil)
        await waitUntil { screen.image == nil }
        XCTAssertEqual(capture.calls, [display])
        XCTAssertTrue(images.isEmpty)
        XCTAssertTrue(outcomes.isEmpty)
    }

    func testAllDisplaysAreFrozenBeforeSelectionOpens() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        let first = frozen()
        let second = frozen(other, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1))
        await begin(coordinator)
        capture.finish(call: 1, with: first)
        await waitUntil { self.capture.calls.count == 2 || self.selection.calls == 1 }
        XCTAssertEqual(capture.calls, [display, other], "每块屏幕各捕获一次；触发鼠标不能决定唯一捕获屏")
        XCTAssertEqual(selection.calls, 0, "所有底图成功前不能开放部分覆盖层")
        if capture.calls.count == 2 {
            capture.finish(call: 2, with: second)
            await waitUntil { self.selection.calls == 1 }
            XCTAssertEqual(selection.receivedScreens.last?.map(\.display), [display, other])
        }
        selection.finish(nil)
        await waitUntil { first.image == nil }
        XCTAssertNil(first.image)
        if capture.calls.count == 2 { XCTAssertNil(second.image) }
    }

    func testTriggerDoesNotChooseOnlyOneDisplayAndGappedLayoutRemainsSelectable() async throws {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other] // 400...500 为屏幕间缝隙；触发位置不参与准备门禁。
        let coordinator = coordinator()
        let first = frozen(color: .red)
        let second = frozen(other, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1))
        let firstPixels = WeakBox(first.image)
        let secondPixels = WeakBox(second.image)
        await selectAll(coordinator, screens: [first, second])
        capture.nextColor = .green // 源画面已变化，再次捕获会得到绿色。
        let selected = CGRect(x: 520, y: 20, width: 100, height: 50)
        selection.finish(selected, displayID: other.id)
        await waitUntil { self.images.count == 1 }
        XCTAssertEqual(capture.calls, [display, other])
        XCTAssertEqual(frames, [selected])
        XCTAssertEqual(images[0].pixelSize, CGSize(width: 200, height: 100))
        try assertColor(images[0], red: 0, blue: 1)
        XCTAssertNil(first.image)
        XCTAssertNil(second.image)
        XCTAssertNil(firstPixels.value, "未选中的屏幕也必须释放")
        XCTAssertNil(secondPixels.value, "裁图不能持有选中屏的底图像素")
        XCTAssertTrue(outcomes.isEmpty)
    }

    func testInvalidLayoutNeverStartsPartialPreparation() {
        let invalid = [
            CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 0, height: 200), scale: 1),
            CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 0),
            CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: .nan),
            CaptureDisplay(id: 2, frame: CGRect(x: CGFloat.infinity, y: 0, width: 300, height: 200), scale: 1),
            display // 两块屏幕不能共享同一显示器身份。
        ]
        let coordinator = coordinator()
        for bad in invalid {
            layout = [display, bad]
            coordinator.selectAndTranslate()
        }
        XCTAssertTrue(capture.calls.isEmpty)
        XCTAssertEqual(selection.calls, 0)
        XCTAssertEqual(outcomes, Array(repeating: .failed(.screenCaptureFailed("显示器范围或缩放已失效，请重新截图")), count: invalid.count))
    }

    func testPartialPreparationFailureReleasesEveryAcquiredScreen() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        let first = frozen()
        let pixels = WeakBox(first.image)
        await begin(coordinator)
        capture.finish(call: 1, with: first)
        await waitUntil { self.capture.calls.count == 2 }
        XCTAssertEqual(selection.calls, 0)
        XCTAssertNotNil(first.image)
        capture.finish(call: 2, with: nil)
        await waitUntil { !self.outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.failed(.screenCaptureFailed(nil))])
        XCTAssertNil(first.image)
        XCTAssertNil(pixels.value)
        XCTAssertEqual(selection.calls, 0)
        XCTAssertTrue(images.isEmpty)
    }

    func testCancellationWhileSecondScreenHangsReleasesFirstAndLateSecond() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let arbiter = IntentArbiter()
        let coordinator = coordinator(arbiter: arbiter)
        let first = frozen()
        await begin(coordinator)
        await waitUntil { self.capture.calls.count == 2 }
        capture.finish(call: 1, with: first)
        await settle()
        arbiter.invalidate(.screenshotCapture)
        XCTAssertNil(first.image, "挂起的另一屏捕获不能推迟已取得底图的清理")
        XCTAssertEqual(selection.calls, 0)
        let second = frozen(other)
        let latePixels = WeakBox(second.image)
        capture.finish(call: 2, with: second)
        await waitUntil { second.image == nil }
        XCTAssertNil(latePixels.value)
        XCTAssertTrue(images.isEmpty)
        XCTAssertTrue(outcomes.isEmpty)
    }

    func testDisableAndReenableDuringSecondCaptureImmediatelyReleasesFirstAndRejectsLatePixels() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let state = AppState()
        let arbiter = IntentArbiter()
        state.onDisable = { arbiter.invalidate(.screenshotCapture) }
        let coordinator = coordinator(arbiter: arbiter, isEnabled: { state.isEnabled })
        let first = frozen()
        let firstPixels = WeakBox(first.image)
        await begin(coordinator)
        await waitUntil { self.capture.calls.count == 2 }
        capture.finish(call: 1, with: first)
        await settle()
        state.isEnabled = false
        XCTAssertNil(first.image, "禁用时同步释放已完成屏幕，不能等待另一屏返回")
        XCTAssertNil(firstPixels.value)
        state.isEnabled = true
        let late = frozen(other, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1))
        let latePixels = WeakBox(late.image)
        capture.finish(call: 2, with: late)
        await waitUntil { !arbiter.isOccupied(.screenshotCapture) }
        XCTAssertNil(late.image)
        XCTAssertNil(latePixels.value)
        XCTAssertEqual(selection.calls, 0, "重新启用不能复活已禁用的截图意图")
        XCTAssertTrue(images.isEmpty)
        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertEqual(capture.pendingCount, 0)
    }

    func testDisableAndReenableDuringSelectionClearsAllScreensAndOldCallbackCannotCloseFreshSelection() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let state = AppState()
        let arbiter = IntentArbiter()
        state.onDisable = { arbiter.invalidate(.screenshotCapture) }
        let coordinator = coordinator(arbiter: arbiter, isEnabled: { state.isEnabled })
        selection.retainCancelledContinuations = true
        let oldFirst = frozen()
        let oldSecond = frozen(other)
        let firstPixels = WeakBox(oldFirst.image)
        let secondPixels = WeakBox(oldSecond.image)
        await selectAll(coordinator, screens: [oldFirst, oldSecond])
        let oldCall = selection.calls
        state.isEnabled = false
        XCTAssertNil(oldFirst.image)
        XCTAssertNil(oldSecond.image)
        XCTAssertNil(firstPixels.value)
        XCTAssertNil(secondPixels.value)
        XCTAssertFalse(selection.pending, "禁用同步结束整次选择")
        state.isEnabled = true
        let freshFirst = frozen()
        let freshSecond = frozen(other, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1))
        await selectAll(coordinator, screens: [freshFirst, freshSecond])
        let cancelCount = selection.cancelCalls
        selection.finish(CGRect(x: 520, y: 20, width: 100, height: 50), displayID: other.id, call: oldCall)
        await settle()
        XCTAssertTrue(images.isEmpty, "重新启用后旧选择成功仍必须丢弃")
        XCTAssertEqual(selection.cancelCalls, cancelCount, "旧选择收尾不能关闭新的覆盖层")
        XCTAssertTrue(selection.pending)
        XCTAssertNotNil(freshFirst.image)
        XCTAssertNotNil(freshSecond.image)
        selection.finish(CGRect(x: 520, y: 20, width: 100, height: 50), displayID: other.id)
        await waitUntil { self.images.count == 1 }
        XCTAssertNil(freshFirst.image)
        XCTAssertNil(freshSecond.image)
        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertEqual(selection.pendingCount, 0)
        XCTAssertEqual(capture.pendingCount, 0)
    }

    func testPermissionRevokedAfterSuccessfulCaptureReleasesPartialPreparation() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        let first = frozen()
        let second = frozen(other)
        await begin(coordinator)
        await waitUntil { self.capture.calls.count == 2 }
        capture.authorized = false
        capture.finish(call: 1, with: first)
        await waitUntil { !self.outcomes.isEmpty }
        capture.finish(call: 2, with: second)
        await waitUntil { second.image == nil }
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])
        XCTAssertEqual(capture.calls, [display, other])
        XCTAssertEqual(selection.calls, 0)
        XCTAssertNil(first.image)
        XCTAssertNil(second.image)
    }

    func testPermissionRevokedWhileSecondCaptureReturnsSuccessfulPixelsClearsAll() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        let first = frozen()
        let second = frozen(other)
        await begin(coordinator)
        await waitUntil { self.capture.calls.count == 2 }
        capture.finish(call: 1, with: first)
        await settle()
        capture.authorized = false
        capture.finish(call: 2, with: second)
        await waitUntil { !self.outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])
        XCTAssertNil(first.image)
        XCTAssertNil(second.image)
        XCTAssertEqual(selection.calls, 0)
    }

    func testReplacementWhileSecondCaptureHangsCannotCloseFreshSelection() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        for lateSuccess in [true, false] {
            let oldCall = capture.calls.count + 1
            let oldFirst = frozen()
            await begin(coordinator, call: oldCall)
            await waitUntil { self.capture.calls.count == oldCall + 1 }
            capture.finish(call: oldCall, with: oldFirst)
            await settle()
            coordinator.selectAndTranslate()
            XCTAssertNil(oldFirst.image)
            let freshFirst = frozen()
            let freshSecond = frozen(other, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1))
            await waitUntil { self.capture.calls.count >= oldCall + 3 }
            capture.finish(call: oldCall + 2, with: freshFirst)
            capture.finish(call: oldCall + 3, with: freshSecond)
            await waitUntil { self.selection.pending }
            let cancelCount = selection.cancelCalls
            let late = lateSuccess ? frozen(other) : nil
            capture.finish(call: oldCall + 1, with: late)
            if let late { await waitUntil { late.image == nil } } else { await settle() }
            XCTAssertEqual(selection.cancelCalls, cancelCount, "旧结果收尾不能拆新框选")
            XCTAssertTrue(selection.pending)
            XCTAssertNotNil(freshFirst.image)
            XCTAssertNotNil(freshSecond.image)
            XCTAssertTrue(outcomes.isEmpty)
            selection.finish(CGRect(x: 520, y: 20, width: 100, height: 50), displayID: other.id)
            let imageCount = lateSuccess ? 1 : 2
            await waitUntil { self.images.count == imageCount }
            XCTAssertNil(freshFirst.image)
            XCTAssertNil(freshSecond.image)
        }
        XCTAssertEqual(capture.pendingCount, 0, "所有可控续体必须收尾")
    }

    func testLateSelectionSuccessOrCancellationCannotReplaceOrCloseNewSelection() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        selection.retainCancelledContinuations = true
        let coordinator = coordinator()
        for lateSuccess in [true, false] {
            let oldFirst = frozen()
            let oldSecond = frozen(other)
            await selectAll(coordinator, screens: [oldFirst, oldSecond])
            let oldSelectionCall = selection.calls
            let freshFirst = frozen()
            let freshSecond = frozen(other, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1))
            await selectAll(coordinator, screens: [freshFirst, freshSecond])
            XCTAssertNil(oldFirst.image)
            XCTAssertNil(oldSecond.image)
            let cancelCount = selection.cancelCalls
            selection.finish(lateSuccess ? rect : nil, call: oldSelectionCall)
            await settle()
            XCTAssertEqual(selection.cancelCalls, cancelCount)
            XCTAssertTrue(selection.pending)
            XCTAssertTrue(images.count == (lateSuccess ? 0 : 1))
            XCTAssertTrue(outcomes.isEmpty)
            selection.finish(CGRect(x: 520, y: 20, width: 100, height: 50), displayID: other.id)
            await waitUntil { self.images.count == (lateSuccess ? 1 : 2) }
            XCTAssertNil(freshFirst.image)
            XCTAssertNil(freshSecond.image)
        }
        XCTAssertEqual(selection.pendingCount, 0)
    }

    func testGateFailureAfterPartialPreparationReleasesFirstAndLateSecond() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        for disabled in [true, false] {
            enabled = true
            capture.authorized = true
            let firstCall = capture.calls.count + 1
            let first = frozen()
            await begin(coordinator, call: firstCall)
            await waitUntil { self.capture.calls.count == firstCall + 1 }
            capture.finish(call: firstCall, with: first)
            await settle()
            if disabled { enabled = false } else { capture.authorized = false }
            coordinator.selectAndTranslate()
            XCTAssertNil(first.image)
            let second = frozen(other)
            capture.finish(call: firstCall + 1, with: second)
            await waitUntil { second.image == nil }
            XCTAssertEqual(selection.calls, 0)
            XCTAssertTrue(images.isEmpty)
        }
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])
        XCTAssertEqual(capture.pendingCount, 0)
    }

    func testPermissionRevokedBeforeConfirmationPreventsImagePresentation() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        let first = frozen()
        let second = frozen(other)
        await selectAll(coordinator, screens: [first, second])
        capture.authorized = false
        selection.finish(CGRect(x: 520, y: 20, width: 100, height: 50), displayID: other.id)
        await waitUntil { !self.outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])
        XCTAssertNil(first.image)
        XCTAssertNil(second.image)
        XCTAssertTrue(images.isEmpty)
    }

    func testCapturedIdentityMismatchAndReleasedPixelsRejectWholePreparation() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        for wrongIdentity in [true, false] {
            let firstCall = capture.calls.count + 1
            let first = frozen()
            let rejected = frozen(wrongIdentity ? display : other)
            if !wrongIdentity { rejected.releasePixels() }
            await begin(coordinator, call: firstCall)
            capture.finish(call: firstCall, with: first)
            await waitUntil { self.capture.calls.count == firstCall + 1 }
            capture.finish(call: firstCall + 1, with: rejected)
            await waitUntil { self.outcomes.count == (wrongIdentity ? 1 : 2) }
            XCTAssertNil(first.image)
            XCTAssertNil(rejected.image)
            XCTAssertEqual(selection.calls, 0)
        }
        XCTAssertEqual(outcomes, [.failed(.screenCaptureFailed(nil)), .failed(.screenCaptureFailed(nil))])
    }

    func testUnselectedDisplayChangesDuringPreparationCancelEveryScreen() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        let changed = CaptureDisplay(id: other.id, frame: other.frame.offsetBy(dx: 50, dy: -300), scale: 1)
        let coordinator = coordinator()
        for notify in [true, false] {
            layout = [display, other]
            let firstCall = capture.calls.count + 1
            let first = frozen()
            let late = frozen(other)
            await begin(coordinator, call: firstCall)
            await waitUntil { self.capture.calls.count == firstCall + 1 }
            capture.finish(call: firstCall, with: first)
            await settle()
            layout = [display, changed]
            if notify {
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
                XCTAssertNil(first.image, "任意屏幕变化都应同步清理已取得底图")
            }
            capture.finish(call: firstCall + 1, with: late)
            await waitUntil { late.image == nil && first.image == nil }
            XCTAssertEqual(selection.calls, 0)
            XCTAssertTrue(images.isEmpty)
        }
        XCTAssertEqual(outcomes, Array(repeating: .failed(.screenCaptureFailed("显示器已变更，请重新截图")), count: 2))
    }

    func testUnselectedDisplayDisconnectOrScaleChangeCancelsAllFrozenScreens() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        let coordinator = coordinator()
        for disconnect in [true, false] {
            layout = [display, other]
            let first = frozen()
            let second = frozen(other)
            await selectAll(coordinator, screens: [first, second])
            layout = disconnect ? [display] : [display, CaptureDisplay(id: other.id, frame: other.frame, scale: 1)]
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            XCTAssertNil(first.image)
            XCTAssertNil(second.image)
            XCTAssertFalse(selection.pending)
            XCTAssertTrue(images.isEmpty)
        }
        XCTAssertEqual(outcomes, Array(repeating: .failed(.screenCaptureFailed("显示器已变更，请重新截图")), count: 2))
    }

    func testReturnedDisplayIdentityAndGlobalBoundsMustAgree() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        for result in [
            RegionSelection(displayID: 99, globalRect: rect),
            RegionSelection(displayID: other.id, globalRect: rect), // A 矩形不能套在 B 图上。
            RegionSelection(displayID: display.id, globalRect: CGRect(x: 390, y: 20, width: 200, height: 30)),
            RegionSelection(displayID: display.id, globalRect: CGRect(x: CGFloat.nan, y: 20, width: 100, height: 30))
        ] {
            let first = frozen()
            let second = frozen(other)
            await selectAll(coordinator, screens: [first, second])
            selection.finish(result.globalRect, displayID: result.displayID)
            await waitUntil { first.image == nil && second.image == nil }
            XCTAssertTrue(images.isEmpty)
        }
        XCTAssertEqual(outcomes, Array(repeating: .failed(.screenCaptureFailed("选区越界或裁图失败，请重新截图")), count: 4))
        XCTAssertEqual(capture.calls.count, 8, "拒绝输入也不应重新截图")
    }

    func testUnauthorizedAndDisabledTriggersNeverCapture() {
        let coordinator = coordinator()
        capture.authorized = false
        coordinator.selectAndTranslate()
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])
        enabled = false
        coordinator.selectAndTranslate()
        XCTAssertTrue(capture.calls.isEmpty)
        XCTAssertEqual(selection.calls, 0)
    }

    func testEmptyLayoutReportsWhySelectionCannotBegin() async {
        layout = []
        let coordinator = coordinator()
        coordinator.selectAndTranslate()
        await settle()
        XCTAssertTrue(capture.calls.isEmpty)
        XCTAssertEqual(selection.calls, 0)
        XCTAssertEqual(outcomes, [.failed(.screenCaptureFailed("没有可用显示器，请重新截图"))])
    }

    func testCaptureFailureDoesNotShowOverlay() async {
        let coordinator = coordinator()
        await begin(coordinator)
        capture.finish(call: 1, with: nil)
        await waitUntil { !self.outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.failed(.screenCaptureFailed(nil))])
        XCTAssertEqual(selection.calls, 0)
    }

    func testPermissionRevokedDuringCaptureShowsPermissionGuidance() async {
        let coordinator = coordinator()
        await begin(coordinator)
        capture.authorized = false
        capture.finish(call: 1, with: nil)
        await waitUntil { !self.outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])
        XCTAssertEqual(selection.calls, 0)
    }

    func testSelectionUsesFrozenContentAndDoesNotRecapture() async throws {
        let coordinator = coordinator()
        let screen = frozen(color: .red)
        let pixels = WeakBox(screen.image)
        await select(coordinator, screen: screen)
        // 源画面此时变蓝：只有第二次捕获才会取得它，确认须仍为红色。
        capture.nextColor = .blue
        selection.finish(rect)
        await waitUntil { self.images.count == 1 }
        XCTAssertEqual(capture.calls, [display])
        XCTAssertEqual(frames, [rect])
        let cropped = images[0]
        XCTAssertEqual(cropped.pixelSize, CGSize(width: 100, height: 50))
        let independentCGImage = try XCTUnwrap(cropped.cgImage, "裁图后应直接持有独立 CGImage")
        XCTAssertEqual(independentCGImage.width, 100)
        XCTAssertEqual(independentCGImage.height, 50)
        XCTAssertNil(screen.image)
        XCTAssertNil(pixels.value, "确认后底图像素释放，选区位图独立")
        let firstPNG = cropped.pngData
        XCTAssertFalse(firstPNG.isEmpty, "首次访问 pngData 应惰性编码出非空 PNG 字节")
        XCTAssertEqual(cropped.pngData, firstPNG, "后续访问 pngData 应返回缓存的同一份 PNG 数据")
        XCTAssertEqual(cropped.base64Encoded, firstPNG.base64EncodedString())
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: firstPNG))
        let color = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(color.redComponent, 1, accuracy: 0.01)
        XCTAssertEqual(color.blueComponent, 0, accuracy: 0.01)
        cropped.releasePixels()
        XCTAssertNil(cropped.cgImage, "releasePixels 后应清空独立 CGImage")
        XCTAssertTrue(cropped.pngData.isEmpty, "releasePixels 后应清空已缓存的 PNG 字节")
    }

    func testPointPixelMappingUsesEachFrozenImageAcrossAllDisplayDirectionsAndMixedScale() async throws {
        let coordinator = coordinator()
        let scenarios: [(CGRect, CGFloat, CGSize, CGSize)] = [
            (CGRect(x: -120, y: 0, width: 120, height: 100), 1, CGSize(width: 120, height: 100), CGSize(width: 20, height: 10)),
            (CGRect(x: 0, y: 300, width: 120, height: 100), 2, CGSize(width: 240, height: 200), CGSize(width: 40, height: 20)),
            (CGRect(x: 0, y: -100, width: 120, height: 100), 2, CGSize(width: 300, height: 250), CGSize(width: 50, height: 25)),
            (CGRect(x: 400, y: 0, width: 120, height: 100), 1, CGSize(width: 180, height: 150), CGSize(width: 30, height: 15))
        ]
        for (index, scenario) in scenarios.enumerated() {
            let (frame, scale, pixels, expected) = scenario
            let target = CaptureDisplay(id: 2, frame: frame, scale: scale)
            layout = [display, target]
            let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(NSColor.red.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height / 2))
            context.setFillColor(NSColor.blue.cgColor)
            context.fill(CGRect(x: 0, y: pixels.height / 2, width: pixels.width, height: pixels.height / 2))
            let screen = FrozenScreen(display: target, image: context.makeImage()!)
            let first = frozen()
            await selectAll(coordinator, screens: [first, screen])
            let selected = CGRect(x: frame.minX + 10, y: frame.minY + 10, width: 20, height: 10)
            selection.finish(selected, displayID: target.id)
            await waitUntil { self.images.count == index + 1 }
            let result = try XCTUnwrap(images.last)
            XCTAssertEqual(result.pixelSize, expected, "实际图像尺寸与点范围决定换算；不能借主屏高度或标称缩放")
            try assertColor(result, red: 1, blue: 0)
            XCTAssertEqual(frames.last, selected)
            XCTAssertEqual(Array(capture.calls.suffix(2)), [display, target])
            XCTAssertNil(first.image)
            XCTAssertNil(screen.image)
        }
    }

    func testNativeFrozenPixelsOnlyDownscaleFinalSessionImage() async throws {
        let target = CaptureDisplay(id: 2, frame: CGRect(x: 400, y: -1200, width: 1600, height: 1200), scale: 2)
        layout = [display, target]
        let coordinator = coordinator()
        let screen = frozen(target)
        XCTAssertEqual(screen.image?.width, 3200)
        await selectAll(coordinator, screens: [frozen(), screen])
        selection.finish(target.frame, displayID: target.id)
        await waitUntil { self.images.count == 1 }
        XCTAssertEqual(images[0].pixelSize, CGSize(width: 2048, height: 1536))
        XCTAssertEqual(frames, [target.frame])
        XCTAssertNil(screen.image)
    }

    func testNewTriggerClearsOldSelectionBeforeCheckingPermission() async {
        let coordinator = coordinator()
        let screen = frozen()
        await select(coordinator, screen: screen)
        capture.authorized = false
        coordinator.selectAndTranslate()
        XCTAssertNil(screen.image)
        XCTAssertFalse(selection.pending)
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])
        XCTAssertEqual(capture.calls.count, 1)
    }

    func testDisabledRetriggerClearsSelection() async {
        let coordinator = coordinator()
        let screen = frozen()
        await select(coordinator, screen: screen)
        enabled = false
        coordinator.selectAndTranslate()
        XCTAssertNil(screen.image)
        XCTAssertFalse(selection.pending)
        XCTAssertTrue(outcomes.isEmpty)
    }

    func testLateCaptureSuccessAndFailureCannotReplaceFreshResult() async {
        for lateSuccess in [true, false] {
            let coordinator = coordinator()
            let first = capture.calls.count + 1
            await begin(coordinator, call: first)
            coordinator.selectAndTranslate()
            await waitUntil { self.capture.calls.count == first + 1 }
            capture.finish(call: first + 1, with: frozen())
            await waitUntil { self.selection.pending }
            selection.finish(rect)
            await waitUntil { self.images.count == (lateSuccess ? 1 : 2) }
            let old = lateSuccess ? frozen() : nil
            capture.finish(call: first, with: old)
            await settle()
            XCTAssertNil(old?.image)
            XCTAssertTrue(outcomes.isEmpty)
            XCTAssertEqual(images.count, lateSuccess ? 1 : 2)
        }
    }

    func testGateFailureInvalidatesPendingCapture() async {
        for disabled in [true, false] {
            let coordinator = coordinator()
            enabled = true; capture.authorized = true
            let call = capture.calls.count + 1
            await begin(coordinator, call: call)
            if disabled { enabled = false } else { capture.authorized = false }
            coordinator.selectAndTranslate()
            let late = frozen()
            capture.finish(call: call, with: late)
            await waitUntil { late.image == nil }
            XCTAssertEqual(selection.calls, 0)
            XCTAssertTrue(images.isEmpty)
        }
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])
    }

    func testDisplayChangeCancelsSelectionAndPendingCapture() async {
        let coordinator = coordinator()
        let screen = frozen()
        await select(coordinator, screen: screen)
        layout = [CaptureDisplay(id: 1, frame: display.frame, scale: 2)]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertNil(screen.image)
        XCTAssertFalse(selection.pending)
        XCTAssertEqual(outcomes, [.failed(.screenCaptureFailed("显示器已变更，请重新截图"))])
        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 2 }
        layout = []
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let late = frozen()
        capture.finish(call: 2, with: late)
        await waitUntil { late.image == nil }
        XCTAssertEqual(outcomes.count, 2)
        XCTAssertTrue(images.isEmpty)
    }

    func testLayoutMismatchAfterCaptureCancelsEvenBeforeNotification() async {
        let coordinator = coordinator()
        await begin(coordinator)
        layout = [CaptureDisplay(id: 1, frame: display.frame.offsetBy(dx: -400, dy: 300), scale: 1)]
        let screen = frozen()
        capture.finish(call: 1, with: screen)
        await waitUntil { !self.outcomes.isEmpty }
        XCTAssertNil(screen.image)
        XCTAssertEqual(selection.calls, 0)
    }

    func testTooSmallAndOutOfBoundsSelectionsNeverPresentAnImage() async {
        let coordinator = coordinator()
        for (index, rect) in [CGRect(x: 0, y: 0, width: 5, height: 80),
                              CGRect(x: 395, y: 20, width: 10, height: 10)].enumerated() {
            let screen = frozen()
            await select(coordinator, screen: screen, call: index + 1)
            selection.finish(rect)
            await waitUntil { screen.image == nil }
            XCTAssertTrue(images.isEmpty)
        }
        XCTAssertEqual(outcomes.count, 1, "过小取消，越界拒绝并说明失败")
    }

    func testSupersededCaptureDisplaysReleasesOldPixelsWithoutAffectingNewTransaction() async {
        let coordinator = coordinator()
        let first = frozen()
        let second = frozen(color: .blue)

        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 1 }

        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 2 }

        capture.finish(call: 1, with: first)
        await waitUntil { first.image == nil }
        XCTAssertEqual(selection.calls, 0)

        capture.finish(call: 2, with: second)
        await waitUntil { self.selection.calls == 1 }
        selection.finish(nil)
        await waitUntil { second.image == nil }
    }

    func testMultiDisplayFreezeRunsConcurrentlyAndPreservesLayoutOrderOutOfOrder() async {
        let other = CaptureDisplay(id: 2, frame: CGRect(x: 500, y: 0, width: 300, height: 200), scale: 2)
        layout = [display, other]
        let coordinator = coordinator()
        let first = frozen()
        let second = frozen(other, color: NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1))

        coordinator.selectAndTranslate()
        await waitUntil { self.capture.calls.count == 2 }
        XCTAssertEqual(capture.calls, [display, other], "两屏应并发发起捕获，不等待第一屏完成")
        XCTAssertEqual(selection.calls, 0)

        capture.finish(call: 2, with: second)
        await settle()
        XCTAssertEqual(selection.calls, 0)
        capture.finish(call: 1, with: first)
        await waitUntil { self.selection.calls == 1 }
        XCTAssertEqual(selection.receivedScreens.last?.map(\.display), [display, other], "乱序返回后仍按 layout 顺序交付覆盖层")

        selection.finish(nil)
        await waitUntil { first.image == nil && second.image == nil }
    }

    func testSelectAndTranslatePreWarmsOnlyWhenGatesPass() async {
        let preWarm = ScreenshotPreWarmStub()
        let coordinator = coordinator(preWarm: preWarm)

        enabled = false
        coordinator.selectAndTranslate()
        XCTAssertEqual(preWarm.calls, 0)

        enabled = true
        capture.authorized = false
        coordinator.selectAndTranslate()
        XCTAssertEqual(preWarm.calls, 0)

        capture.authorized = true
        let screen = frozen()
        await select(coordinator, screen: screen)
        XCTAssertEqual(preWarm.calls, 1)
        selection.finish(nil)
        await waitUntil { screen.image == nil }
    }
}

@MainActor
private final class ScreenshotPreWarmStub: ConnectionPreWarmPort {
    var calls = 0
    func preWarm() { calls += 1 }
}

@MainActor
final class FrozenSelectionStub: RegionSelectPort {
    var calls = 0
    var cancelCalls = 0
    var retainCancelledContinuations = false
    private var currentCall: Int?
    private var continuations: [Int: CheckedContinuation<RegionSelection?, Never>] = [:]
    var pending: Bool { currentCall.map { continuations[$0] != nil } ?? false }
    var pendingCount: Int { continuations.count }
    var receivedScreens: [[FrozenScreen]] = []
    func selectRegion(in screens: [FrozenScreen]) async -> RegionSelection? {
        calls += 1
        receivedScreens.append(screens)
        currentCall = calls
        let call = calls
        return await withCheckedContinuation { continuations[call] = $0 }
    }
    func finish(_ rect: CGRect?, displayID: CGDirectDisplayID = 1, call: Int? = nil) {
        guard let call = call ?? currentCall else { return }
        let pending = continuations.removeValue(forKey: call)
        if currentCall == call { currentCall = nil }
        pending?.resume(returning: rect.map { RegionSelection(displayID: displayID, globalRect: $0) })
    }
    func cancelSelection() {
        cancelCalls += 1
        if retainCancelledContinuations { currentCall = nil } else { finish(nil) }
    }
    func showLockedRegion(
        _ rect: CGRect,
        on display: CaptureDisplay,
        onMove: @escaping (CGRect) -> Void,
        onClose: @escaping () -> Void
    ) {}
    func hideLockedRegion() {}
}

extension ScreenCapturePort {
    func captureDisplays(_ layout: [CaptureDisplay]) async -> [FrozenScreen]? { nil }
}

@MainActor
final class FrozenCaptureStub: ScreenCapturePort {
    @MainActor
    private final class Batch {
        let layout: [CaptureDisplay]
        let callRange: ClosedRange<Int>
        var screens: [Int: FrozenScreen] = [:]
        var finished = false
        var continuation: CheckedContinuation<[FrozenScreen]?, Never>?

        init(layout: [CaptureDisplay], callRange: ClosedRange<Int>) {
            self.layout = layout
            self.callRange = callRange
        }

        func failAndResume() {
            screens.values.forEach { $0.releasePixels() }
            screens.removeAll()
            finished = true
            let pending = continuation
            continuation = nil
            pending?.resume(returning: nil)
        }
    }

    var authorized = true
    var nextColor: NSColor?
    var calls: [CaptureDisplay] = []
    private var batches: [Batch] = []
    private var unresolvedCalls: Set<Int> = []
    var pendingCount: Int { unresolvedCalls.count }
    func isAuthorized() -> Bool { authorized }

    func captureDisplays(_ layout: [CaptureDisplay]) async -> [FrozenScreen]? {
        let start = calls.count + 1
        calls.append(contentsOf: layout)
        if let nextColor {
            return layout.map { display in
                let context = CGContext(data: nil, width: Int(display.frame.width * display.scale),
                    height: Int(display.frame.height * display.scale), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.setFillColor(nextColor.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
                return FrozenScreen(display: display, image: context.makeImage()!)
            }
        }
        guard !layout.isEmpty else { return [] }
        let range = start...(start + layout.count - 1)
        let batch = Batch(layout: layout, callRange: range)
        batches.append(batch)
        range.forEach { unresolvedCalls.insert($0) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if batch.finished {
                    continuation.resume(returning: nil)
                } else {
                    batch.continuation = continuation
                }
            }
        } onCancel: {
            if Thread.isMainThread {
                MainActor.assumeIsolated { batch.failAndResume() }
            } else {
                Task { @MainActor in batch.failAndResume() }
            }
        }
    }

    func finish(call: Int, with screen: FrozenScreen?) {
        unresolvedCalls.remove(call)
        guard let batch = batches.first(where: { $0.callRange.contains(call) }) else {
            screen?.releasePixels()
            return
        }
        let index = call - batch.callRange.lowerBound
        guard !batch.finished else {
            screen?.releasePixels()
            return
        }
        guard authorized, let screen, screen.display == batch.layout[index], screen.image != nil else {
            screen?.releasePixels()
            batch.failAndResume()
            return
        }
        batch.screens[index] = screen
        if batch.screens.count == batch.layout.count {
            batch.finished = true
            let ordered = batch.layout.indices.compactMap { batch.screens[$0] }
            let pending = batch.continuation
            batch.continuation = nil
            pending?.resume(returning: ordered)
        }
    }
}

final class ScreenshotTranslationProbe: TranslationPort, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedCalls = 0
    private var recordedTexts: [String] = []
    private var recordedImages: [CapturedImage] = []
    var texts: [String] { lock.lock(); defer { lock.unlock() }; return recordedTexts }
    var images: [CapturedImage] { lock.lock(); defer { lock.unlock() }; return recordedImages }
    var calls: Int { lock.lock(); defer { lock.unlock() }; return recordedCalls }
    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        lock.lock(); recordedCalls += 1; recordedTexts.append(text); lock.unlock()
        return LLMStream { $0.yield(.text("frozen translation")); $0.finish() }
    }
    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        lock.lock(); recordedCalls += 1; recordedImages.append(image); lock.unlock()
        return LLMStream { $0.yield(.text("frozen translation")); $0.finish() }
    }
}
