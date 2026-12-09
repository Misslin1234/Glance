import AppKit
import XCTest
@testable import Glance

/// 自动触发路径协调器：验证只用无障碍接口（ADR-0002）、开关、隐藏时机、点「译」取词。
@MainActor
final class HintBarCoordinatorTests: XCTestCase {
    private var accessibility: MockAX!
    private var forced: MockForced!
    private var hintBar: MockHintBar!
    private var preWarm: MockPreWarm!
    private var presented: [CaptureOutcome]!
    private var presentedActions: [HintAction]!
    private var presentedOrigins: [PanelAppearOrigin]!
    private var enabled: Bool!
    private var monitor: MouseGestureMonitor!
    private var coordinator: HintBarCoordinator!
    private var capture: CaptureCoordinator!

    private func makeCoordinator(
        confirmDelay: TimeInterval = 0.3,
        dismissGrace: TimeInterval = 0.05,
        currentMouseLocation: (() -> NSPoint)? = nil,
        customActions: @escaping () -> [CustomActionConfig] = { [] },
        detectLanguage: @escaping (String) -> DetectedLanguage? = LocalLanguageDetector.detect
    ) {
        accessibility = MockAX()
        forced = MockForced()
        hintBar = MockHintBar()
        preWarm = MockPreWarm()
        monitor = MouseGestureMonitor()
        presented = []
        presentedActions = []
        presentedOrigins = []
        enabled = true
        let capture = CaptureCoordinator(
            accessibility: accessibility,
            forced: forced,
            isEnabled: { [weak self] in self?.enabled ?? false },
            present: { [weak self] outcome, action, origin in
                self?.presented.append(outcome)
                self?.presentedActions.append(action)
                self?.presentedOrigins.append(origin)
            }
        )
        coordinator = HintBarCoordinator(
            accessibility: accessibility,
            capture: capture,
            hintBar: hintBar,
            monitor: monitor,
            preWarm: preWarm,
            detectLanguage: detectLanguage,
            settings: { LLMSettings(customActions: customActions()) },
            isEnabled: { [weak self] in self?.enabled ?? false },
            currentMouseLocation: currentMouseLocation,
            confirmDelay: confirmDelay,
            dismissGrace: dismissGrace
        )
        self.capture = capture
    }

    /// 拖选 → 无障碍读到达标文本 → 弹提示条；验证阶段绝不强制取词。
    func testDragSelectVerifiedShowsHintBar() async {
        makeCoordinator()
        accessibility.selection = CapturedSelection(text: "  hello  ", frame: NSRect(x: 40, y: 60, width: 80, height: 16))
        coordinator.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: false)
        coordinator.globalMouseUp(at: CGPoint(x: 200, y: 60))
        await coordinator.awaitSettled()

