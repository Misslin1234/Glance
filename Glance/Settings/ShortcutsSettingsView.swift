import SwiftUI

struct ShortcutsSettingsView: View {
    @Environment(SettingsStore.self) private var store
    @Environment(HotkeyCoordinator.self) private var hotkeyCoordinator
    @Environment(PermissionCoordinator.self) private var permission
    let onOpenPermissions: () -> Void

    var body: some View {
        SettingsPage(title: "快捷键", subtitle: "录入后立即生效，按 Esc 取消录入") {
            VStack(alignment: .leading, spacing: DesignTokens.Settings.sectionSpacing) {
                SettingsCardSection(
                    "全局快捷键",
                    footer: store.inputHotkeyEnabled
                        ? "菜单栏入口始终可用；关闭全局快捷键不会清除已录入的键位。"
                        : "输入翻译全局快捷键已关闭，仍可从菜单栏打开「输入翻译」，已录入的键位会保留。"
                ) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                        HotkeyRecorder(
                            hotkey: store.hotkey,
                            title: "选中文字取词",
                            subtitle: "选中文字后按下快捷键，直接打开译文面板。",
                            onRecordingChange: handleRecordingChange,
                            rebind: { hotkeyCoordinator.rebind($0) }
                        )
                        if hotkeyCoordinator.fallbackHotkeyRegistrationFailed {
                            SettingsWarningLabel("快捷键注册失败，可能已被其他 App 占用。")
                        }
                    }
                    .settingsCardRow()

                    OpticalDivider()

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                        HotkeyRecorder(
                            hotkey: store.screenshotHotkey,
                            title: "截图取词",
                            subtitle: permission.isScreenRecordingTrusted
                                ? "框选图片、扫描件或视频字幕，翻译无法选中的文字。"
                                : "先在「通用」中授权屏幕录制，再重启 Glance。",
                            onRecordingChange: handleRecordingChange,
                            rebind: { hotkeyCoordinator.rebindScreenshot($0) }
                        )
                        if hotkeyCoordinator.screenshotHotkeyRegistrationFailed {
                            SettingsWarningLabel("快捷键注册失败，可能已被其他 App 占用。")
                        }
                        if !permission.isScreenRecordingTrusted {
                            HStack(spacing: DesignTokens.Spacing.small) {
                                SettingsWarningLabel("「屏幕录制」未授权，截图取词暂不可用。")
                                Spacer()
                                PanelRoleButton(title: "查看权限设置", role: .secondary, action: onOpenPermissions)
                            }
                        }
                    }
                    .settingsCardRow()

                    OpticalDivider()

                    SettingsLabeledRow("启用输入翻译全局快捷键") {
                        Toggle(
                            "启用全局快捷键",
                            isOn: Binding(
                                get: { store.inputHotkeyEnabled },
                                set: { hotkeyCoordinator.setInputEnabled($0, hotkey: store.inputHotkey) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityLabel("启用全局快捷键")
                    }
                    .settingsCardRow()

                    OpticalDivider()

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                        HotkeyRecorder(
                            hotkey: store.inputHotkey,
                            title: "输入翻译",
                            subtitle: "在任意窗口唤出输入翻译胶囊。",
                            onRecordingChange: handleRecordingChange,
                            rebind: { hotkeyCoordinator.rebindInput($0) }
                        )
                        .disabled(!store.inputHotkeyEnabled)
                        if hotkeyCoordinator.inputHotkeyRegistrationFailed {
                            SettingsWarningLabel("快捷键注册失败，可能已被其他 App 占用。")
                        }
                    }
                    .settingsCardRow()
                }
            }
        }
    }

    private func handleRecordingChange(_ recording: Bool) {
        if recording {
            hotkeyCoordinator.beginRecordingSuspension()
        } else {
            hotkeyCoordinator.endRecordingSuspension()
        }
    }
}
