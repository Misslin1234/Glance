import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct GeneralSettingsView: View {
    @Environment(SettingsStore.self) private var store
    @Environment(LoginItemCoordinator.self) private var loginItem
    @Environment(PermissionCoordinator.self) private var permission
    @Environment(FavoritesWindowController.self) private var favoritesWindow
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride
    let onRequestClearFavorites: () -> Void

    @State private var clipboardNoteExpanded = false

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    var body: some View {
        @Bindable var store = store
        SettingsPage(title: "通用", subtitle: "外观、启动、权限与本地数据") {
            VStack(alignment: .leading, spacing: DesignTokens.Settings.sectionSpacing) {
                SettingsCardSection(
                    "外观与启动",
                    footer: "外观立即应用到所有窗口与译文面板；跟随系统时自动切换浅色和深色。"
                ) {
                    SettingsLabeledRow("主题", spacing: DesignTokens.Spacing.large) {
                        Picker("主题", selection: $store.appearanceMode) {
                            ForEach(AppAppearanceMode.allCases, id: \.self) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                        .accessibilityLabel("应用外观")
                    }
                    .settingsCardRow()

                    OpticalDivider()

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                        SettingsLabeledRow("登录后自动启动 Glance") {
                            Toggle(
                                "登录后自动启动 Glance",
                                isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) })
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .accessibilityLabel("登录后自动启动 Glance")
                        }
                        if loginItem.needsApproval {
                            SettingsWarningLabel("已在系统登录项登记，需在「系统设置 → 通用 → 登录项与扩展」中允许后生效。")
                        }
                        if let error = loginItem.lastError {
                            SettingsWarningLabel(error)
                        }
                    }
                    .settingsCardRow()
                }

                SettingsCardSection(
                    "权限",
                    footer: "辅助功能用于读取选中文字；屏幕录制仅在按下快捷键时截取所选区域，取消不留存画面。屏幕录制授权后需重启 Glance。"
                ) {
                    permissionRow("辅助功能", isTrusted: permission.isTrusted) {
                        permission.openSystemSettings()
                    }
                    OpticalDivider()
                    permissionRow("屏幕录制", isTrusted: permission.isScreenRecordingTrusted) {
                        permission.openScreenRecordingSettings()
                    }
                    OpticalDivider()
                    HStack {
                        PanelRoleButton(title: "权限诊断…", role: .secondary) {
                            PermissionDiagnosticsWindowController.shared.show(permission: permission)
                        }
                        Spacer()
                    }
                    .settingsCardRow()
                }

                SettingsCardSection(
                    "翻译收藏",
                    footer: "收藏仅保存在本地。清空前请确认已保留需要的内容。"
                ) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                        HStack(spacing: 10) {
                            HStack(spacing: 8) {
                                Text("已收藏条目")
                                    .font(DesignTokens.Settings.fieldLabel)
                                    .foregroundStyle(DesignTokens.textPrimary)
                                Text("\(favoritesWindow.store.favorites.count) 条")
                                    .font(DesignTokens.Typography.monoMetaFont())
                                    .foregroundStyle(DesignTokens.textTertiary)
                            }
                            Spacer(minLength: 8)
                            PanelRoleButton(title: "打开收藏…", role: .secondary) {
                                favoritesWindow.show()
                            }
                            PanelRoleButton(
                                title: "清空全部…",
                                role: .destructiveText,
                                buttonRole: .destructive,
                                action: onRequestClearFavorites
                            )
                            .disabled(favoritesWindow.store.favorites.isEmpty)
                            .help(favoritesWindow.store.favorites.isEmpty ? "还没有收藏可清空" : "清空全部本地收藏，需要确认")
                        }
                        if let error = favoritesWindow.store.errorMessage {
                            SettingsWarningLabel(error)
                        }
                    }
                    .settingsCardRow()

                    OpticalDivider()

                    DisclosureGroup("取词与剪贴板", isExpanded: $clipboardNoteExpanded) {
                        Text("提示条不出现时，可使用取词快捷键。部分 App 会借助剪贴板，读取后恢复原内容。若系统询问是否允许 Glance 粘贴，请选择「允许」。")
                            .font(.system(size: DesignTokens.Typography.bodyMeta))
                            .foregroundStyle(DesignTokens.textSecondary)
                            .padding(.top, DesignTokens.Spacing.small)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(DesignTokens.Settings.fieldLabel)
                    .foregroundStyle(DesignTokens.textPrimary)
                    .settingsCardRow()
                    .transaction { if reduceMotion { $0.animation = nil } }
                }

                SettingsCardSection(
                    "隐私与取词边界",
                    footer: "1Password、Bitwarden、Apple 密码、钥匙串访问、KeePassXC 等密码管理工具已内置自动排除，不会在其中弹出提示条或读取选区。"
                ) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                        SettingsLabeledRow("词典语境释义附带同行上下文") {
                            Toggle("词典语境释义附带同行上下文", isOn: $store.includeSelectionContext)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .accessibilityLabel("词典语境释义附带同行上下文")
                        }
                        Text("查词后点击云端语境解释时，仅附带选中词所在的同一行内容，绝不跨行读取上下行。")
                            .font(.system(size: DesignTokens.Typography.bodyMeta))
                            .foregroundStyle(DesignTokens.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .settingsCardRow()

                    OpticalDivider()

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                        SettingsLabeledRow("自定义排除应用") {
                            PanelRoleButton(title: "添加应用…", role: .secondary) {
                                pickExcludedApplication()
                            }
                        }
                        if store.excludedBundleIDs.isEmpty {
                            Text("暂未添加额外排除应用。")
                                .font(.system(size: DesignTokens.Typography.bodyMeta))
                                .foregroundStyle(DesignTokens.textTertiary)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(store.excludedBundleIDs, id: \.self) { bundleID in
                                    HStack(spacing: 8) {
                                        Text(Self.displayName(forBundleID: bundleID))
                                            .font(DesignTokens.Settings.fieldLabel)
                                            .foregroundStyle(DesignTokens.textPrimary)
                                            .lineLimit(1)
                                        Text(bundleID)
                                            .font(DesignTokens.Typography.monoMetaFont())
                                            .foregroundStyle(DesignTokens.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        PanelRoleButton(title: "移除", role: .destructiveText) {
                                            store.removeExcludedBundleID(bundleID)
                                        }
                                        .accessibilityLabel("移除排除应用 \(bundleID)")
                                    }
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .settingsCardRow()
                }

                SettingsCardSection("关于") {
                    SettingsLabeledRow("版本") {
                        Text(Self.appVersionDisplay)
                            .font(DesignTokens.Typography.monoMetaFont())
                            .foregroundStyle(DesignTokens.textSecondary)
                            .textSelection(.enabled)
                    }
                    .settingsCardRow()
                }
            }
        }
    }

    private static var appVersionDisplay: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String
        if let build, !build.isEmpty {
            return "Glance \(shortVersion) (Build \(build))"
        }
        return "Glance \(shortVersion)"
    }

    private func pickExcludedApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "添加排除"
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        store.addExcludedBundleID(bundleID)
    }

    private static func displayName(forBundleID bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return FileManager.default.displayName(atPath: url.path)
    }

    private func permissionRow(_ title: String, isTrusted: Bool, openSettings: @escaping () -> Void) -> some View {
        SettingsLabeledRow(title) {
            if isTrusted {
                Label("已授权", systemImage: "checkmark.circle.fill")
                    .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                    .foregroundStyle(DesignTokens.Status.success)
            } else {
                PanelRoleButton(title: "去授权…", role: .primary, action: openSettings)
            }
        }
        .settingsCardRow()
    }
}
