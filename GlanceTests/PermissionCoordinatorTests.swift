import AppKit
import SwiftUI
import XCTest
@testable import Glance

/// 辅助功能权限协调器：状态查询、轮询自愈、一键跳系统设置、tccutil 重置；
/// 屏幕录制（工单 #28）状态与轮询共用同一协调器。
@MainActor
final class PermissionCoordinatorTests: XCTestCase {
    private func makeCoordinator(
        isTrustedNow: @escaping () -> Bool,
        isScreenRecordingTrustedNow: @escaping () -> Bool = { true },
        pollInterval: TimeInterval = 1,
        screenRecordingPollLimit: Int = 60,
        resetResult: TCCResetOutcome = .success("Successfully reset")
    ) -> PermissionCoordinator {
        PermissionCoordinator(
            isTrustedNow: isTrustedNow,
            openSettingsAction: {},
            runResetCommand: { resetResult },
            isScreenRecordingTrustedNow: isScreenRecordingTrustedNow,
            openScreenRecordingSettingsAction: {},
            pollInterval: pollInterval,
            screenRecordingPollLimit: screenRecordingPollLimit
        )
    }

    /// 启动时同步读一次当前授权态（引导页/菜单栏不闪错图标）。
    func testInitialTrustIsReadSynchronously() {
        XCTAssertTrue(makeCoordinator(isTrustedNow: { true }).isTrusted)
        XCTAssertFalse(makeCoordinator(isTrustedNow: { false }).isTrusted)
    }

    /// 手动刷新读取当前授权态。
    func testRefreshReadsCurrentTrust() {
        var trusted = false
        let coordinator = makeCoordinator(isTrustedNow: { trusted })
        XCTAssertFalse(coordinator.refresh())
        trusted = true
        XCTAssertTrue(coordinator.refresh())
        XCTAssertTrue(coordinator.isTrusted)
    }

    /// 未授权期间轮询：系统设置里完成授权后自动检测到（引导页据此收尾）。
    func testPollingDetectsGrant() async {
        var trusted = false
        let coordinator = makeCoordinator(isTrustedNow: { trusted }, pollInterval: 0.02)
        coordinator.startMonitoring()

        trusted = true
        await waitUntil { coordinator.isTrusted }
    }

    /// 授权后轮询自动停止：状态定格，外部翻转查询源不再影响（失配只跨启动发生）。
    func testPollingStopsAfterGrant() async {
        var trusted = false
        let coordinator = makeCoordinator(isTrustedNow: { trusted }, pollInterval: 0.02)
        coordinator.startMonitoring()

        trusted = true
        await waitUntil { coordinator.isTrusted }

        trusted = false
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(coordinator.isTrusted, "授权后停轮询，状态定格为已授权")
    }

    /// tccutil 重置清掉授权记录后：刷新状态并恢复轮询，重新授权能自动检测到（权限自愈闭环）。
    func testResetRestartsPollingAfterTrustRevoked() async {
        var trusted = true
        let coordinator = makeCoordinator(isTrustedNow: { trusted }, pollInterval: 0.02)
        coordinator.startMonitoring()

        // 已授权 → 轮询停了；tccutil 重置把记录清掉（授权失效）
        trusted = false
        await coordinator.resetAccessibilityTCC()
        XCTAssertFalse(coordinator.isTrusted, "重置后状态刷新为未授权")

        // 恢复轮询：用户重新授权 → 自动检测到
        trusted = true
        await waitUntil { coordinator.isTrusted }
    }

    /// stopMonitoring 后轮询不再更新状态。
    func testStopMonitoringHaltsUpdates() async {
        var trusted = false
        let coordinator = makeCoordinator(isTrustedNow: { trusted }, pollInterval: 0.02)
        coordinator.startMonitoring()
        coordinator.stopMonitoring()

        trusted = true
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(coordinator.isTrusted, "停止监控后不自动刷新")
        XCTAssertTrue(coordinator.refresh(), "手动刷新仍可用")
    }

    /// 一键跳系统设置路由到注入的动作。
    func testOpenSystemSettingsRoutesToAction() {
        var opened = 0
        let coordinator = PermissionCoordinator(
            isTrustedNow: { false },
            openSettingsAction: { opened += 1 },
            runResetCommand: { .success("") }
        )
        coordinator.openSystemSettings()
        XCTAssertEqual(opened, 1)
    }

    // MARK: - 屏幕录制（工单 #28）

