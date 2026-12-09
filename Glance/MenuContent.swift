import AppKit
import SwiftUI

struct MenuContent: View {
    @Environment(AppState.self) private var appState
    @Environment(PermissionCoordinator.self) private var permission
    @Environment(InputTranslationController.self) private var inputTranslation
    @Environment(FavoritesWindowController.self) private var favoritesWindow
    @Environment(ScreenshotCoordinator.self) private var screenshot: ScreenshotCoordinator?
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var appState = appState

        permissionSection
        Divider()
        Toggle("启用 Glance", isOn: $appState.isEnabled)
        Button("输入翻译…") { inputTranslation.show() }
        if let screenshot {
            Button("截图翻译…") { screenshot.selectAndTranslate() }
        }
        Button("翻译收藏…") { favoritesWindow.show() }
        if let screenshot, screenshot.isRegionLocked {
            Button("解除截图区域锁定") { screenshot.unlockRegion() }
        }
        Divider()
        Button("设置…") {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }
        .keyboardShortcut(",", modifiers: .command)
        Divider()
        Button("退出 Glance") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    @ViewBuilder
    private var permissionSection: some View {
        if permission.isTrusted {
            Label(PermissionStatusHeader.trustedLabel, systemImage: "checkmark.circle")
        } else {
            Label(PermissionStatusHeader.untrustedLabel, systemImage: "exclamationmark.triangle.fill")
            Button("去系统设置授权…") { permission.openSystemSettings() }
        }
        if !permission.isTrusted || !permission.isScreenRecordingTrusted {
            Button("权限诊断…") { PermissionDiagnosticsWindowController.shared.show(permission: permission) }
        }
    }
}
