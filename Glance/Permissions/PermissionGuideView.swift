import AppKit
import SwiftUI

extension View {
    func permissionCard() -> some View {
        self
            .padding(DesignTokens.Spacing.large)
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsCard()
    }
}

struct PermissionScrollContainer<Content: View>: View {
    @State private var scrollFade = ScrollEdgeFadeState()
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            content()
                .padding(.horizontal, 24)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .trackScrollEdgeFade($scrollFade)
        .opticalScrollEdgeFade(top: 6, bottom: 12, state: scrollFade)
    }
}

struct PermissionStatusBadge: View {
    let isReady: Bool
    let readyTitle: String
    let pendingTitle: String

    var body: some View {
        Label(isReady ? readyTitle : pendingTitle, systemImage: isReady ? "checkmark.circle.fill" : "circle")
            .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
            .foregroundStyle(isReady ? DesignTokens.Status.success : DesignTokens.textSecondary)
    }
}

struct PermissionDisclosure<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    let reduceMotion: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        DisclosureGroup(title, isExpanded: $isExpanded) {
            content().padding(.top, DesignTokens.Spacing.medium)
        }
        .font(DesignTokens.Settings.sectionTitle)
        .foregroundStyle(DesignTokens.textPrimary)
        .transaction { if reduceMotion { $0.animation = nil } }
    }
}

struct PermissionAccessibilityCard: View {
    let permission: PermissionCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
            PermissionStatusHeader(permission: permission)
            OpticalDivider()
            AuthorizeSection(permission: permission)
        }
        .permissionCard()
    }
}

struct PermissionGuideView: View {
    let permission: PermissionCoordinator

    @State private var mismatchExpanded = false
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    var body: some View {
        PermissionScrollContainer {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.large) {
                PermissionAccessibilityCard(permission: permission)
                ScreenRecordingSection(permission: permission).permissionCard()
                PermissionDisclosure(title: "已授权但仍无法取词或截图？", isExpanded: $mismatchExpanded, reduceMotion: reduceMotion) {
                    MismatchGuideSection(permission: permission)
                }
                .permissionCard()
                DiagnosticsExportSection(permission: permission).permissionCard()
            }
        }
        .background(DesignTokens.Settings.background)
        .tint(DesignTokens.Brand.controlTint)
    }
}

struct PermissionStatusHeader: View {
    static let trustedLabel = "辅助功能：已授权"
    static let untrustedLabel = "辅助功能：未授权"

    let permission: PermissionCoordinator

    var body: some View {
        Label(
            permission.isTrusted ? Self.trustedLabel : Self.untrustedLabel,
            systemImage: permission.isTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        )
        .foregroundStyle(permission.isTrusted ? DesignTokens.Status.success : DesignTokens.Status.warning)
        .font(DesignTokens.Settings.sectionTitle)
    }
}

private struct PermissionSteps: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                Text("\(index + 1). \(step)")
            }
        }
        .font(.system(size: DesignTokens.Typography.bodyControl))
        .foregroundStyle(DesignTokens.textSecondary)
    }
}

struct AuthorizeSection: View {
    let permission: PermissionCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
            Text("读取选中文字")
                .font(DesignTokens.Settings.sectionTitle)
                .foregroundStyle(DesignTokens.textPrimary)
            if permission.isTrusted {
                Text("取词已就绪。配置翻译服务后，可在其他 App 选中文字翻译或解释。")
                    .font(.system(size: DesignTokens.Typography.bodyControl))
                    .foregroundStyle(DesignTokens.textSecondary)
                PanelRoleButton(title: "查看辅助功能设置…", role: .secondary) {
                    permission.openSystemSettings()
                }
            } else {
                PermissionSteps(steps: [
                    "点下方按钮打开系统设置的辅助功能面板",
                    "开启 Glance；列表中没有时，点「＋」添加 Glance",
                    "返回 Glance，授权会自动检测，无需重启",
                ])
                PanelRoleButton(title: "授权辅助功能…", role: .primary) {
                    permission.openSystemSettings()
                }
            }
        }
    }
}

struct ScreenRecordingSection: View {
    let permission: PermissionCoordinator
    var showsHeader: Bool = true