        XCTAssertTrue(hintBar.isShown, "验证落定后应弹条")
        XCTAssertEqual(hintBar.lastSelectionFrame, NSRect(x: 40, y: 60, width: 80, height: 16))
        XCTAssertEqual(forced.captureCallCount, 0, "验证阶段绝不模拟 ⌘C（ADR-0002）")
        XCTAssertEqual(accessibility.readAttempts, [1], "首读命中不再重读")
        XCTAssertTrue(presented.isEmpty, "未点「译」不应出译文")
    }

    /// 双击经确认延迟后验证。
    func testDoubleClickVerifiesAfterConfirmDelay() async {
        makeCoordinator(confirmDelay: 0.05)
        accessibility.selection = CapturedSelection(text: "word", frame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false)
        coordinator.globalMouseUp(at: CGPoint(x: 55, y: 60))
        XCTAssertFalse(hintBar.isShown, "确认延迟内不弹")

        await coordinator.awaitSettled()
        XCTAssertTrue(hintBar.isShown, "确认计时落定并验证完成后弹条")
        XCTAssertNil(hintBar.lastSelectionFrame, "无选区坐标时提示条贴鼠标")
    }

    /// 选中不足最小字符数（2）：不弹。验证确实读过一次、走到「不弹」终态——
    /// 任务完成替代定长睡眠的缺席证明（工单 #33）；
    /// 确认计时缩短到 0.05 只为提速，落定等待与墙钟无关。
    func testShortSelectionDoesNotShow() async {
        makeCoordinator(confirmDelay: 0.05)
        accessibility.selection = CapturedSelection(text: "x", frame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 2, shiftModified: false)
        coordinator.globalMouseUp(at: CGPoint(x: 45, y: 60))
        await coordinator.awaitSettled()
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 1, "验证确实读过一次")
        XCTAssertFalse(hintBar.isShown, "连击确认并验证走完后，短文本终态＝不弹")
    }

    /// 空选中：不弹。
    func testEmptySelectionDoesNotShow() async {
        makeCoordinator()
        accessibility.selection = CapturedSelection(text: "   ", frame: nil)
        triggerSingleShiftClick()
        await coordinator.awaitSettled()
        XCTAssertFalse(hintBar.isShown, "验证落定后空选区终态＝不弹")
    }

    /// 读取资格否决（工单 #49，与取词管线共用门禁）：不读、不预热、不弹条——
    /// 三种否决共用提示条侧的静默路径；判定本身由 ReadEligibilityTests 盖住。
    func testDeniedEligibilitySkipsReadPrewarmAndBar() async {
        let denials: [(trusted: Bool, secureInput: Bool, focusedIsSecure: Bool)] = [
            (false, false, false),
            (true, true, false),
            (true, false, true),
        ]
        for d in denials {
            makeCoordinator()
            accessibility.trusted = d.trusted
            accessibility.secureInput = d.secureInput
            accessibility.focusedIsSecure = d.focusedIsSecure
            triggerSingleShiftClick()
            await coordinator.awaitSettled()
            XCTAssertEqual(accessibility.readSelectedTextCallCount, 0)
            XCTAssertEqual(preWarm.callCount, 0)
            XCTAssertFalse(hintBar.isShown)
        }
    }

    /// 总开关关闭：手势不进入验证。
    func testDisabledSkipsEverything() {
        makeCoordinator()
        enabled = false
        triggerSingleShiftClick()
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 0)
        XCTAssertFalse(hintBar.isShown)
    }

    /// 鼠标移出热区进入宽限（误滑容错，工单 #65）：宽限内不隐藏，计时落定后隐藏；
    /// 热区内移动不启动宽限。
    func testMouseLeavingHotZoneHidesAfterGrace() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: NSRect(x: 100, y: 200, width: 80, height: 16))

        coordinator.mouseMoved(to: CGPoint(x: 140, y: 210))
        XCTAssertTrue(hintBar.isShown, "热区内移动不启动宽限")

        coordinator.mouseMoved(to: CGPoint(x: 900, y: 700))
        XCTAssertTrue(hintBar.isShown, "宽限内保持显示（误滑容错）")
        await coordinator.awaitSettled()
        XCTAssertFalse(hintBar.isShown, "宽限计时落定后隐藏")
    }

    /// 宽限内移回热区即取消隐藏。
    func testMouseReenteringHotZoneCancelsGrace() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)

        coordinator.mouseMoved(to: CGPoint(x: 900, y: 700))
        coordinator.mouseMoved(to: CGPoint(x: 140, y: 210))
        await coordinator.awaitSettled()
        XCTAssertTrue(hintBar.isShown, "宽限内移回即取消隐藏")
    }

    /// 区外连续移动不续命宽限：宽限从首次移出起算，按时隐藏（防条赖着不走）。
    func testMovingOutsideDoesNotExtendGrace() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)

        coordinator.mouseMoved(to: CGPoint(x: 900, y: 700))
        try await Task.sleep(for: .milliseconds(30))
        coordinator.mouseMoved(to: CGPoint(x: 910, y: 710))
        await coordinator.awaitSettled()
        XCTAssertFalse(hintBar.isShown, "区外抖动不重置宽限")
    }

    /// 宽限计时中走立即隐藏路径（滚动/新按下/条外点击/点动作）：即时隐藏，不等宽限。
    func testImmediateHidePathsCancelGrace() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)

        coordinator.mouseMoved(to: CGPoint(x: 900, y: 700))
        coordinator.scrolled()
        XCTAssertFalse(hintBar.isShown, "立即路径不等宽限")
        await coordinator.awaitSettled()
    }

    /// 滚动立即隐藏。
    func testScrollHides() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)
        coordinator.scrolled()
        XCTAssertFalse(hintBar.isShown)
    }

    /// 其他 App 按下（新选择开始）：立即隐藏当前提示条。
    func testNewGlobalMouseDownHides() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 300, y: 300), clickCount: 1, shiftModified: false)
        XCTAssertFalse(hintBar.isShown)
    }

    /// 本 App 面板外按下隐藏；「译」按钮（条内）按下不隐藏。
    func testLocalMouseDownOutsideBarHides() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)

        coordinator.localMouseDown(at: CGPoint(x: 10, y: 10))
        XCTAssertFalse(hintBar.isShown)

        try await showHint(selectionFrame: nil)
        coordinator.localMouseDown(at: hintBar.barFrame!.center)
        XCTAssertTrue(hintBar.isShown, "条内点击留给动作组按钮")
    }

    /// 点「译」：直接复用验证取得的文本，不再重读、绝不强制取词（呈现为同步路径）。
    func testTranslateReusesVerifiedText() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)

        coordinator.perform(.translate)

        XCTAssertEqual(presented, [.captured(CapturedText(text: "hello world", method: .accessibility))])
        XCTAssertEqual(presentedActions, [.translate])
        XCTAssertFalse(hintBar.isShown)
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 0, "复用验证文本，不二次读取")
        XCTAssertEqual(forced.captureCallCount, 0, "已有验证文本，不需要强制取词")
    }

    /// 点「释」经动作组回调路由：与「译」共享同一次验证取得的文本（工单 #11）。
    func testExplainActionRoutesViaHintBarCallback() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)

        hintBar.onAction?(.explain)

        XCTAssertEqual(presented, [.captured(CapturedText(text: "hello world", method: .accessibility))])
        XCTAssertEqual(presentedActions, [.explain], "「释」动作原样路由到呈现闭包")
        XCTAssertFalse(hintBar.isShown)
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 0, "两动作共享验证文本，不二次读取")
        XCTAssertEqual(forced.captureCallCount, 0, "点「释」同样不触发强制取词")
    }

    /// 自定义动作（工单 #15/#40）：已配置时随验证传给提示条出键（至多三条）；未配置传空数组。
    func testCustomActionPassedToHintBar() async throws {
        let config = CustomActionConfig(name: "语法检查", prompt: "Check the grammar of the text.")
        makeCoordinator(customActions: { [config] })
        try await showHint(selectionFrame: nil)

        XCTAssertEqual(hintBar.lastCustomActions, [config], "已配置的自定义动作传给提示条")

        makeCoordinator()
        accessibility.selection = CapturedSelection(text: "hello world", frame: nil)
        triggerSingleShiftClick()
        await coordinator.awaitSettled()
        XCTAssertTrue(hintBar.isShown)
        XCTAssertEqual(hintBar.lastCustomActions, [], "未配置时提示条只有「译」「释」两键")
    }

    /// 点自定义键经动作组回调路由：同一验证文本、同一管线（工单 #15）；内嵌配置快照原样透传（工单 #31）。
    func testCustomActionRoutesViaHintBarCallback() async throws {
        let config = CustomActionConfig(name: "语法检查", prompt: "Check the grammar of the text.")
        makeCoordinator(customActions: { [config] })
        try await showHint(selectionFrame: nil)

        hintBar.onAction?(.custom(config))

        XCTAssertEqual(presented, [.captured(CapturedText(text: "hello world", method: .accessibility))])
        XCTAssertEqual(presentedActions, [.custom(config)])
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 0, "自定义动作同样复用验证文本")
    }

    /// 验证文本异常缺位（ADR-0032）：仅撤条返回，绝不降级跑取词管线或发送 ⌘C。
    func testActionWithoutVerifiedTextHidesBarAndNeverRunsPipeline() async {
        makeCoordinator()
        accessibility.selection = nil
        forced.capturedText = "clipboard text"
        coordinator.perform(.explain)
        await capture.awaitSettled()

        XCTAssertFalse(hintBar.isShown)
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 0)
        XCTAssertEqual(forced.captureCallCount, 0, "提示条异常缺位时绝不触发 ⌘C 强制取词")
        XCTAssertTrue(presented.isEmpty)
        XCTAssertTrue(presentedActions.isEmpty)
    }

    /// 在途验证被新按下作废：慢返回不再弹条（单击后不出现提示条）。
    func testStaleVerificationDoesNotShowAfterNewMouseDown() async {
        makeCoordinator()
        accessibility.selection = CapturedSelection(text: "hello world", frame: nil)
        accessibility.readDelay = .milliseconds(150)
        triggerSingleShiftClick()
        coordinator.globalMouseDown(at: CGPoint(x: 300, y: 300), clickCount: 1, shiftModified: false)
        await coordinator.awaitSettled()

        XCTAssertFalse(hintBar.isShown, "验证已被新按下作废，慢返回不弹条")
    }

    /// 进入验证即触发划字预热（工单 #13）：每次验证都转交，节流由预热器自理。
    func testVerifyTriggersPreWarm() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)

        XCTAssertEqual(preWarm.callCount, 1)

        // 第二次划选：协调器照常转交（窗口节流是预热器的职责）
        accessibility.selection = CapturedSelection(text: "another", frame: nil)
        triggerSingleShiftClick()
        await coordinator.awaitSettled()
        XCTAssertEqual(preWarm.callCount, 2)
    }

    /// 总开关关闭不进入验证、不预热（工单 #49 后 isEnabled 仍是协调器自己的入口偏好；
    /// 读取资格否决不预热已由 testDeniedEligibilitySkipsReadPrewarmAndBar 盖住）。
    func testDisabledBlocksPreWarm() {
        makeCoordinator()
        enabled = false
        triggerSingleShiftClick()
        XCTAssertEqual(preWarm.callCount, 0)
    }

    /// 按下即预开无障碍树（工单 #17）：Chromium 树构建利用拖选时间窗；关闭时不预开。
    func testMouseDownPreparesAccessibilityTree() {
        makeCoordinator()
        coordinator.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: false)
        XCTAssertEqual(accessibility.prepareCallCount, 1)

        enabled = false
        coordinator.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: false)
        XCTAssertEqual(accessibility.prepareCallCount, 1, "总开关关闭不预开")
    }

    /// 首读 nil（Chromium 树没赶上松手）→ 短延迟重试命中，条照常弹出（工单 #17）。
    func testVerificationRetriesAfterFirstMiss() async {
        makeCoordinator()
        accessibility.missFirstRead = true
        accessibility.selection = CapturedSelection(text: "hello world", frame: nil)
        triggerSingleShiftClick()
        await coordinator.awaitSettled()

        XCTAssertTrue(hintBar.isShown, "重试命中后弹条")
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 2, "首读落空后重试一次")
    }

    /// 前两次尚未就绪：旧的两读上限会漏掉第三次才可读取的选区。
    func testSelectionBecomingAvailableOnThirdReadShowsBarAndStops() async {
        makeCoordinator()
        accessibility.missedReads = 2
        accessibility.selection = CapturedSelection(text: "late selection", frame: nil)
        triggerSingleShiftClick()
        await coordinator.awaitSettled()

        XCTAssertTrue(hintBar.isShown)
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 3)
        XCTAssertEqual(accessibility.readAttempts, [1, 2, 3], "每次读取携带实际序号供诊断")
        XCTAssertEqual(forced.captureCallCount, 0)
    }

    func testPersistentMissStopsAtFourReadsWithoutForcedCapture() async {
        makeCoordinator()
        triggerSingleShiftClick()
        await coordinator.awaitSettled()

        XCTAssertEqual(accessibility.readSelectedTextCallCount, 4)
        XCTAssertFalse(hintBar.isShown)
        XCTAssertEqual(forced.captureCallCount, 0)
    }

    func testNewMouseDownAfterMissStopsFurtherReads() async {
        makeCoordinator()
        accessibility.onRead = { [weak self] in
            self?.coordinator.globalMouseDown(at: CGPoint(x: 300, y: 300), clickCount: 1, shiftModified: false)
        }
        triggerSingleShiftClick()
        await coordinator.awaitSettled()

        XCTAssertEqual(accessibility.readSelectedTextCallCount, 1)
        XCTAssertFalse(hintBar.isShown)
    }

    func testSecurityChangeAfterMissStopsFurtherReads() async {
        makeCoordinator()
        accessibility.onRead = { [weak self] in self?.accessibility.secureInput = true }
        triggerSingleShiftClick()
        await coordinator.awaitSettled()

        XCTAssertEqual(accessibility.readSelectedTextCallCount, 1)
        XCTAssertFalse(hintBar.isShown)
        XCTAssertEqual(forced.captureCallCount, 0)
    }

    func testDisablingAfterMissStopsFurtherReads() async {
        makeCoordinator()
        accessibility.onRead = { [weak self] in self?.enabled = false }
        triggerSingleShiftClick()
        await coordinator.awaitSettled()

        XCTAssertEqual(accessibility.readSelectedTextCallCount, 1)
        XCTAssertFalse(hintBar.isShown)
    }

    func testReselectingSameTextCannotReusePreviousVerifiedSelection() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: nil)
        coordinator.scrolled()
        accessibility.selection = nil
        triggerSingleShiftClick()
        await coordinator.awaitSettled()

        XCTAssertFalse(hintBar.isShown, "接口持续落空时不能猜测仍选中了旧文本")
        XCTAssertEqual(forced.captureCallCount, 0)
    }

    /// 环境随提示条按需装拆（工单 #22）：空闲不装；弹出装上（移动/滚动自动隐藏的输入源）；
    /// 移出热区的宽限内仍装着（要听移回，工单 #65），落定隐藏才卸——条没显示时这些回调
    /// 全部空转，常驻只会白耗主线程唤醒。
    func testAmbientMonitorsFollowHintBarLifetime() async throws {
        makeCoordinator()
        XCTAssertFalse(monitor.isAmbientActive, "空闲不装环境组")

        try await showHint(selectionFrame: nil)
        XCTAssertTrue(monitor.isAmbientActive, "提示条显示期间装着")

        coordinator.mouseMoved(to: CGPoint(x: 900, y: 700))
        XCTAssertTrue(hintBar.isShown, "宽限内保持显示")
        XCTAssertTrue(monitor.isAmbientActive, "宽限内环境组仍装着（要听移回）")
        await coordinator.awaitSettled()
        XCTAssertFalse(hintBar.isShown, "宽限落定后隐藏")
        XCTAssertFalse(monitor.isAmbientActive, "隐藏后卸下，进程恢复静默")
    }

    /// 五条隐藏路径（滚动 / 新按下 / 条外点击 / 移出热区 / 点动作）全部卸环境组，
    /// 不留「条没了监视器还在」的悬挂。
    func testAllHidePathsStopAmbient() async throws {
        makeCoordinator()

        try await showHint(selectionFrame: nil)
        coordinator.scrolled()
        XCTAssertFalse(monitor.isAmbientActive, "滚动隐藏即卸")

        try await showHint(selectionFrame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 300, y: 300), clickCount: 1, shiftModified: false)
        XCTAssertFalse(monitor.isAmbientActive, "新选择按下隐藏即卸")

        try await showHint(selectionFrame: nil)
        coordinator.localMouseDown(at: CGPoint(x: 10, y: 10))
        XCTAssertFalse(monitor.isAmbientActive, "条外点击隐藏即卸")

        try await showHint(selectionFrame: nil)
        hintBar.onAction?(.translate)
        XCTAssertFalse(presented.isEmpty, "点「译」同步呈现验证文本")
        XCTAssertFalse(monitor.isAmbientActive, "点动作隐藏即卸")
    }

    /// 验证不弹条（空选中）时不装环境组：装/卸同步只在弹条路径发生。
    func testFailedVerificationDoesNotInstallAmbient() async {
        makeCoordinator()
        accessibility.selection = nil
        triggerSingleShiftClick()
        await coordinator.awaitSettled()
        XCTAssertFalse(hintBar.isShown)
        XCTAssertFalse(monitor.isAmbientActive, "没弹条就不装")
    }

    func testUnstartedMonitorTracksAmbientLifecycleWithoutInstallingHostEventMonitors() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: CGRect(x: 120, y: 240, width: 80, height: 18))
        XCTAssertFalse(monitor.isStarted)
        XCTAssertTrue(monitor.isAmbientActive)
        XCTAssertFalse(monitor.hasLiveAmbientMonitors, "未调用 start() 的单元测试不向宿主注册真滚轮/移动监视器（工单 #80）")

        coordinator.scrolled()
        XCTAssertFalse(monitor.isAmbientActive)
        XCTAssertFalse(monitor.hasLiveAmbientMonitors)

        try await showHint(selectionFrame: CGRect(x: 120, y: 240, width: 80, height: 18))
        XCTAssertTrue(monitor.isAmbientActive)
        XCTAssertFalse(monitor.hasLiveAmbientMonitors)
        monitor.start()
        defer { monitor.stop() }
        XCTAssertTrue(monitor.isStarted)
        XCTAssertTrue(monitor.isAmbientActive)
        XCTAssertTrue(monitor.hasLiveAmbientMonitors)
    }

    /// 提示条弹出期预跑本机语言识别（工单 #99）：验证通过即预热缓存，点击「译」发起自动方向翻译时直接复用识别结果；
    /// 短文本或空文本不触发语言识别。
    func testVerificationPreDetectsLanguageForHintBarAndAutoDirectionTranslation() async {
        var preDetectedTexts: [String] = []
        makeCoordinator(detectLanguage: { text in
            preDetectedTexts.append(text)
            return LocalLanguageDetector.detect(text)
        })

        // 1. 短选区不弹条，也不预识别语言
        accessibility.selection = CapturedSelection(text: "x", frame: nil)
        triggerSingleShiftClick()
        await coordinator.awaitSettled()
        XCTAssertTrue(preDetectedTexts.isEmpty)

        // 2. 有效选区验证通过弹出提示条时，尚未点击「译」即完成语言预识别
        accessibility.selection = CapturedSelection(text: "  Hello from Glance hint bar  ", frame: nil)
        triggerSingleShiftClick()
        await coordinator.awaitSettled()
        XCTAssertTrue(hintBar.isShown)
        XCTAssertEqual(preDetectedTexts, ["Hello from Glance hint bar"], "提示条弹出时即对规整后的已验证文本预跑语言识别")

        // 3. 点击「译」进入自动方向译文会话时直接命中缓存的识别结果
        var settings = LLMSettings()
        settings.automaticallySelectTargetLanguage = true
        settings.targetLanguage = .english
        let session = TranslationSession(
            service: NoopTranslationPort(),
            settings: { settings },
            deltaFlushInterval: 0
        )
        coordinator.perform(.translate)
        guard case .captured(let captured)? = presented.first else {
            return XCTFail("点击「译」应产出已验证文本")
        }
        session.translate(captured.text, action: .translate)
        XCTAssertEqual(session.phase?.detectedLanguage?.languageCode, "en")
        XCTAssertEqual(session.phase?.targetLanguage, .simplifiedChinese, "英文原文在自动方向下应直接根据识别结果译为简体中文")

        preDetectedTexts.removeAll()
        let longSelection = String(repeating: "a", count: HintBarCoordinator.maxPreDetectCharacters + 1)
        accessibility.selection = CapturedSelection(text: longSelection, frame: nil)
        triggerSingleShiftClick()
        await coordinator.awaitSettled()
        XCTAssertTrue(hintBar.isShown)
        XCTAssertTrue(preDetectedTexts.isEmpty, "超过预识别阈值的超长选区不在弹条瞬间同步扫描")
    }

    func testActionHandoffForwardsAnchorRectAndStandardHidesUseStandardReason() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: NSRect(x: 160, y: 260, width: 90, height: 18))
        let expectedBarFrame = try XCTUnwrap(hintBar.barFrame)

        hintBar.onAction?(.translate)

        XCTAssertEqual(hintBar.dismissReasons.last, .actionHandoff)
        XCTAssertEqual(presentedOrigins, [.anchorRect(expectedBarFrame)])
        XCTAssertEqual(presentedActions, [.translate])

        try await showHint(selectionFrame: nil)
        coordinator.scrolled()
        XCTAssertEqual(hintBar.dismissReasons.last, .standard)

        try await showHint(selectionFrame: nil)
        coordinator.localMouseDown(at: CGPoint(x: 10, y: 10))
        XCTAssertEqual(hintBar.dismissReasons.last, .standard)

        try await showHint(selectionFrame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 300, y: 300), clickCount: 1, shiftModified: false)
        XCTAssertEqual(hintBar.dismissReasons.last, .standard)

        try await showHint(selectionFrame: nil)
        coordinator.disable()
        XCTAssertEqual(hintBar.dismissReasons.last, .standard)

        try await showHint(selectionFrame: nil)
        coordinator.mouseMoved(to: CGPoint(x: 900, y: 700))
        await coordinator.awaitSettled()
        XCTAssertEqual(hintBar.dismissReasons.last, .standard)

        coordinator.perform(.explain)
        XCTAssertEqual(hintBar.dismissReasons.last, .standard)
        XCTAssertEqual(presentedOrigins.count, 1)
    }

    func testDoubleClickPreReadsAXAndPreWarmsBeforeConfirmTimeoutWithoutShowingBarEarly() async {
        makeCoordinator(confirmDelay: 0.12)
        accessibility.selection = CapturedSelection(text: "speculative", frame: NSRect(x: 10, y: 20, width: 60, height: 16))
        coordinator.globalMouseDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false)
        coordinator.globalMouseUp(at: CGPoint(x: 52, y: 60))

        await waitUntil { self.accessibility.readSelectedTextCallCount == 1 }
        XCTAssertEqual(preWarm.callCount, 1, "双击抬起应立即预热连接")
        XCTAssertFalse(hintBar.isShown, "确认窗口内不得提前弹出提示条")
        XCTAssertFalse(monitor.isAmbientActive, "未弹条前不得提前挂载环境监视器")

        await coordinator.awaitSettled()
        XCTAssertTrue(hintBar.isShown, "确认超时后应立即展示预读结果")
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 1, "确认超时复用预读结果，不再二次读取 AX")
        XCTAssertEqual(preWarm.callCount, 1)
        coordinator.perform(.translate)
        XCTAssertEqual(presented, [.captured(CapturedText(text: "speculative", method: .accessibility, frame: NSRect(x: 10, y: 20, width: 60, height: 16)))])
    }

    func testDoubleClickInFlightAXReadRevealsWithoutRestartingAfterConfirmTimeout() async {
        makeCoordinator(confirmDelay: 0.03)
        accessibility.selection = CapturedSelection(text: "slow word", frame: nil)
        accessibility.readDelay = .milliseconds(90)
        coordinator.globalMouseDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false)
        coordinator.globalMouseUp(at: CGPoint(x: 52, y: 60))

        await coordinator.awaitSettled()
        XCTAssertTrue(hintBar.isShown)
        XCTAssertEqual(accessibility.readSelectedTextCallCount, 1, "确认超时遇到在途预读应复用而非重启")
    }

    func testTripleClickCancelsTentativeDoubleClickAndShowsImmediatelyWithoutConfirmDelay() async {
        makeCoordinator(confirmDelay: 5.0)
        accessibility.selection = CapturedSelection(text: "word", frame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false)
        coordinator.globalMouseUp(at: CGPoint(x: 52, y: 60))
        await waitUntil { self.accessibility.readSelectedTextCallCount == 1 }
        XCTAssertFalse(hintBar.isShown)

        accessibility.selection = CapturedSelection(text: "full paragraph line", frame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 51, y: 60), clickCount: 3, shiftModified: false)
        coordinator.globalMouseUp(at: CGPoint(x: 52, y: 60))
        await coordinator.awaitSettled()

        XCTAssertTrue(hintBar.isShown, "三击抬起应 0ms 立即验证并弹条，不等 5s 确认延迟")
        coordinator.perform(.translate)
        XCTAssertEqual(presented, [.captured(CapturedText(text: "full paragraph line", method: .accessibility))])
    }

    func testDoubleClickTentativeReadCancelledByScrollNeverShowsBar() async {
        makeCoordinator(confirmDelay: 0.05)
        accessibility.selection = CapturedSelection(text: "scrolled away", frame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false)
        coordinator.globalMouseUp(at: CGPoint(x: 52, y: 60))
        await waitUntil { self.accessibility.readSelectedTextCallCount == 1 }
        coordinator.scrolled()
        try? await Task.sleep(for: .milliseconds(80))
        await coordinator.awaitSettled()
        XCTAssertFalse(hintBar.isShown)
    }

    func testSharedArbiterPreservesTranslateSpeculationAndCancelsOnExplainCustomAndExternalIntent() async {
        let sharedArbiter = IntentArbiter()
        let ax = MockAX()
        let forcedPort = MockForced()
        let bar = MockHintBar()
        let warmer = MockPreWarm()
        var events: [String] = []
        let speculator = MockSpeculator(onEvent: { events.append($0) })
        let sharedCapture = CaptureCoordinator(
            accessibility: ax,
            forced: forcedPort,
            arbiter: sharedArbiter,
            isEnabled: { true },
            present: { _, action, _ in
                events.append("present:\(action.title)")
            }
        )
        let sharedHint = HintBarCoordinator(
            accessibility: ax,
            capture: sharedCapture,
            hintBar: bar,
            monitor: MouseGestureMonitor(),
            arbiter: sharedArbiter,
            preWarm: warmer,
            speculator: speculator,
            isEnabled: { true }
        )

        func showSelection(_ text: String) async {
            ax.selection = CapturedSelection(text: text, frame: nil)
            sharedHint.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: true)
            sharedHint.globalMouseUp(at: CGPoint(x: 41, y: 61))
            await sharedHint.awaitSettled()
            XCTAssertTrue(bar.isShown)
        }

        await showSelection("hello speculation")
        events.removeAll()
        sharedHint.perform(.translate)
        XCTAssertEqual(events, ["present:译"], "共享仲裁器下点击「译」不得在呈现前取消预译")
        XCTAssertEqual(bar.dismissReasons.last, .actionHandoff)

        await showSelection("explain target")
        events.removeAll()
        sharedHint.perform(.explain)
        XCTAssertEqual(events, ["cancel", "present:释"])
        XCTAssertEqual(bar.dismissReasons.last, .actionHandoff)

        await showSelection("custom target")
        events.removeAll()
        sharedHint.perform(.custom(CustomActionConfig(name: "润色", prompt: "Polish")))
        XCTAssertEqual(events, ["cancel", "present:润色"])

        await showSelection("hotkey competes")
        events.removeAll()
        sharedCapture.capture()
        XCTAssertFalse(bar.isShown)
        XCTAssertEqual(events, ["cancel"], "外部热键竞争意图必须立即取消预译并收起提示条")
        await sharedCapture.awaitSettled()
    }

    func testDoubleClickCursorMovedOutsideHotZoneStartsGraceDismissalImmediately() async {
        var liveMouse = NSPoint(x: 150, y: 250)
        makeCoordinator(confirmDelay: 0.04, dismissGrace: 0.06, currentMouseLocation: { liveMouse })
        accessibility.selection = CapturedSelection(text: "delayed word", frame: NSRect(x: 120, y: 240, width: 60, height: 18))

        coordinator.globalMouseDown(at: CGPoint(x: 150, y: 250), clickCount: 2, shiftModified: false)
        coordinator.globalMouseUp(at: CGPoint(x: 150, y: 250))
        liveMouse = NSPoint(x: 900, y: 900)
        await waitUntil({ self.hintBar.isShown }, timeout: 0.5)
        XCTAssertTrue(hintBar.isShown)
        let dismissesBeforeGrace = hintBar.dismissReasons.count

        await coordinator.awaitSettled()
        XCTAssertFalse(hintBar.isShown, "双击延迟期间光标移出热区时，弹条后应立即启动宽限期并自动收起")
        XCTAssertEqual(hintBar.dismissReasons.count, dismissesBeforeGrace + 1)
        XCTAssertEqual(hintBar.dismissReasons.last, .standard)
    }

    func testDismissInteractionHidesHintBarImmediately() async throws {
        makeCoordinator()
        try await showHint(selectionFrame: NSRect(x: 120, y: 240, width: 60, height: 18))
        XCTAssertTrue(hintBar.isShown)
        monitor.onDismissInteraction?()
        XCTAssertFalse(hintBar.isShown, "右键点击、按键或切换应用等交互应立即收起提示条")
    }

    func testSelfActivationDoesNotDismissHintBarOrDropTranslateAndExplainActions() async throws {
        makeCoordinator(currentMouseLocation: { NSPoint(x: 220, y: 316) })
        monitor.start()
        defer { monitor.stop() }

        try await showHint(selectionFrame: nil)
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: NSWorkspace.shared,
            userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]
        )
        XCTAssertTrue(hintBar.isShown)
        hintBar.onAction?(.translate)
        XCTAssertEqual(presented, [.captured(CapturedText(text: "hello world", method: .accessibility))])
        XCTAssertEqual(presentedActions, [.translate])

        try await showHint(selectionFrame: nil)
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: NSWorkspace.shared,
            userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]
        )
        XCTAssertTrue(hintBar.isShown)
        hintBar.onAction?(.explain)
        XCTAssertEqual(presented.count, 2)
        XCTAssertEqual(presentedActions, [.translate, .explain])
    }

    func testExternalApplicationActivationAndSpaceChangeDismissHintBar() async throws {
        makeCoordinator(currentMouseLocation: { NSPoint(x: 220, y: 316) })
        monitor.start()
        defer { monitor.stop() }

        let externalApp = try XCTUnwrap(
            NSWorkspace.shared.runningApplications.first {
                $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
            }
        )

        try await showHint(selectionFrame: nil)
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: NSWorkspace.shared,
            userInfo: [NSWorkspace.applicationUserInfoKey: externalApp]
        )
        XCTAssertFalse(hintBar.isShown)

        try await showHint(selectionFrame: nil)
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: NSWorkspace.shared
        )
        XCTAssertFalse(hintBar.isShown)
    }

    // MARK: - 驱动辅助

    /// shift 单击：抬起即触发验证（不必等连击延迟）。
    private func triggerSingleShiftClick() {
        coordinator.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: true)
        coordinator.globalMouseUp(at: CGPoint(x: 41, y: 61))
    }

    /// 弹出提示条的公共前置：shift 单击 + 无障碍命中；落定后必须已弹条（前置即断言）。
    private func showHint(selectionFrame: CGRect?) async throws {
        accessibility.selection = CapturedSelection(text: "hello world", frame: selectionFrame)
        triggerSingleShiftClick()
        await coordinator.awaitSettled()
        XCTAssertTrue(hintBar.isShown, "前置失败：验证落定后应弹出提示条")
        forced.captureCallCount = 0
        accessibility.readSelectedTextCallCount = 0
    }

}

