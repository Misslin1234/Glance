import Carbon.HIToolbox
import XCTest
@testable import Glance

/// 兜底热键改键单入口 `rebind(_:)` 的行为契约（工单 #30）：
/// 校验 → 换绑 → 落盘绑成一步，任一步失败不落盘、保持原键。
@MainActor
final class HotkeyCoordinatorTests: XCTestCase {
    /// 换绑成功：新键注册、旧键注销、新键落盘，activeHotkey 指向新键。
    func testRebindSuccessRegistersPersistsAndSwapsOutOldKey() {
        let center = HotkeyRegistrationStub()
        var persisted: [Hotkey] = []
        let coordinator = makeCoordinator(center: center, persist: { persisted.append($0) })
        XCTAssertTrue(coordinator.rebind(.standard))
        let remapped = Hotkey(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(cmdKey | shiftKey))
        XCTAssertTrue(coordinator.rebind(remapped))
        XCTAssertEqual(center.registered, [.standard, remapped])
        XCTAssertEqual(center.unregistered, [.standard], "旧键在新键注册成功后注销")
        XCTAssertEqual(persisted, [.standard, remapped], "每次成功换绑都要落盘")
        XCTAssertEqual(coordinator.activeHotkey, remapped)
    }

    /// 注册冲突（被占用）：不落盘、保持原键，原键的注册也不许被碰（验收：activate 失败保持原状）。
    func testRebindConflictKeepsOriginalKeyAndSkipsPersist() {
        let center = HotkeyRegistrationStub()
        var persisted: [Hotkey] = []
        let coordinator = makeCoordinator(center: center, persist: { persisted.append($0) })
        XCTAssertTrue(coordinator.rebind(.standard))
        persisted.removeAll()

        center.succeeds = false
        let candidate = Hotkey(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(cmdKey | shiftKey))
        XCTAssertFalse(coordinator.rebind(candidate))
        XCTAssertTrue(persisted.isEmpty, "换绑失败不落盘")
        XCTAssertEqual(coordinator.activeHotkey, .standard, "保持原键")
        XCTAssertTrue(center.unregistered.isEmpty, "失败路径不得注销原键")
    }

    /// 无效组合（无修饰键）：rebind 自己挡住，不触注册层、不落盘。
    /// 注册端口是替身——有效性是热键值自身的属性，守卫必须在协调器这层。
    func testRebindRejectsInvalidCombinationWithoutTouchingRegistration() {
        let center = HotkeyRegistrationStub()
        var persisted: [Hotkey] = []
        let coordinator = makeCoordinator(center: center, persist: { persisted.append($0) })
        let bare = Hotkey(keyCode: UInt32(kVK_ANSI_G), modifiers: 0)
        XCTAssertFalse(bare.isValid)
        XCTAssertFalse(coordinator.rebind(bare))
        XCTAssertTrue(center.registered.isEmpty, "无效组合不应到达注册层")
        XCTAssertTrue(persisted.isEmpty, "无效组合不落盘")
        XCTAssertNil(coordinator.activeHotkey)
    }

    // MARK: - 截图取词热键槽位（工单 #28）

    func testScreenshotBindingSurvivesSetupAndReleasesWithHotkeyCoordinator() {
        let center = HotkeyRegistrationStub()
        var coordinator: HotkeyCoordinator? = makeCoordinator(center: center)
        weak var screenshotReference: ScreenshotCoordinator?
        var outcomes: [CaptureOutcome] = []

        // 与 App 一样在局部作用域装配，离开后只有生产绑定负责持有。
        func bind() {
            let screenshot = ScreenshotCoordinator(
                capture: UnauthorizedScreenshotStub(),
                regionSelect: UnusedRegionSelectStub(),
                presentImage: { _, _ in XCTFail("未授权不应截图") },
                presentOutcome: { outcomes.append($0) }
            )
            screenshotReference = screenshot
            coordinator?.bindScreenshot(screenshot)
        }
        bind()
        XCTAssertNotNil(screenshotReference)
        XCTAssertTrue(coordinator!.activateScreenshot(.screenshotStandard))
        center.onTrigger?(.screenshotStandard)
        XCTAssertEqual(outcomes, [.failed(.screenRecordingPermission)])

        coordinator = nil
        XCTAssertNil(screenshotReference, "热键协调器释放后截图协调器也应释放，不能形成循环引用")
    }

