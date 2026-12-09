import AppKit
import XCTest
@testable import Glance

/// 跨路径最新主动意图仲裁（ADR-0032 修订 ADR-0017）：真协调器 × 共享仲裁器。
/// 验证主动翻译意图（热键、已验证呈现、截图、输入翻译）到达时统一作废其余在飞事务、
/// 拆散在飞截图框选遮罩（但保留已按 D 锁定的区域边框）并收起提示条。
@MainActor
final class IntentArbiterCrossPathTests: XCTestCase {
    // MARK: - 热键取词在飞 × 截图触发

    /// 热键取词在飞时触发截图：截图收走在飞热键的作数牌，旧热键仍完成剪贴板恢复但其迟到结果不呈现。
    func testScreenshotDuringHotkeyCaptureInvalidatesLateHotkeyAndRestores() async {
        let world = CrossPathWorld()
        world.hotkeyTrigger()
        await waitUntil { world.forced.calls == 1 }

        world.screenshotTrigger()
        await waitUntil { world.regionSelect.calls == 1 }
        world.regionSelect.fulfill(CrossPathWorld.rect)
        await waitUntil { world.presentedImages.count == 1 }
        XCTAssertTrue(world.capture.isCapturing, "热键取词被截图顶替后仍保持忙占用直到剪贴板恢复完成")

        world.forced.finish("late hotkey text")
        await waitUntil { !world.capture.isCapturing }
        XCTAssertTrue(world.presented.isEmpty, "迟到的旧热键结果已被新截图作废，不再顶掉截图面板")
    }

    /// 截图框选在飞时触发热键：立即拆散截图框选遮罩，仅呈现热键结果。
    func testHotkeyDuringScreenshotTearsDownSelection() async {
        let world = CrossPathWorld()
        world.forced.immediateText = "hotkey text"
        world.screenshotTrigger()
        await waitUntil { world.regionSelect.calls == 1 }

        world.hotkeyTrigger()
        await waitUntil { world.presented.count == 1 }
        XCTAssertEqual(world.regionSelect.cancelCalls, 1, "新热键立即拆散在飞截图框选遮罩")
        XCTAssertTrue(world.presentedImages.isEmpty, "被拆散的截图不呈现")
        XCTAssertEqual(
            world.presented,
            [.captured(CapturedText(text: "hotkey text", method: .forced))]
        )
    }

    // MARK: - 已验证文本 / 输入翻译 × 在飞截图与 D 锁定区域

    /// 提示条已验证呈现立即拆散在飞截图框选遮罩。
    func testVerifiedPresentTearsDownInFlightScreenshot() async {
        let world = CrossPathWorld()
        world.screenshotTrigger()
        await waitUntil { world.regionSelect.calls == 1 }

        let verified = CapturedText(text: "verified text", method: .accessibility)
        world.capture.presentVerified(verified, action: .explain)
        XCTAssertEqual(world.presented, [.captured(verified)], "已验证文本同步呈现")
        XCTAssertEqual(world.regionSelect.cancelCalls, 1, "已验证文本立即拆散在飞截图框选遮罩")
        XCTAssertTrue(world.presentedImages.isEmpty)
    }

    /// 普通文字翻译（热键、提示条、输入翻译）只拆散在飞框选遮罩，保留已按 D 锁定的截图区域边框。
    func testTextIntentsPreserveLockedScreenshotRegionWhileDisableUnlocksIt() async {
        let world = CrossPathWorld()
        world.screenshotTrigger()
        await waitUntil { world.regionSelect.calls == 1 }
        world.regionSelect.fulfillSelection(
            RegionSelection(displayID: CrossPathWorld.display.id, globalRect: CrossPathWorld.rect, action: .lock)
        )
        await waitUntil { world.screenshot.isRegionLocked }

        let verified = CapturedText(text: "verified text", method: .accessibility)
        world.capture.presentVerified(verified, action: .translate)
        XCTAssertTrue(world.screenshot.isRegionLocked, "提示条翻译保留已锁定的 D 截图边框")

        world.arbiter.arbitrate(.inputTranslation)
        XCTAssertTrue(world.screenshot.isRegionLocked, "输入翻译保留已锁定的 D 截图边框")

        world.forced.immediateText = "hotkey text"
        world.hotkeyTrigger()
        await waitUntil { world.presented.count == 2 }
        XCTAssertTrue(world.screenshot.isRegionLocked, "兜底热键翻译保留已锁定的 D 截图边框")

        world.appState.isEnabled = false
        XCTAssertFalse(world.screenshot.isRegionLocked, "关闭总开关时解除 D 截图区域锁定")
    }

