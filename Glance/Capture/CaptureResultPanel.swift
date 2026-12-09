import AppKit
import SwiftUI

extension CaptureOutcome {
    var retryHintMessage: String? {
        switch self {
        case .skipped(.noSelection): "未选中文字，重新选中并按取词快捷键"
        case .skipped(.captureUnavailable): "当前应用暂时无法取词，请重新选中后重试"
        case .skipped(.clipboardConflict): "剪贴板有新的复制，重新选中并按取词快捷键"
        case .skipped(.clipboardBusy): "正在完成剪贴板操作，请稍后按取词快捷键重试"
        case .skipped(.clipboardProtected): "当前剪贴板包含受保护或超大内容，已跳过借用，请手动复制后使用输入翻译"
        default: nil
        }
    }
}

@MainActor
final class CaptureResultPanelController {
    static let appearDuration: TimeInterval = DesignTokens.Motion.hintBarAppearDuration
    static let dwellDuration: TimeInterval = 4
    static let guidanceDwellDuration: TimeInterval = 8
    static let fadeDuration: TimeInterval = DesignTokens.Motion.panelDismissDuration
    static let minimumHeight: CGFloat = 44
    static let mouseOffset: CGFloat = 16

    private let wait: (TimeInterval) async throws -> Void
    private let customReduceMotion: (() -> Bool)?
    private(set) var panel: NSPanel?
    private var presentationTask: Task<Void, Never>?

    var openPermissionGuide: (() -> Void)?
    var openScreenRecordingGuide: (() -> Void)?
    private(set) var isVisible = false
    private(set) var isFading = false

    private var shouldReduceMotion: Bool {
        customReduceMotion?() ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init(
        wait: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        reduceMotion: (() -> Bool)? = nil
    ) {
        self.wait = wait
        self.customReduceMotion = reduceMotion
    }

    isolated deinit { dismiss() }

    func show(_ outcome: CaptureOutcome) {
        dismiss()
        if case .captured = outcome { return }

        let hosting = NSHostingController(
            rootView: CaptureResultView(
                outcome: outcome,
                reduceMotionOverride: customReduceMotion?(),
                onTap: { [weak self] in self?.dismiss() },
                onOpenPermissionGuide: { [weak self] in
                    self?.dismiss()
                    self?.openPermissionGuide?()
                },
                onOpenScreenRecordingGuide: { [weak self] in
                    self?.dismiss()
                    self?.openScreenRecordingGuide?()
                }
            )
        )
        hosting.sizingOptions = []
        let panel = NonActivatingPanel.floating(contentViewController: hosting)
        let fitting = hosting.view.fittingSize
        panel.setContentSize(NSSize(
            width: min(max(fitting.width, 276), 420),
            height: min(max(fitting.height, Self.minimumHeight), 280)
        ))
        let mouse = NSEvent.mouseLocation
        panel.setFrameOrigin(Self.origin(near: mouse, size: panel.frame.size, visible: ScreenAnchor.visibleFrame(containing: mouse)))

        self.panel = panel
        isVisible = true
        isFading = false
        FloatingPanelMotion.appear(
            panel,
            rise: DesignTokens.Motion.hintBarRise,
            scale: DesignTokens.Motion.panelAppearScale,
            duration: Self.appearDuration,
            reduceMotion: shouldReduceMotion
        )
        presentationTask = Task { [weak self] in
            await self?.runPresentation(outcome)
        }
    }

    func dismiss() {
        presentationTask?.cancel()
        presentationTask = nil
        isFading = false
        if let panel {
            panel.orderOut(nil)
            FloatingPanelMotion.cancelAnimations(on: panel)
            panel.contentViewController = nil
            panel.close()
        }
        panel = nil
        isVisible = false
    }

    private func runPresentation(_ outcome: CaptureOutcome) async {
        let dwell = if case .failed = outcome { Self.guidanceDwellDuration } else { Self.dwellDuration }
        try? await wait(dwell)
        guard !Task.isCancelled else { return }
        guard !shouldReduceMotion, let panel else { dismiss(); return }
        isFading = true
        FloatingPanelMotion.fadeOutAndClose(panel, duration: Self.fadeDuration, reduceMotion: false)
        try? await wait(Self.fadeDuration)
        guard !Task.isCancelled else { return }
        dismiss()
    }

    static func origin(near mouse: NSPoint, size: NSSize, visible: NSRect) -> NSPoint {
        let safe = ScreenAnchor.insetVisibleFrame(from: visible)
        let proposed = NSPoint(x: mouse.x + mouseOffset, y: mouse.y - size.height - mouseOffset)
        return NSPoint(
            x: min(max(proposed.x, safe.minX), max(safe.minX, safe.maxX - size.width)),
            y: min(max(proposed.y, safe.minY), max(safe.minY, safe.maxY - size.height))
        )
    }
}

struct CaptureResultView: View {
    let outcome: CaptureOutcome
    var reduceMotionOverride: Bool? = nil
    let onTap: () -> Void
    let onOpenPermissionGuide: () -> Void
    let onOpenScreenRecordingGuide: () -> Void

