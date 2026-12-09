import AppKit
import SwiftUI

@MainActor
class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let completedKey = "hasCompletedOnboarding"

    private let permission: PermissionCoordinator
    private let defaults: UserDefaults
    private let serviceConfigured: () -> Bool
    private let configureService: () -> Void
    private var window: NSWindow?
    private let surfaceLease = PermissionSurfaceLease()

    init(
        permission: PermissionCoordinator, defaults: UserDefaults = .standard,
        serviceConfigured: @escaping () -> Bool = { false },
        configureService: @escaping () -> Void = {}
    ) {
        self.permission = permission
        self.defaults = defaults
        self.serviceConfigured = serviceConfigured
        self.configureService = configureService
        super.init()
    }

    @discardableResult
    func presentIfNeeded() -> Bool {
        guard !defaults.bool(forKey: Self.completedKey) else { return false }
        if permission.isTrusted {
            markCompleted()
            return false
        }
        showWindow()
        return true
    }

    func markCompleted() { defaults.set(true, forKey: Self.completedKey) }

    func showWindow() {
        permission.refresh()
        surfaceLease.beginIfNeeded(on: permission)
        presentPermissionWindow(
            into: &window,
            title: "设置 Glance",
            size: NSSize(width: 500, height: 644),
            styleMask: [.titled, .closable],
            delegate: self
        ) {
            NSHostingController(
                rootView: OnboardingView(
                    permission: permission,
                    onFinish: { [weak self] in self?.finish() },
                    serviceConfigured: serviceConfigured,
                    configureService: configureService
                )
            )
        }
    }

    func finish() {
        markCompleted()
        window?.close()
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            surfaceLease.end()
            let closing = window
            window = nil
            closing?.delegate = nil
            closing?.contentViewController = nil
            markCompleted()
        }
    }
}

struct OnboardingView: View {
    let permission: PermissionCoordinator
    let onFinish: () -> Void
    var serviceConfigured: () -> Bool = { false }
    var configureService: () -> Void = {}

    @State private var screenRecordingExpanded = false
    @State private var mismatchExpanded = false
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    var canFinish: Bool { permission.isTrusted }

    var body: some View {
        let isServiceReady = serviceConfigured()

        VStack(spacing: 0) {
            PermissionScrollContainer {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xLarge) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                        HStack(spacing: 10) {
                            GlanceBracketMark(size: 20)
                            Text("准备第一次翻译")
                                .font(DesignTokens.Settings.pageTitle)
                                .tracking(-0.4)
                                .foregroundStyle(DesignTokens.textPrimary)
                        }
                        Text("授权读取选中文字即可使用内置本地词典查词；配置翻译服务可解锁长句翻译与追问")
                            .font(.system(size: DesignTokens.Typography.bodyControl))
                            .foregroundStyle(DesignTokens.textSecondary)
                    }

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.large) {
                        PermissionAccessibilityCard(permission: permission)

                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
                            HStack(spacing: DesignTokens.Spacing.small) {
                                Text("配置翻译服务").font(DesignTokens.Settings.sectionTitle).foregroundStyle(DesignTokens.textPrimary)
                                Text("可选").font(.system(size: DesignTokens.Typography.bodyMeta)).foregroundStyle(DesignTokens.textSecondary)
                                Spacer()
                                PermissionStatusBadge(isReady: isServiceReady, readyTitle: "默认服务已配置", pendingTitle: "默认服务尚未配置")
                            }
                            Text(isServiceReady
                                 ? "配置已保存。可在服务设置中测试连接，再到其他 App 选中文字试一次翻译。"
                                 : "内置本地词典已支持英文单词与短语即点即查；填写服务地址、模型和 API Key 可开启长句翻译与解释。")
                                .font(.system(size: DesignTokens.Typography.bodyControl))
                                .foregroundStyle(DesignTokens.textSecondary)
                            PanelRoleButton(title: isServiceReady ? "查看翻译服务…" : "配置翻译服务…", role: .secondary) {
                                configureService()
                                NSApp.activate(ignoringOtherApps: true)
                                openSettings()
                            }
                        }
                        .permissionCard()

                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                            PermissionDisclosure(title: "可选：截图取词", isExpanded: $screenRecordingExpanded, reduceMotion: reduceMotion) {
                                ScreenRecordingSection(permission: permission, showsHeader: false)
                            }
                            OpticalDivider()
                            PermissionDisclosure(title: "已授权但仍无法取词？", isExpanded: $mismatchExpanded, reduceMotion: reduceMotion) {
                                MismatchGuideSection(permission: permission)
                            }
                        }
                        .permissionCard()
                    }
                }
            }

            OpticalDivider()
            HStack(spacing: DesignTokens.Spacing.medium) {
                Spacer()
                PanelRoleButton(title: "稍后再说", role: .secondary, action: onFinish)
                PanelRoleButton(title: "开始使用", role: .primary, action: onFinish)
                    .disabled(!canFinish)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, DesignTokens.Spacing.medium)
        }
        .background(DesignTokens.Settings.background)
        .tint(DesignTokens.Brand.controlTint)
    }
}