    /// 截图热键换绑：注册新键、注销旧键、落盘；触发按热键值路由到截图动作，不进取词。
    func testScreenshotRebindSwapsPersistsAndRoutes() async {
        let center = HotkeyRegistrationStub()
        var persisted: [Hotkey] = []
        let coordinator = makeCoordinator(center: center, persistScreenshot: { persisted.append($0) })
        XCTAssertTrue(coordinator.rebindScreenshot(.screenshotStandard))
        let remapped = Hotkey(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(cmdKey | shiftKey))
        XCTAssertTrue(coordinator.rebindScreenshot(remapped))
        XCTAssertEqual(center.registered, [.screenshotStandard, remapped])
        XCTAssertEqual(center.unregistered, [.screenshotStandard], "旧键在新键注册成功后注销")
        XCTAssertEqual(persisted, [.screenshotStandard, remapped], "每次成功换绑都要落盘")
        XCTAssertEqual(coordinator.activeScreenshotHotkey, remapped)

        // 触发路由：截图键 → 截图动作；兜底键 → 取词（present 被调用即证明走了取词路径）
        var screenshotFires = 0
        coordinator.onScreenshotTrigger = { screenshotFires += 1 }
        center.onTrigger?(remapped)
        center.onTrigger?(remapped)
        XCTAssertEqual(screenshotFires, 2)
        XCTAssertTrue(presentedOutcomes.isEmpty, "截图触发不进取词呈现")
        XCTAssertTrue(coordinator.rebind(.standard))
        center.onTrigger?(.standard)
        await waitUntil { !self.presentedOutcomes.isEmpty }
    }

    /// 两槽位互不为键：同键换绑被拒（否则一次按键两路都触发），不落盘不换键。
    func testSlotsRejectSameHotkey() {
        let center = HotkeyRegistrationStub()
        var persistedFallback: [Hotkey] = []
        var persistedScreenshot: [Hotkey] = []
        let coordinator = makeCoordinator(
            center: center,
            persist: { persistedFallback.append($0) },
            persistScreenshot: { persistedScreenshot.append($0) }
        )
        XCTAssertTrue(coordinator.activate(.standard))
        XCTAssertFalse(coordinator.rebindScreenshot(.standard), "截图槽位拒绝与兜底热键同键")
        XCTAssertNil(coordinator.activeScreenshotHotkey)
        XCTAssertTrue(persistedScreenshot.isEmpty, "拒绝时不落盘")

        XCTAssertTrue(coordinator.activateScreenshot(.screenshotStandard))
        XCTAssertFalse(coordinator.rebind(.screenshotStandard), "兜底槽位拒绝与截图热键同键")
        XCTAssertEqual(coordinator.activeHotkey, .standard, "保持原键")
        XCTAssertTrue(persistedFallback.isEmpty)
    }

    func testInputHotkeyCanDisableWithoutForgettingAndReportsConflict() {
        let center = HotkeyRegistrationStub()
        var persisted: [Hotkey] = []
        var enabledValues: [Bool] = []
        let coordinator = makeCoordinator(
            center: center,
            persistInput: { persisted.append($0) },
            persistInputEnabled: { enabledValues.append($0) }
        )
        XCTAssertTrue(coordinator.rebindInput(.inputStandard))
        XCTAssertEqual(coordinator.activeInputHotkey, .inputStandard)
        coordinator.setInputEnabled(false, hotkey: .inputStandard)
        XCTAssertNil(coordinator.activeInputHotkey)
        XCTAssertEqual(enabledValues, [false])
        XCTAssertEqual(persisted, [.inputStandard], "关闭开关不清除已保存键位")

        center.succeeds = false
        coordinator.setInputEnabled(true, hotkey: .inputStandard)
        XCTAssertTrue(coordinator.inputHotkeyRegistrationFailed)
        XCTAssertEqual(enabledValues, [false, true], "注册失败仍保存用户的启用意图，菜单入口继续可用")

        coordinator.setInputEnabled(false, hotkey: .inputStandard)
        XCTAssertFalse(coordinator.inputHotkeyRegistrationFailed, "关闭开关必须清除注册失败横幅")

        center.succeeds = true
        coordinator.setInputEnabled(true, hotkey: .inputStandard)
        XCTAssertFalse(coordinator.inputHotkeyRegistrationFailed)
        center.succeeds = false
        XCTAssertFalse(coordinator.rebindInput(Hotkey(keyCode: 9, modifiers: Hotkey.standard.modifiers)))
        XCTAssertEqual(coordinator.activeInputHotkey, .inputStandard)
        XCTAssertFalse(coordinator.inputHotkeyRegistrationFailed, "旧热键仍生效时换绑失败不应误报未注册")

        center.onTrigger?(Hotkey(keyCode: 99, modifiers: Hotkey.standard.modifiers))
        XCTAssertTrue(presentedOutcomes.isEmpty, "未识别热键不得误触发兜底取词")
    }