    var body: some View {
        let badge = PermissionStatusBadge(
            isReady: permission.isScreenRecordingTrusted,
            readyTitle: "屏幕录制已授权",
            pendingTitle: "屏幕录制未授权"
        )
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
            if showsHeader {
                HStack(spacing: DesignTokens.Spacing.small) {
                    Text("截图取词").font(DesignTokens.Settings.sectionTitle).foregroundStyle(DesignTokens.textPrimary)
                    Text("可选").font(.system(size: DesignTokens.Typography.bodyMeta)).foregroundStyle(DesignTokens.textSecondary)
                    Spacer()
                    badge
                }
            } else {
                badge
            }
            Text("用于图片、扫描件和视频字幕。仅在按下快捷键时截取所选区域，取消不留存画面。不用截图取词可以不开启。")
                .font(.system(size: DesignTokens.Typography.bodyControl))
                .foregroundStyle(DesignTokens.textSecondary)
            if !permission.isScreenRecordingTrusted {
                PermissionSteps(steps: [
                    "点下方按钮打开系统设置的屏幕录制面板",
                    "开启 Glance；列表中没有时，点「＋」添加",
                    "重启 Glance 后生效",
                ])
            }
            HStack(spacing: DesignTokens.Spacing.medium) {
                PanelRoleButton(
                    title: permission.isScreenRecordingTrusted ? "查看屏幕录制设置…" : "授权屏幕录制…",
                    role: .secondary
                ) {
                    permission.openScreenRecordingSettings()
                }
                if permission.isScreenRecordingTrusted {
                    PanelRoleButton(title: "立即重启 Glance", role: .secondary) {
                        permission.relaunchApplication()
                    }
                }
            }
            if permission.isScreenRecordingTrusted {
                Text("如果刚完成授权，重启 Glance 后即可使用截图取词。")
                    .font(.system(size: DesignTokens.Typography.bodyMeta))
                    .foregroundStyle(DesignTokens.textSecondary)
            }
        }
    }
}

struct MismatchGuideSection: View {
    let permission: PermissionCoordinator

    @State private var commandCopy = PanelCopyState()
    @State private var screenCommandCopy = PanelCopyState()
    @State private var confirmsReset = false
    @State private var confirmsScreenReset = false
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
            Text("更新应用后如果系统权限失效，可重置后重新勾选 Glance。")
                .font(.system(size: DesignTokens.Typography.bodyControl))
                .foregroundStyle(DesignTokens.textSecondary)

            optionBlock(
                title: "方案一 · 删除重加",
                description: "系统设置 → 隐私与安全性 → 辅助功能：选中 Glance 点「−」移除，再点「＋」重新添加并勾选。"
            )

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                optionBlock(
                    title: "方案二 · 重置授权记录",
                    description: "清除 Glance 的辅助功能记录后重新授权（只影响 Glance，不动其他 App）："
                )
                Text(PermissionCoordinator.resetCommand)
                    .font(.system(size: DesignTokens.Typography.bodyMeta, design: .monospaced))
                    .foregroundStyle(DesignTokens.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DesignTokens.Spacing.medium)
                    .background(
                        DesignTokens.Panel.codeBackground,
                        in: RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                            .strokeBorder(DesignTokens.Chrome.hairlineBorder, lineWidth: DesignTokens.Chrome.borderWidth)
                    }
                HStack(spacing: DesignTokens.Spacing.medium) {
                    CopyActionButton(
                        isCopied: commandCopy.isCopied,
                        title: "复制命令",
                        copiedTitle: "已复制命令",
                        horizontalPadding: 12,
                        reduceMotion: reduceMotion
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(PermissionCoordinator.resetCommand, forType: .string)
                        commandCopy.flash()
                    }
                    .accessibilityLabel(commandCopy.isCopied ? "已复制命令" : "复制命令")

                    PanelRoleButton(title: "重置 Glance 授权…", role: .destructiveText) {
                        confirmsReset = true
                    }
                }
                if let result = permission.lastResetResult {
                    resetOutcomeView(result)
                }
            }

            OpticalDivider()

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                optionBlock(
                    title: "方案三 · 重置屏幕录制记录",
                    description: "清除 Glance 的屏幕录制授权记录后重新授权并重启："
                )
                Text(PermissionCoordinator.screenRecordingResetCommand)
                    .font(.system(size: DesignTokens.Typography.bodyMeta, design: .monospaced))
                    .foregroundStyle(DesignTokens.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DesignTokens.Spacing.medium)
                    .background(
                        DesignTokens.Panel.codeBackground,
                        in: RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                            .strokeBorder(DesignTokens.Chrome.hairlineBorder, lineWidth: DesignTokens.Chrome.borderWidth)
                    }
                HStack(spacing: DesignTokens.Spacing.medium) {
                    CopyActionButton(
                        isCopied: screenCommandCopy.isCopied,
                        title: "复制命令",
                        copiedTitle: "已复制命令",
                        horizontalPadding: 12,
                        reduceMotion: reduceMotion
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(PermissionCoordinator.screenRecordingResetCommand, forType: .string)
                        screenCommandCopy.flash()
                    }
                    .accessibilityLabel(screenCommandCopy.isCopied ? "已复制命令" : "复制命令")

                    PanelRoleButton(title: "重置屏幕录制授权…", role: .destructiveText) {
                        confirmsScreenReset = true
                    }
                }
                if let result = permission.lastScreenRecordingResetResult {
                    resetOutcomeView(result)
                }
            }
        }
        .confirmationDialog("重置 Glance 的辅助功能授权？", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("重置授权", role: .destructive) { Task { await permission.resetAccessibilityTCC() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清除 Glance 的辅助功能记录。重置后需要重新授权，不影响其他 App。")
        }
        .confirmationDialog("重置 Glance 的屏幕录制授权？", isPresented: $confirmsScreenReset, titleVisibility: .visible) {
            Button("重置授权", role: .destructive) { Task { await permission.resetScreenRecordingTCC() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清除 Glance 的屏幕录制记录。重置后需要重新授权并重启 Glance。")
        }
    }

    @ViewBuilder
    private func resetOutcomeView(_ result: TCCResetOutcome) -> some View {
        switch result {
        case .success(let output):
            Label(output.isEmpty ? "已重置，请重新授权" : output, systemImage: "checkmark.circle")
                .font(.system(size: DesignTokens.Typography.bodyControl))
                .foregroundStyle(DesignTokens.Status.success)
        case .failure(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: DesignTokens.Typography.bodyControl))
                .foregroundStyle(DesignTokens.Status.warning)
        }
    }

    private func optionBlock(title: String, description: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            Text(title).font(DesignTokens.Settings.fieldLabel).foregroundStyle(DesignTokens.textPrimary)
            Text(description).font(.system(size: DesignTokens.Typography.bodyControl)).foregroundStyle(DesignTokens.textSecondary)
        }
    }
}