    /// 屏幕录制授权态：init 同步读一次、refresh 更新（截图取词前置检查同一来源）。
    func testScreenRecordingTrustReadAndRefreshed() {
        var screenTrusted = false
        let coordinator = makeCoordinator(isTrustedNow: { true }, isScreenRecordingTrustedNow: { screenTrusted })
        XCTAssertFalse(coordinator.isScreenRecordingTrusted)
        screenTrusted = true
        _ = coordinator.refresh()
        XCTAssertTrue(coordinator.isScreenRecordingTrusted)
    }

    /// 一键跳屏幕录制面板路由到注入的动作（截图取词指引入口）。
    func testOpenScreenRecordingSettingsRoutesToAction() {
        var opened = 0
        let coordinator = PermissionCoordinator(
            isTrustedNow: { true },
            openSettingsAction: {},
            runResetCommand: { .success("") },
            isScreenRecordingTrustedNow: { false },
            openScreenRecordingSettingsAction: { opened += 1 }
        )
        coordinator.openScreenRecordingSettings()
        XCTAssertEqual(opened, 1)
    }

    func testStartMonitoringSkipsIdlePollingWhenAccessibilityTrustedAndPollsScreenRecordingOnDemand() async {
        var trusted = true
        var screenTrusted = false
        var accessibilityReads = 0
        var screenReads = 0
        var openedScreenRecording = 0
        let coordinator = PermissionCoordinator(
            isTrustedNow: {
                accessibilityReads += 1
                return trusted
            },
            openSettingsAction: {},
            runResetCommand: { .success("") },
            isScreenRecordingTrustedNow: {
                screenReads += 1
                return screenTrusted
            },
            openScreenRecordingSettingsAction: { openedScreenRecording += 1 },
            pollInterval: 0.02,
            screenRecordingPollLimit: 3
        )
        accessibilityReads = 0
        screenReads = 0

        coordinator.startMonitoring()
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(accessibilityReads, 0, "辅助功能已授权时启动后台监控不得空转轮询")
        XCTAssertEqual(screenReads, 0, "未打开屏幕录制授权引导时不得周期唤醒查询")

        coordinator.openScreenRecordingSettings()
        XCTAssertEqual(openedScreenRecording, 1)
        XCTAssertFalse(coordinator.isScreenRecordingTrusted)
        XCTAssertEqual(screenReads, 1)

        await waitUntil { screenReads >= 4 }
        let boundedAccessibilityReads = accessibilityReads
        let boundedScreenReads = screenReads
        XCTAssertEqual(boundedScreenReads, 4, "即时刷新与 3 次有限轮询后不再新增读取")
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(accessibilityReads, boundedAccessibilityReads, "超出轮询上限后不得继续后台唤醒")
        XCTAssertEqual(screenReads, boundedScreenReads, "屏幕录制持续未授权时轮询应在上限处封顶")

        let readsBeforeGrant = screenReads
        coordinator.openScreenRecordingSettings()
        XCTAssertEqual(openedScreenRecording, 2)
        XCTAssertFalse(coordinator.isScreenRecordingTrusted)

        screenTrusted = true
        await waitUntil { coordinator.isScreenRecordingTrusted }
        XCTAssertLessThan(screenReads - readsBeforeGrant, 4, "提前授权时应立即停轮询而不必跑满上限")

        let settledAccessibilityReads = accessibilityReads
        let settledScreenReads = screenReads
        screenTrusted = false
        trusted = false
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(accessibilityReads, settledAccessibilityReads, "屏幕录制到位后停止轮询")
        XCTAssertEqual(screenReads, settledScreenReads)
        XCTAssertTrue(coordinator.isTrusted)
        XCTAssertTrue(coordinator.isScreenRecordingTrusted)
    }

    /// tccutil 重置结果落到 lastResetResult 供诊断面板呈现（成功与失败两态）。
    func testResetStoresSuccessResult() async {
        let coordinator = makeCoordinator(isTrustedNow: { false }, resetResult: .success("Successfully reset"))
        await coordinator.resetAccessibilityTCC()
        XCTAssertEqual(coordinator.lastResetResult, .success("Successfully reset"))
    }

    func testResetStoresFailureResult() async {
        let coordinator = makeCoordinator(isTrustedNow: { false }, resetResult: .failure("Command failed"))
        await coordinator.resetAccessibilityTCC()
        XCTAssertEqual(coordinator.lastResetResult, .failure("Command failed"))
    }