    func testSetAppEnabledUnregistersAndReRegistersHotkeysAndSuppressesDispatch() {
        let center = HotkeyRegistrationStub()
        let coordinator = makeCoordinator(center: center)
        XCTAssertTrue(coordinator.rebind(.standard))
        XCTAssertTrue(coordinator.rebindScreenshot(.screenshotStandard))
        coordinator.setInputEnabled(true, hotkey: .inputStandard)
        XCTAssertEqual(center.registered, [.standard, .screenshotStandard, .inputStandard])
        XCTAssertFalse(coordinator.fallbackHotkeyRegistrationFailed)
        XCTAssertFalse(coordinator.screenshotHotkeyRegistrationFailed)

        coordinator.setAppEnabled(false)
        XCTAssertEqual(Set(center.unregistered), Set([.standard, .screenshotStandard, .inputStandard]))
        center.onTrigger?(.standard)
        XCTAssertTrue(presentedOutcomes.isEmpty, "总开关关闭时全局热键回调必须被抑制")

        center.succeeds = false
        coordinator.setAppEnabled(true)
        XCTAssertTrue(coordinator.fallbackHotkeyRegistrationFailed)
        XCTAssertTrue(coordinator.screenshotHotkeyRegistrationFailed)
        XCTAssertTrue(coordinator.inputHotkeyRegistrationFailed)

        center.succeeds = true
        coordinator.setAppEnabled(false)
        coordinator.setAppEnabled(true)
        XCTAssertFalse(coordinator.fallbackHotkeyRegistrationFailed)
        XCTAssertFalse(coordinator.screenshotHotkeyRegistrationFailed)
        XCTAssertFalse(coordinator.inputHotkeyRegistrationFailed)
    }

    func testRecordingSuspensionUnregistersAndRestoresHotkeysWithoutDroppingConfig() {
        let center = HotkeyRegistrationStub()
        let coordinator = makeCoordinator(center: center)
        XCTAssertTrue(coordinator.rebind(.standard))
        XCTAssertTrue(coordinator.rebindScreenshot(.screenshotStandard))
        coordinator.setInputEnabled(true, hotkey: .inputStandard)
        let registeredBefore = center.registered.count

        coordinator.beginRecordingSuspension()
        XCTAssertEqual(Set(center.unregistered), Set([.standard, .screenshotStandard, .inputStandard]))
        XCTAssertEqual(coordinator.activeHotkey, .standard, "录制挂起不得抹除已配置热键")
        center.onTrigger?(.standard)
        XCTAssertTrue(presentedOutcomes.isEmpty, "录制挂起期间不得误触发现有热键")

        coordinator.endRecordingSuspension()
        XCTAssertEqual(center.registered.count, registeredBefore + 3, "结束录制后应自动恢复全部热键注册")
    }

    // MARK: - 辅助

    private var presentedOutcomes: [CaptureOutcome] = []

    private func makeCoordinator(
        center: HotkeyRegistrationStub,
        persist: @escaping (Hotkey) -> Void = { _ in },
        persistScreenshot: @escaping (Hotkey) -> Void = { _ in },
        persistInput: @escaping (Hotkey) -> Void = { _ in },
        persistInputEnabled: @escaping (Bool) -> Void = { _ in }
    ) -> HotkeyCoordinator {
        presentedOutcomes = []
        let capture = CaptureCoordinator(
            accessibility: HotkeyAXStub(),
            forced: HotkeyForcedStub(),
            present: { outcome, _ in self.presentedOutcomes.append(outcome) }
        )
        return HotkeyCoordinator(
            center: center, capture: capture, persist: persist, persistScreenshot: persistScreenshot,
            persistInput: persistInput, persistInputEnabled: persistInputEnabled
        )
    }
}

@MainActor
private final class HotkeyRegistrationStub: HotkeyRegistrationPort {
    var onTrigger: ((Hotkey) -> Void)?
    var succeeds = true
    private(set) var registered: [Hotkey] = []
    private(set) var unregistered: [Hotkey] = []

    func register(_ hotkey: Hotkey) -> Bool {
        guard succeeds else { return false }
        registered.append(hotkey)
        return true
    }

    func unregister(_ hotkey: Hotkey) {
        unregistered.append(hotkey)
    }
}

@MainActor
private final class HotkeyAXStub: TestAccessibilityCaptureAdapter {
    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { true }
    func isSecureInputEnabled() -> Bool { false }
    func focusedFieldIsSecure() -> Bool { false }
    func readSelectedText() async -> CapturedSelection? { nil }
}

@MainActor
private final class HotkeyForcedStub: ForcedCapturePort {
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome { ForcedCaptureOutcome(conclusion: .noText) }
}

@MainActor
private final class UnauthorizedScreenshotStub: ScreenCapturePort {
    func isAuthorized() -> Bool { false }
    func captureDisplay(_ display: CaptureDisplay) async -> FrozenScreen? {
        XCTFail("未授权不应截取屏幕")
        return nil
    }
}

@MainActor
private final class UnusedRegionSelectStub: RegionSelectPort {
    func selectRegion(in screens: [FrozenScreen]) async -> RegionSelection? {
        XCTFail("未授权不应开始框选")
        return nil
    }

    func cancelSelection() {}

    func showLockedRegion(
        _ rect: CGRect,
        on display: CaptureDisplay,
        onMove: @escaping (CGRect) -> Void,
        onClose: @escaping () -> Void
    ) {
        XCTFail("未授权不应显示锁定边框")
    }

    func hideLockedRegion() {}
}
