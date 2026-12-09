import SwiftUI

enum PanelControlRole: Equatable, Sendable {
    case primary
    case secondary
    case icon
    case destructiveText
}

struct PanelRoleButtonStyle: ButtonStyle {
    private struct VisualState: Equatable {
        let isEnabled: Bool
        let isHovered: Bool
        let isPressed: Bool
    }

    let role: PanelControlRole
    let hovered: Bool
    var isCapsule: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    func makeBody(configuration: Configuration) -> some View {
        let state = VisualState(
            isEnabled: isEnabled,
            isHovered: hovered && isEnabled,
            isPressed: configuration.isPressed && isEnabled
        )
        let animation = DesignTokens.Motion.easeOut(
            DesignTokens.Motion.controlHoverDuration,
            reduceMotion: reduceMotion
        )

        configuration.label
            .foregroundStyle(foregroundColor(for: state))
            .background {
                backgroundView(for: state)
                    .shadow(
                        color: shadowColor(for: state),
                        radius: role == .primary ? 2 : 0,
                        y: role == .primary ? 1 : 0
                    )
                    .animation(animation, value: state)
            }
            .overlay {
                if isFocused && isEnabled {
                    focusRingView
                }
            }
            .contentShape(isCapsule ? AnyShape(Capsule(style: .continuous)) : AnyShape(RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)))
    }

    @ViewBuilder
    private var focusRingView: some View {
        if isCapsule {
            Capsule(style: .continuous)
                .strokeBorder(DesignTokens.Brand.accentInk.opacity(0.7), lineWidth: 1.75)
        } else {
            RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                .strokeBorder(DesignTokens.Brand.accentInk.opacity(0.7), lineWidth: 1.75)
        }
    }

    @ViewBuilder
    private func backgroundView(for state: VisualState) -> some View {
        let fill = fillColor(for: state)
        let border = borderColor(for: state)
        if isCapsule {
            styledShape(Capsule(style: .continuous), fill: fill, border: border)
        } else {
            styledShape(
                RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous),
                fill: fill,
                border: border
            )
        }
    }

    private func styledShape<S: InsettableShape>(_ shape: S, fill: Color, border: Color?) -> some View {
        shape.fill(fill).overlay {
            if let border {
                shape.strokeBorder(border, lineWidth: DesignTokens.Chrome.borderWidth)
            }
        }
    }

    private func foregroundColor(for state: VisualState) -> Color {
        guard state.isEnabled else { return DesignTokens.textTertiary }
        return switch role {
        case .primary: DesignTokens.Brand.primaryActionInk
        case .secondary: DesignTokens.textPrimary
        case .icon: DesignTokens.textSecondary
        case .destructiveText: DesignTokens.Status.danger
        }
    }

    private func fillColor(for state: VisualState) -> Color {
        switch role {
        case .primary:
            guard state.isEnabled else { return DesignTokens.InteractionStates.fieldFill }
            if state.isPressed { return DesignTokens.Brand.primaryActionHover.opacity(0.92) }
            return state.isHovered ? DesignTokens.Brand.primaryActionHover : DesignTokens.Brand.primaryAction
        case .secondary:
            guard state.isEnabled else { return DesignTokens.InteractionStates.fieldFill.opacity(0.5) }
            if state.isPressed { return DesignTokens.InteractionStates.pressedFill }
            return state.isHovered ? DesignTokens.InteractionStates.hoverFill : DesignTokens.InteractionStates.fieldFill
        case .icon:
            guard state.isEnabled else { return .clear }
            if state.isPressed { return DesignTokens.InteractionStates.pressedFill }
            return state.isHovered ? DesignTokens.InteractionStates.hoverFill : .clear
        case .destructiveText:
            guard state.isEnabled else { return .clear }
            if state.isPressed { return DesignTokens.Status.danger.opacity(colorScheme == .dark ? 0.18 : 0.14) }
            if state.isHovered { return DesignTokens.Status.danger.opacity(colorScheme == .dark ? 0.12 : 0.08) }
            return .clear
        }
    }

    private func borderColor(for state: VisualState) -> Color? {
        guard role == .secondary else { return nil }
        return state.isEnabled
            ? DesignTokens.Chrome.hairlineBorder
            : DesignTokens.Chrome.hairlineBorder.opacity(0.5)
    }

    private func shadowColor(for state: VisualState) -> Color {
        guard role == .primary, state.isEnabled else { return .clear }
        return Color.black.opacity(colorScheme == .dark ? 0.24 : 0.10)
    }
}

struct PanelControlStyle: ButtonStyle {
    private enum FillState: Equatable {
        case resting, hovered, pressed
    }

    var restingFill: Color = .clear
    let hovered: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    func makeBody(configuration: Configuration) -> some View {
        let state: FillState = !isEnabled ? .resting : (configuration.isPressed ? .pressed : (hovered ? .hovered : .resting))
        let fill: Color = switch state {
        case .resting: restingFill
        case .hovered: DesignTokens.InteractionStates.hoverFill
        case .pressed: DesignTokens.InteractionStates.pressedFill
        }
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                    .fill(fill)
                    .animation(
                        DesignTokens.Motion.easeOut(DesignTokens.Motion.controlHoverDuration, reduceMotion: reduceMotion),
                        value: state
                    )
            }
            .overlay {
                if isFocused && isEnabled {
                    RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                        .strokeBorder(DesignTokens.Brand.accentInk.opacity(0.7), lineWidth: 1.75)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous))
    }
}