    // MARK: - 主动意图 × 在飞验证与已显示提示条

    /// 热键触发作废在飞验证：验证慢返回后不再弹出提示条。
    func testHotkeyInvalidatesInFlightVerificationSoBarNeverShows() async {
        let world = CrossPathWorld()
        world.ax.suspendReadCount = 1  // 验证的那次读挂起；热键的读照常返回
        world.forced.immediateText = "hotkey text"
        world.gestureSelect()
        await waitUntil { world.ax.reads == 1 }

        world.hotkeyTrigger()
        await waitUntil { world.presented.count == 1 }
        XCTAssertFalse(world.hintBar.isShown)

        world.ax.fulfill(CapturedSelection(text: "slow selection", frame: nil))
        await world.hint.awaitSettled()
        XCTAssertFalse(world.hintBar.isShown, "热键已作废在飞验证，慢返回不再弹出提示条")
    }

    /// 提示条已显示时，触发热键、截图、输入翻译或关闭总开关均立即收起提示条。
    func testActiveIntentsAndDisableDismissShownHintBar() async {
        for trigger in ["hotkey", "screenshot", "input", "disable"] {
            let world = CrossPathWorld()
            world.ax.selection = CapturedSelection(text: "selected text", frame: nil)
            world.gestureSelect()
            await world.hint.awaitSettled()
            XCTAssertTrue(world.hintBar.isShown, "前置：提示条已显示 (\(trigger))")

            switch trigger {
            case "hotkey":
                world.forced.immediateText = "hotkey text"
                world.hotkeyTrigger()
            case "screenshot":
                world.screenshotTrigger()
                world.regionSelect.cancelSelection()
            case "input":
                world.arbiter.arbitrate(.inputTranslation)
            default:
                world.appState.isEnabled = false
            }
            XCTAssertFalse(world.hintBar.isShown, "\(trigger) 应立即收起已显示的提示条")
        }
    }

    /// 双击或拖选按下期间触发主动意图或关闭总开关，须重置手势状态机，松开鼠标不再弹出提示条。
    func testActiveIntentOrDisableDuringGestureResetsRecognizerSoMouseUpDoesNotShowHintBar() async {
        let world = CrossPathWorld(confirmDelay: 0.02)
        world.ax.selection = CapturedSelection(text: "selected text", frame: nil)

        world.hint.globalMouseDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false)
        world.arbiter.arbitrate(.inputTranslation)
        world.hint.globalMouseUp(at: CGPoint(x: 52, y: 60))
        try? await Task.sleep(for: .milliseconds(40))
        await world.hint.awaitSettled()
        XCTAssertFalse(world.hintBar.isShown)