    func testOpeningSystemSettingsRefreshesRevokedTrustAndRestartsPolling() async {
        var trusted = true
        var screenTrusted = true
        var openedAccessibility = 0
        var openedScreenRecording = 0
        let coordinator = PermissionCoordinator(
            isTrustedNow: { trusted },
            openSettingsAction: { openedAccessibility += 1 },
            runResetCommand: { .success("") },
            isScreenRecordingTrustedNow: { screenTrusted },
            openScreenRecordingSettingsAction: { openedScreenRecording += 1 },
            pollInterval: 0.02
        )
        XCTAssertTrue(coordinator.isTrusted)
        XCTAssertTrue(coordinator.isScreenRecordingTrusted)

        trusted = false
        coordinator.openSystemSettings()
        XCTAssertEqual(openedAccessibility, 1)
        XCTAssertFalse(coordinator.isTrusted)
        trusted = true
        await waitUntil { coordinator.isTrusted }

        screenTrusted = false
        coordinator.openScreenRecordingSettings()
        XCTAssertEqual(openedScreenRecording, 1)
        XCTAssertFalse(coordinator.isScreenRecordingTrusted)
        screenTrusted = true
        await waitUntil { coordinator.isScreenRecordingTrusted }
    }

    func testSettingsViewRefreshesPermissionsOnOpenAndStopsScreenRecordingPollingOnCloseWhenAccessibilityTrusted() async {
        let suite = "dev.lin.Glance.tests.permission-settings.\(UUID())"
        let store = SettingsStore(
            defaults: UserDefaults(suiteName: suite)!,
            keychainService: suite,
            persistDebounce: 0,
            keychain: .inMemory()
        )
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        var trusted = true
        var screenTrusted = false
        var screenReads = 0
        let permission = PermissionCoordinator(
            isTrustedNow: { trusted },
            openSettingsAction: {},
            runResetCommand: { .success("") },
            isScreenRecordingTrustedNow: {
                screenReads += 1
                return screenTrusted
            },
            openScreenRecordingSettingsAction: {},
            pollInterval: 0.02,
            screenRecordingPollLimit: 50
        )
        XCTAssertFalse(permission.isScreenRecordingTrusted)
        screenReads = 0
        screenTrusted = true

        let capture = CaptureCoordinator(
            accessibility: PermissionSettingsAXStub(),
            forced: PermissionSettingsForcedStub(),
            present: { _, _ in }
        )
        let root = SettingsView(
            session: SettingsSession(store: store, initialSection: .shortcuts),
            dictionaryCoordinator: LocalDictionaryCoordinator(directoryURL: nil)
        )
        .environment(store)
        .environment(LoginItemCoordinator(readStatus: { .notRegistered }, register: {}, unregister: {}))
        .environment(HotkeyCoordinator(center: PermissionSettingsHotkeyStub(), capture: capture))
        .environment(permission)
        .environment(FavoritesWindowController(store: FavoriteStore(inMemory: true)))

        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 840, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(permission.isScreenRecordingTrusted, "设置页挂载时即便不在通用分栏也应刷新权限状态")
        XCTAssertEqual(screenReads, 1, "首次挂载只刷新一次权限状态")

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertEqual(screenReads, 1, "首次挂载后紧跟的 didBecomeKey 不得重复刷新")

        screenTrusted = false
        permission.openScreenRecordingSettings()
        let readsBeforeResign = screenReads
        await waitUntil { screenReads > readsBeforeResign }
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        let readsAtResign = screenReads
        await waitUntil { screenReads > readsAtResign }

        screenTrusted = true
        let readsBeforeReturn = screenReads
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertTrue(permission.isScreenRecordingTrusted, "从系统设置切回设置窗口时应刷新一次权限状态")
        XCTAssertEqual(screenReads, readsBeforeReturn + 1)

        screenTrusted = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        let readsBeforeRefocus = screenReads
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertFalse(permission.isScreenRecordingTrusted)
        XCTAssertEqual(screenReads, readsBeforeRefocus + 1)

        permission.openScreenRecordingSettings()
        let readsBeforePoll = screenReads
        await waitUntil { screenReads > readsBeforePoll }
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        let readsAtClose = screenReads
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(screenReads, readsAtClose, "辅助功能已授权时关闭设置窗口应停止屏幕录制轮询")

        screenTrusted = true
        let readsBeforeReopen = screenReads
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertTrue(permission.isScreenRecordingTrusted, "重新打开保留的已关闭设置窗口应刷新一次")
        XCTAssertEqual(screenReads, readsBeforeReopen + 1)

        screenTrusted = false
        permission.openScreenRecordingSettings()
        let readsBeforeReopenPoll = screenReads
        await waitUntil { screenReads > readsBeforeReopenPoll }
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        let readsAtSecondClose = screenReads
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(screenReads, readsAtSecondClose, "重开窗口恢复表面租约后再次关闭仍应停止屏幕录制轮询")

        trusted = false
        permission.openSystemSettings()
        XCTAssertFalse(permission.isTrusted)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        trusted = true
        await waitUntil { permission.isTrusted }
    }