/// 无障碍端口替身。
@MainActor
private final class MockAX: TestAccessibilityCaptureAdapter {
    var trusted = true
    var secureInput = false
    var focusedIsSecure = false
    var selection: CapturedSelection?
    /// 模拟慢 App：读取前的延迟。
    var readDelay: Duration?
    /// 模拟 Chromium 树没赶上：首次读取返回 nil，重试路径用。
    var missFirstRead = false
    var missedReads = 0
    var onRead: (() -> Void)?
    var readAttempts: [Int] = []
    var readSelectedTextCallCount = 0
    var prepareCallCount = 0

    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { trusted }
    func isSecureInputEnabled() -> Bool { secureInput }
    func focusedFieldIsSecure() -> Bool { focusedIsSecure }
    func prepareAccessibilityTree() {
        prepareCallCount += 1
    }

    func readSelectedText() async -> CapturedSelection? {
        readSelectedTextCallCount += 1
        onRead?()
        if let readDelay {
            try? await Task.sleep(for: readDelay)
        }
        if (missFirstRead && readSelectedTextCallCount == 1) || readSelectedTextCallCount <= missedReads {
            return nil
        }
        return selection
    }

    func readSelectedText(attempt: Int) async -> CapturedSelection? {
        readAttempts.append(attempt)
        return await readSelectedText()
    }
}