        world.hint.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: false)
        world.arbiter.arbitrate(.inputTranslation)
        world.hint.globalMouseUp(at: CGPoint(x: 200, y: 60))
        await world.hint.awaitSettled()
        XCTAssertFalse(world.hintBar.isShown)

        world.hint.globalMouseDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false)
        world.appState.isEnabled = false
        world.appState.isEnabled = true
        world.hint.globalMouseUp(at: CGPoint(x: 52, y: 60))
        try? await Task.sleep(for: .milliseconds(40))
        await world.hint.awaitSettled()
        XCTAssertFalse(world.hintBar.isShown)
    }

    /// D 锁定区域遇到屏幕参数变化通知时仅解除截图自身锁定，不作废在飞热键或已显示提示条。
    func testLockedDisplayChangeDoesNotInvalidateHotkeyOrHintBar() async {
        let world = CrossPathWorld()
        world.screenshotTrigger()
        await waitUntil { world.regionSelect.calls == 1 }
        world.regionSelect.fulfillSelection(
            RegionSelection(displayID: CrossPathWorld.display.id, globalRect: CrossPathWorld.rect, action: .lock)
        )
        await waitUntil { world.screenshot.isRegionLocked }

        world.ax.selection = nil
        world.hotkeyTrigger()
        await waitUntil { world.forced.calls == 1 }
        world.ax.selection = CapturedSelection(text: "selected text", frame: nil)
        world.gestureSelect()
        await world.hint.awaitSettled()
        XCTAssertTrue(world.hintBar.isShown)

        world.currentDisplays = [
            CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 800, height: 600), scale: 2)
        ]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertFalse(world.screenshot.isRegionLocked)
        XCTAssertTrue(world.hintBar.isShown)

        world.forced.finish("hotkey after screen change")
        await waitUntil { !world.capture.isCapturing }
        XCTAssertEqual(
            world.presented.last,
            .captured(CapturedText(text: "hotkey after screen change", method: .forced))
        )
    }

    /// 验证任务尚在重试睡眠（提示条未显示）时触发主动意图，须立即取消 verificationTask。
    func testActiveIntentCancelsVerificationTaskDuringRetrySleep() async {
        let world = CrossPathWorld()
        world.ax.selection = nil
        world.gestureSelect()
        await waitUntil { world.ax.reads == 1 }

        world.arbiter.arbitrate(.inputTranslation)
        try? await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(world.ax.reads, 1)
    }

    /// 总开关关闭期间的鼠标选词手势不记录状态也不启动确认计时，重开后不弹出提示条。
    func testMouseGestureWhileDisabledDoesNotShowHintBarAfterReenabling() async {
        let world = CrossPathWorld(confirmDelay: 0.03)
        world.ax.selection = CapturedSelection(text: "selected text", frame: nil)
        world.appState.isEnabled = false

        world.hint.globalMouseDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false)
        world.hint.globalMouseUp(at: CGPoint(x: 52, y: 60))
        world.appState.isEnabled = true

        try? await Task.sleep(for: .milliseconds(50))
        await world.hint.awaitSettled()
        XCTAssertFalse(world.hintBar.isShown)
    }

    /// 在飞截图框选期间关闭总开关，regionSelect.cancelSelection() 只调用一次。
    func testDisablingDuringActiveScreenshotSelectionCancelsRegionSelectOnce() async {
        let world = CrossPathWorld()
        world.screenshotTrigger()
        await waitUntil { world.regionSelect.calls == 1 }

        world.appState.isEnabled = false
        XCTAssertEqual(world.regionSelect.cancelCalls, 1)
    }
}

/// 交叉世界：三个真协调器共用一个仲裁器与总开关（复刻 GlanceApp 接线）。
@MainActor
private final class CrossPathWorld {
    static let display = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 1)
    static let rect = CGRect(x: 10, y: 20, width: 100, height: 50)

    let appState = AppState()
    let arbiter = IntentArbiter()
    let forced = SuspendedForcedStub()
    let regionSelect = RegionSelectStub()
    let screenCapture = ScreenCaptureStub()
    let ax = HangingAXStub()
    let hintBar = HintBarSpy()
    var currentDisplays: [CaptureDisplay] = [CrossPathWorld.display]
    var presented: [CaptureOutcome] = []
    var presentedImages: [CapturedImage] = []
    private(set) var capture: CaptureCoordinator!
    private(set) var screenshot: ScreenshotCoordinator!
    private(set) var hint: HintBarCoordinator!

    init(confirmDelay: TimeInterval = HintBarCoordinator.standardConfirmDelay) {
        capture = CaptureCoordinator(
            accessibility: ax,
            forced: forced,
            arbiter: arbiter,
            isEnabled: { [weak appState] in appState?.isEnabled ?? false },
            present: { [weak self] outcome, _ in self?.presented.append(outcome) }
        )
        screenshot = ScreenshotCoordinator(
            capture: screenCapture,
            regionSelect: regionSelect,
            arbiter: arbiter,
            isEnabled: { [weak appState] in appState?.isEnabled ?? false },
            displays: { [weak self] in self?.currentDisplays ?? [Self.display] },
            presentImage: { [weak self] image, _ in self?.presentedImages.append(image) },
            presentOutcome: { [weak self] in self?.presented.append($0) }
        )
        hint = HintBarCoordinator(
            accessibility: ax,
            capture: capture,
            hintBar: hintBar,
            arbiter: arbiter,
            preWarm: NoopPreWarm(),
            isEnabled: { [weak appState] in appState?.isEnabled ?? false },
            confirmDelay: confirmDelay
        )
        appState.onDisable = { [weak hint, weak screenshot, weak arbiter] in
            hint?.disable()
            screenshot?.unlockRegion()
            arbiter?.invalidate(.hotkeyCapture)
        }
    }

    func hotkeyTrigger() { capture.capture() }

    func screenshotTrigger() { screenshot.selectAndTranslate() }

    /// 拖选手势直驱（同 HintBarCoordinatorTests 的入口）。
    func gestureSelect() {
        hint.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: false)
        hint.globalMouseUp(at: CGPoint(x: 200, y: 60))
    }
}