private struct DiagnosticsExportSection: View {
    let permission: PermissionCoordinator

    @State private var isExporting = false
    @State private var statusMessage: String?
    @State private var isError = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
            Text("诊断日志")
                .font(DesignTokens.Settings.sectionTitle)
                .foregroundStyle(DesignTokens.textPrimary)
            Text("导出当前运行周期的脱敏日志与系统状态，不含原文、译文和 API 密钥，方便排查取词或网络故障。")
                .font(.system(size: DesignTokens.Typography.bodyControl))
                .foregroundStyle(DesignTokens.textSecondary)
            HStack(spacing: DesignTokens.Spacing.medium) {
                PanelRoleButton(title: isExporting ? "正在导出…" : "导出脱敏诊断日志…", role: .secondary) {
                    guard !isExporting else { return }
                    isExporting = true
                    statusMessage = nil
                    isError = false
                    Task {
                        let result = await DiagnosticsExporter.exportWithSavePanel(permission: permission)
                        isExporting = false
                        switch result {
                        case .success(let url?):
                            statusMessage = "已保存至 \(url.lastPathComponent)"
                            isError = false
                        case .success(nil):
                            break
                        case .failure(let error):
                            statusMessage = "导出失败：\(error.localizedDescription)"
                            isError = true
                        }
                    }
                }
                .disabled(isExporting)
            }
            if let statusMessage {
                Label(statusMessage, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .font(.system(size: DesignTokens.Typography.bodyMeta))
                    .foregroundStyle(isError ? DesignTokens.Status.warning : DesignTokens.Status.success)
            }
        }
    }
}

@MainActor
final class PermissionDiagnosticsWindowController: NSObject, NSWindowDelegate {
    static let shared = PermissionDiagnosticsWindowController()

    private var window: NSWindow?
    private weak var boundPermission: PermissionCoordinator?
    private let surfaceLease = PermissionSurfaceLease()

    func show(permission: PermissionCoordinator) {
        permission.refresh()
        if boundPermission !== permission {
            boundPermission = permission
            window?.contentViewController = NSHostingController(rootView: PermissionGuideView(permission: permission))
        }
        surfaceLease.beginIfNeeded(on: permission)
        presentPermissionWindow(
            into: &window,
            title: "权限诊断",
            size: NSSize(width: 500, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            delegate: self
        ) {
            NSHostingController(rootView: PermissionGuideView(permission: permission))
        }
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            surfaceLease.end()
            let closing = window
            window = nil
            boundPermission = nil
            closing?.delegate = nil
            closing?.contentViewController = nil
        }
    }
}

@MainActor
func presentPermissionWindow(
    into window: inout NSWindow?,
    title: String,
    size: NSSize,
    styleMask: NSWindow.StyleMask,
    delegate: NSWindowDelegate,
    makeContent: () -> NSViewController
) {
    if window == nil {
        let created = NSWindow(contentViewController: makeContent())
        created.styleMask = styleMask
        created.title = title
        created.setContentSize(size)
        created.isReleasedWhenClosed = false
        created.delegate = delegate
        created.center()
        window = created
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
}