    func testClosingSettingsWindowPreservesScreenRecordingPollingForOtherOpenPermissionSurface() async throws {
        let suite = "dev.lin.Glance.tests.permission-surfaces.\(UUID())"
        let store = SettingsStore(
            defaults: UserDefaults(suiteName: suite)!,
            keychainService: suite,
            persistDebounce: 0,
            keychain: .inMemory()
        )
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        let trusted = true
        var screenTrusted = false
        var screenReads = 0
        let permission = PermissionCoordinator(
            isTrustedNow: { trusted },
            openSettingsAction: {},
            runResetCommand: { .success("") },
            isScreenRecordingTrustedNow: {
                screenReads += 1
                return screenTrusted
            },
            openScreenRecordingSettingsAction: {},
            pollInterval: 0.02,
            screenRecordingPollLimit: 50
        )

        screenTrusted = true
        let diagnostics = PermissionDiagnosticsWindowController()
        diagnostics.show(permission: permission)
        let diagnosticsWindow = try XCTUnwrap(NSApp.windows.first(where: { $0.title == "权限诊断" }))
        defer {
            diagnosticsWindow.close()
            _ = diagnostics
        }
        XCTAssertTrue(permission.isScreenRecordingTrusted, "打开权限诊断窗口时应刷新陈旧的屏幕录制授权状态")

        screenTrusted = false
        _ = permission.refresh()
        screenReads = 0

        let capture = CaptureCoordinator(
            accessibility: PermissionSettingsAXStub(),
            forced: PermissionSettingsForcedStub(),
            present: { _, _ in }
        )
        let root = SettingsView(
            session: SettingsSession(store: store, initialSection: .general),
            dictionaryCoordinator: LocalDictionaryCoordinator(directoryURL: nil)
        )
        .environment(store)
        .environment(LoginItemCoordinator(readStatus: { .notRegistered }, register: {}, unregister: {}))
        .environment(HotkeyCoordinator(center: PermissionSettingsHotkeyStub(), capture: capture))
        .environment(permission)
        .environment(FavoritesWindowController(store: FavoriteStore(inMemory: true)))

        let settingsWindow = NSWindow(contentViewController: NSHostingController(rootView: root))
        settingsWindow.styleMask = [.titled, .closable]
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.setContentSize(NSSize(width: 840, height: 600))
        settingsWindow.contentView?.layoutSubtreeIfNeeded()
        defer { settingsWindow.close() }

        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(screenReads, 1, "首次挂载通用设置页只刷新一次权限状态")

        permission.openScreenRecordingSettings()
        let readsAfterOpen = screenReads
        await waitUntil({ screenReads > readsAfterOpen }, timeout: 0.5)

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: settingsWindow)
        screenTrusted = true
        await waitUntil({ permission.isScreenRecordingTrusted }, timeout: 0.3)
        XCTAssertTrue(permission.isScreenRecordingTrusted, "其他权限窗口仍打开时关闭设置窗口不得中断屏幕录制轮询")

        screenTrusted = false
        permission.openScreenRecordingSettings()
        let readsBeforeSecondPoll = screenReads
        await waitUntil({ screenReads > readsBeforeSecondPoll }, timeout: 0.5)