/// 强制取词端口替身。
@MainActor
private final class MockForced: ForcedCapturePort {
    var capturedText: String?
    var captureCallCount = 0

    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome {
        captureCallCount += 1
        return ForcedCaptureOutcome(conclusion: capturedText.map(ForcedCaptureConclusion.text) ?? .noText)
    }
}

/// 预热端口替身：只记调用次数（发出与节流在 ConnectionPreWarmerTests 断言）。
@MainActor
private final class MockPreWarm: ConnectionPreWarmPort {
    private(set) var callCount = 0

    func preWarm() {
        callCount += 1
    }
}

/// 提示条替身：记录显示与隐藏；保存动作组回调供测试直驱（模拟点「译」「释」「自定义」）。
@MainActor
private final class MockHintBar: HintBarPresenting {
    private(set) var isShown = false
    private(set) var lastSelectionFrame: CGRect?
    private(set) var lastCustomActions: [CustomActionConfig] = []
    var configuredBarFrame: CGRect? = CGRect(x: 200, y: 300, width: 44, height: 32)
    var barFrame: CGRect? { isShown ? configuredBarFrame : nil }
    private(set) var currentHotZone: CGRect? = CGRect(x: 100, y: 200, width: 300, height: 300)
    private(set) var onAction: ((HintAction) -> Void)?
    private(set) var dismissReasons: [HintBarDismissReason] = []

    func show(selectionFrame: CGRect?, mouse: NSPoint, customActions: [CustomActionConfig], onAction: @escaping (HintAction) -> Void) {
        isShown = true
        lastSelectionFrame = selectionFrame
        lastCustomActions = customActions
        self.onAction = onAction
    }

    func dismiss() {
        dismiss(reason: .standard)
    }

    func dismiss(reason: HintBarDismissReason) {
        dismissReasons.append(reason)
        isShown = false
        lastSelectionFrame = nil
        lastCustomActions = []
        onAction = nil
    }
}

private extension CGRect {
    var center: CGPoint {
        CGPoint(x: midX, y: midY)
    }
}

private struct NoopTranslationPort: TranslationPort {
    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        LLMStream { $0.finish() }
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        LLMStream { $0.finish() }
    }
}

@MainActor
private final class MockSpeculator: TranslationSpeculating {
    private let onEvent: (String) -> Void

    init(onEvent: @escaping (String) -> Void) {
        self.onEvent = onEvent
    }

    func beginSpeculation(for captured: CapturedText, settings: LLMSettings) {
        onEvent("begin:\(captured.text)")
    }

    func cancelSpeculation() {
        onEvent("cancel")
    }
}