    static func skipIconName(for reason: CaptureSkipReason) -> String {
        switch reason {
        case .noSelection: "text.cursor"
        case .clipboardConflict, .clipboardBusy, .clipboardProtected: "doc.on.clipboard"
        case .captureUnavailable: "exclamationmark.circle"
        case .secureInput, .passwordField, .concealedContent: "eye.slash"
        case .excludedApp: "lock.shield"
        }
    }

    var body: some View {
        content
            .padding(.horizontal, DesignTokens.Spacing.large)
            .padding(.vertical, DesignTokens.Spacing.medium)
            .frame(maxWidth: .infinity, minHeight: CaptureResultPanelController.minimumHeight, alignment: .leading)
            .opticalPanelSurface(radius: DesignTokens.Chrome.panelRadius)
            .environment(\.glanceReduceMotionOverride, reduceMotionOverride)
            .contentShape(.rect)
            .onTapGesture(perform: onTap)
    }

    @ViewBuilder
    private var content: some View {
        switch outcome {
        case .captured:
            EmptyView()
        case .skipped(let reason):
            iconMessageRow(icon: Self.skipIconName(for: reason), tint: DesignTokens.textSecondary, text: Self.skipMessage(reason))
        case .failed(.accessibilityPermission):
            permissionCard(title: "未获得辅助功能权限，无法取词", subtitle: nil, action: onOpenPermissionGuide)
        case .failed(.screenRecordingPermission):
            permissionCard(
                title: "需要「屏幕录制」权限",
                subtitle: "仅在按下快捷键时截取框选区域，取消不留存画面。\n授权后需重启 Glance。",
                action: onOpenScreenRecordingGuide
            )
        case .failed(.screenCaptureFailed(let detail)):
            iconMessageRow(
                icon: "exclamationmark.triangle",
                tint: DesignTokens.Status.warning,
                text: detail.map { "截图失败：\($0)" } ?? "截图失败，请重试"
            )
        }
    }

    private func permissionCard(title: String, subtitle: String?, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                iconMessageRow(icon: "lock.shield", tint: DesignTokens.Status.warning, text: title, singleLine: true)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: DesignTokens.Typography.bodyMeta))
                        .foregroundStyle(DesignTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            PanelRoleButton(title: "去系统设置开启…", role: .primary, action: action)
        }
    }

    private func iconMessageRow(icon: String, tint: Color, text: String, singleLine: Bool = false) -> some View {
        HStack(spacing: DesignTokens.Spacing.small) {
            Image(systemName: icon)
                .font(.system(size: DesignTokens.Typography.bodyControl, weight: .medium))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: DesignTokens.Typography.bodyControl, weight: .medium))
                .foregroundStyle(DesignTokens.textPrimary)
                .fixedSize(horizontal: singleLine, vertical: !singleLine)
        }
    }

    private static func skipMessage(_ reason: CaptureSkipReason) -> String {
        switch reason {
        case .secureInput: "安全输入中，已跳过取词"
        case .passwordField: "密码框，已跳过取词"
        case .concealedContent: "剪贴板标记为敏感内容，已跳过取词"
        case .excludedApp: "当前应用位于隐私排除列表，已跳过取词"
        default: CaptureOutcome.skipped(reason).retryHintMessage ?? "当前应用暂时无法取词，请重新选中后重试"
        }
    }
}