        diagnosticsWindow.close()
        let readsAtLastClose = screenReads
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(screenReads, readsAtLastClose, "最后一个权限窗口关闭后应停止屏幕录制轮询")
    }

    func testAccessibilityPollingIsBoundedAndDistributedNotificationTriggersDebouncedRefresh() async {
        var trusted = false
        var trustReads = 0
        let permission = PermissionCoordinator(
            isTrustedNow: {
                trustReads += 1
                return trusted
            },
            openSettingsAction: {},
            requestAccessibilityPrompt: {},
            runResetCommand: { .success("") },
            isScreenRecordingTrustedNow: { true },
            openScreenRecordingSettingsAction: {},
            requestScreenRecordingPrompt: {},
            pollInterval: 0.01,
            accessibilityPollLimit: 3,
            screenRecordingPollLimit: 3,
            observesAccessibilityNotification: true
        )
        trustReads = 0
        permission.startMonitoring()
        await waitUntil({ trustReads >= 3 }, timeout: 0.5)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(trustReads, 3, "辅助功能轮询达到上限后应自动停止，不再永久后台空转")

        trusted = true
        DistributedNotificationCenter.default().post(
            name: PermissionCoordinator.accessibilityChangedNotification,
            object: nil
        )
        await waitUntil({ permission.isTrusted }, timeout: 1.0)
        XCTAssertTrue(permission.isTrusted, "轮询停止后仍应响应系统辅助功能变更通知并更新为已授权")

        trusted = false
        DistributedNotificationCenter.default().post(
            name: PermissionCoordinator.accessibilityChangedNotification,
            object: nil
        )
        await waitUntil({ !permission.isTrusted }, timeout: 1.0)
        XCTAssertFalse(permission.isTrusted, "撤销权限时应通过分布式通知及时感知")
    }

    func testPromptOnlyWhenUntrustedAndScreenRecordingResetAndRelaunch() async {
        var trusted = false
        var screenTrusted = false
        var axPrompts = 0
        var screenPrompts = 0
        var relaunches = 0
        let permission = PermissionCoordinator(
            isTrustedNow: { trusted },
            openSettingsAction: {},
            requestAccessibilityPrompt: { axPrompts += 1 },
            runResetCommand: { .success("ax reset") },
            runScreenRecordingResetCommand: { .success("screen reset") },
            isScreenRecordingTrustedNow: { screenTrusted },
            openScreenRecordingSettingsAction: {},
            requestScreenRecordingPrompt: { screenPrompts += 1 },
            relaunchAction: { relaunches += 1 },
            pollInterval: 0.02,
            accessibilityPollLimit: 2,
            screenRecordingPollLimit: 2,
            observesAccessibilityNotification: false
        )

        permission.openSystemSettings()
        permission.openScreenRecordingSettings()
        XCTAssertEqual(axPrompts, 1, "未授权时打开设置应先触发系统辅助功能提示")
        XCTAssertEqual(screenPrompts, 1, "未授权时打开屏幕录制设置应先触发系统登记请求")

        trusted = true
        screenTrusted = true
        _ = permission.refresh()
        permission.openSystemSettings()
        permission.openScreenRecordingSettings()
        XCTAssertEqual(axPrompts, 1, "已授权后再次打开设置不应重复触发系统弹窗")
        XCTAssertEqual(screenPrompts, 1)

        await permission.resetScreenRecordingTCC()
        XCTAssertEqual(permission.lastScreenRecordingResetResult, .success("screen reset"))
        permission.relaunchApplication()
        XCTAssertEqual(relaunches, 1)
        permission.stopMonitoring()
    }

    func testDiagnosticsExporterRedactsSecretsAndBuildsReport() async {
        let sample = """
        Authorization: Bearer sk-live-secret-token-1234567890
        x-api-key: my_super_secret_key
        key=sk-proj-abcdefghijklmno123456
        url=https://alice:topsecret@api.example.com/v1
        error=connection reset by peer
        """
        let redacted = DiagnosticsExporter.redact(sample)
        XCTAssertFalse(redacted.contains("sk-live-secret-token-1234567890"))
        XCTAssertFalse(redacted.contains("my_super_secret_key"))
        XCTAssertFalse(redacted.contains("sk-proj-abcdefghijklmno123456"))
        XCTAssertFalse(redacted.contains("alice:topsecret"))
        XCTAssertTrue(redacted.contains("Bearer [REDACTED]"))
        XCTAssertTrue(redacted.contains("https://[REDACTED]@api.example.com/v1"))
        XCTAssertTrue(redacted.contains("error=connection reset by peer"))

        let snapshot = DiagnosticsExporter.EnvironmentSnapshot(
            appVersion: "1.0.0",
            buildNumber: "42",
            osVersion: "macOS Test",
            accessibilityTrusted: true,
            screenRecordingTrusted: false,
            generatedAt: Date()
        )
        let report = await DiagnosticsExporter.collectReport(snapshot: snapshot, sinceHours: 1)
        XCTAssertTrue(report.contains("# Glance Diagnostics Report"))
        XCTAssertTrue(report.contains("Version: 1.0.0 (42)"))
        XCTAssertTrue(report.contains("Accessibility Trusted: true"))
        XCTAssertTrue(report.contains("Screen Recording Trusted: false"))
    }
}

@MainActor private final class PermissionSettingsAXStub: TestAccessibilityCaptureAdapter {
    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { true }
    func isSecureInputEnabled() -> Bool { false }
    func focusedFieldIsSecure() -> Bool { false }
    func readSelectedText() async -> CapturedSelection? { nil }
}

@MainActor private final class PermissionSettingsForcedStub: ForcedCapturePort {
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome { ForcedCaptureOutcome(conclusion: .noText) }
}

@MainActor private final class PermissionSettingsHotkeyStub: HotkeyRegistrationPort {
    var onTrigger: ((Hotkey) -> Void)?
    func register(_ hotkey: Hotkey) -> Bool { true }
    func unregister(_ hotkey: Hotkey) {}
}