@MainActor
private final class SuspendedForcedStub: ForcedCapturePort {
    /// 非空时立即返回该文本（热键路径要快速呈现的编排）；nil 时挂起等 finish。
    var immediateText: String?
    var calls = 0
    private var continuation: CheckedContinuation<ForcedCaptureConclusion, Never>?
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome {
        calls += 1
        if let immediateText { return ForcedCaptureOutcome(conclusion: .text(immediateText)) }
        return ForcedCaptureOutcome(conclusion: await withCheckedContinuation { continuation = $0 })
    }
    func finish(_ text: String?) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: text.map(ForcedCaptureConclusion.text) ?? .noText)
    }
}

@MainActor
private final class RegionSelectStub: RegionSelectPort {
    private(set) var calls = 0
    private(set) var cancelCalls = 0
    private var pending: [CheckedContinuation<RegionSelection?, Never>] = []
    func selectRegion(in screens: [FrozenScreen]) async -> RegionSelection? {
        calls += 1
        return await withCheckedContinuation { pending.append($0) }
    }
    func cancelSelection() {
        cancelCalls += 1
        while !pending.isEmpty { pending.removeFirst().resume(returning: nil) }
    }
    func fulfill(_ rect: CGRect?) {
        fulfillSelection(rect.map { RegionSelection(displayID: CrossPathWorld.display.id, globalRect: $0) })
    }
    func fulfillSelection(_ selection: RegionSelection?) {
        guard !pending.isEmpty else { return }
        pending.removeFirst().resume(returning: selection)
    }
    func showLockedRegion(
        _ rect: CGRect,
        on display: CaptureDisplay,
        onMove: @escaping (CGRect) -> Void,
        onClose: @escaping () -> Void
    ) {}
    func hideLockedRegion() {}
}

@MainActor
private final class ScreenCaptureStub: ScreenCapturePort {
    var authorized = true
    private(set) var regionCalls: [CGRect] = []
    func isAuthorized() -> Bool { authorized }
    func captureDisplays(_ layout: [CaptureDisplay]) async -> [FrozenScreen]? {
        layout.map { display in
            regionCalls.append(display.frame)
            let context = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return FrozenScreen(display: display, image: context.makeImage()!)
        }
    }
}

/// 挂起式无障碍读：前 `suspendReadCount` 次读挂起（编排「验证在飞」），其余立即返回
/// `selection`（热键管线的读不受编排影响）。
@MainActor
private final class HangingAXStub: TestAccessibilityCaptureAdapter {
    var trusted = true
    var suspendReadCount = 0
    /// 不挂起的读返回什么：nil 让热键管线走强制取词。
    var selection: CapturedSelection?
    private(set) var reads = 0
    private var pending: [CheckedContinuation<CapturedSelection?, Never>] = []
    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { trusted }
    func isSecureInputEnabled() -> Bool { false }
    func focusedFieldIsSecure() -> Bool { false }
    func prepareAccessibilityTree() {}
    func readSelectedText() async -> CapturedSelection? {
        reads += 1
        guard reads <= suspendReadCount else { return selection }
        return await withCheckedContinuation { pending.append($0) }
    }
    func fulfill(_ selection: CapturedSelection?) {
        guard !pending.isEmpty else { return }
        pending.removeFirst().resume(returning: selection)
    }
}

@MainActor
private final class HintBarSpy: HintBarPresenting {
    private(set) var isShown = false
    var barFrame: CGRect? { nil }
    var currentHotZone: CGRect? { nil }
    func show(selectionFrame: CGRect?, mouse: NSPoint, customActions: [CustomActionConfig], onAction: @escaping (HintAction) -> Void) {
        isShown = true
    }
    func dismiss() { isShown = false }
}

@MainActor
private final class NoopPreWarm: ConnectionPreWarmPort {
    func preWarm() {}
}
