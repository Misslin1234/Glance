import AppKit
import SwiftUI

enum HintBarDismissReason: Equatable, Sendable {
    case standard
    case actionHandoff
}

@MainActor
protocol HintBarPresenting {
    var isShown: Bool { get }
    var barFrame: CGRect? { get }
    var currentHotZone: CGRect? { get }

    func show(selectionFrame: CGRect?, mouse: NSPoint, customActions: [CustomActionConfig], onAction: @escaping (HintAction) -> Void)
    func dismiss()
    func dismiss(reason: HintBarDismissReason)
}

extension HintBarPresenting {
    func dismiss(reason: HintBarDismissReason) { dismiss() }
}

@MainActor
final class HintBarController: HintBarPresenting {
    private static let hotZoneMargin: CGFloat = 40

    private var panel: NonActivatingPanel?
    private var hotZone: CGRect?
    private let customReduceMotion: (() -> Bool)?

    init(reduceMotion: (() -> Bool)? = nil) {
        self.customReduceMotion = reduceMotion
    }

    isolated deinit {
        panel?.close()
    }

    var isShown: Bool { panel != nil }
    var barFrame: CGRect? { panel?.frame }
    var currentHotZone: CGRect? { hotZone }

    private var shouldReduceMotion: Bool {
        customReduceMotion?() ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func show(selectionFrame: CGRect?, mouse: NSPoint, customActions: [CustomActionConfig], onAction: @escaping (HintAction) -> Void) {
        dismiss()

        let hosting = NSHostingController(
            rootView: HintBarView(customActions: customActions.filter(\.isConfigured), onAction: onAction)
                .environment(\.glanceReduceMotionOverride, customReduceMotion?())
        )
        let panel = NonActivatingPanel.floating(contentViewController: hosting)
        panel.acceptsMouseMovedEvents = true
        let size = hosting.view.fittingSize
        panel.setContentSize(NSSize(width: max(size.width, 36), height: max(size.height, 28)))
        let sanitizedSelection = HintBarGeometry.sanitizedSelectionFrame(
            selectionFrame,
            screens: NSScreen.screens.map(\.frame)
        )
        let anchor = sanitizedSelection.map { NSPoint(x: $0.midX, y: $0.midY) } ?? mouse
        panel.setFrameOrigin(
            HintBarGeometry.origin(
                selection: sanitizedSelection,
                mouse: mouse,
                barSize: panel.frame.size,
                visible: ScreenAnchor.visibleFrame(containing: anchor)
            )
        )
        let finalFrame = panel.frame
        FloatingPanelMotion.appear(
            panel,
            rise: DesignTokens.Motion.hintBarRise,
            duration: DesignTokens.Motion.hintBarAppearDuration,
            reduceMotion: shouldReduceMotion
        )

        self.panel = panel
        hotZone = HintBarGeometry.hotZone(bar: finalFrame, selection: sanitizedSelection, margin: Self.hotZoneMargin)
    }

    func dismiss() { dismiss(reason: .standard) }

    func dismiss(reason: HintBarDismissReason) {
        guard let panel else { return }
        self.panel = nil
        hotZone = nil
        panel.ignoresMouseEvents = true
        FloatingPanelMotion.fadeOutAndClose(
            panel,
            duration: DesignTokens.Motion.hintBarDismissDuration,
            reduceMotion: shouldReduceMotion,
            contractScale: reason == .actionHandoff ? DesignTokens.Motion.hintBarContractScale : nil
        )
    }
}

private struct HintBarView: View {
    let customActions: [CustomActionConfig]
    let onAction: (HintAction) -> Void

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.tight) {
            HintBarKeyButton(action: .translate, isPrimary: true, onAction: onAction)
            HintBarKeyButton(action: .explain, isPrimary: false, onAction: onAction)
            ForEach(customActions) { config in
                HintBarKeyButton(action: .custom(config), isPrimary: false, onAction: onAction)
            }
        }
        .padding(DesignTokens.Spacing.tight)
        .opticalPanelSurface(radius: 11, style: .translucentBar())
    }
}

private struct HintBarKeyButton: View {
    let action: HintAction
    let isPrimary: Bool
    let onAction: (HintAction) -> Void
    @State private var hovered = false

    var body: some View {
        let label = Text(action.title)
            .font(.system(size: DesignTokens.Typography.hintBarKey, weight: isPrimary ? .semibold : .regular))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .frame(minHeight: DesignTokens.Panel.controlHeight)

        Button(action: { onAction(action) }) { label }
            .buttonStyle(HintBarKeyStyle(isPrimary: isPrimary, hovered: hovered))
            .onHover { hovered = $0 }
            .accessibilityLabel(action == .translate ? "翻译选中文字" : action == .explain ? "解释选中文字" : action.title)
    }
}

private struct HintBarKeyStyle: ButtonStyle {
    let isPrimary: Bool
    let hovered: Bool
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride

    func makeBody(configuration: Configuration) -> some View {
        let reduceMotion = DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
        let state = configuration.isPressed ? 2 : (hovered ? 1 : 0)
        let fill: Color = switch state {
        case 2: DesignTokens.InteractionStates.pressedFill
        case 1: DesignTokens.InteractionStates.hoverFill
        default: .clear
        }
        let foreground: Color = state > 0
            ? DesignTokens.Brand.accentInk
            : (isPrimary ? DesignTokens.textPrimary : DesignTokens.textSecondary)
        configuration.label
            .foregroundStyle(foreground)
            .background {
                RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                    .fill(fill)
            }
            .animation(
                DesignTokens.Motion.easeOut(DesignTokens.Motion.controlHoverDuration, reduceMotion: reduceMotion),
                value: state
            )
            .contentShape(.rect)
    }
}
