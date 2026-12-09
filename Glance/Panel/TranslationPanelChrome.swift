import SwiftUI

struct PanelRoleButton<Label: View>: View {
    let role: PanelControlRole
    let isCapsule: Bool
    let buttonRole: ButtonRole?
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovered = false

    init(
        role: PanelControlRole,
        isCapsule: Bool = false,
        buttonRole: ButtonRole? = nil,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.role = role
        self.isCapsule = isCapsule
        self.buttonRole = buttonRole
        self.action = action
        self.label = label
    }

    var body: some View {
        Button(role: buttonRole, action: action, label: label)
            .buttonStyle(PanelRoleButtonStyle(role: role, hovered: hovered, isCapsule: isCapsule))
            .onHover { hovered = $0 }
    }
}

struct PanelRoleTitleLabel: View {
    let title: String
    let systemImage: String?
    let horizontalPadding: CGFloat

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(size: DesignTokens.Typography.bodyControl, weight: .medium))
        }
        .padding(.horizontal, horizontalPadding)
        .frame(minHeight: DesignTokens.Panel.controlHeight)
    }
}

extension PanelRoleButton where Label == PanelRoleTitleLabel {
    init(
        title: String,
        systemImage: String? = nil,
        role: PanelControlRole = .primary,
        isCapsule: Bool = false,
        buttonRole: ButtonRole? = nil,
        action: @escaping () -> Void
    ) {
        self.init(role: role, isCapsule: isCapsule, buttonRole: buttonRole, action: action) {
            PanelRoleTitleLabel(
                title: title,
                systemImage: systemImage,
                horizontalPadding: role == .destructiveText ? 8 : 12
            )
        }
    }
}

struct PanelControlButton<Label: View>: View {
    let restingFill: Color
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovered = false

    init(
        restingFill: Color = .clear,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.restingFill = restingFill
        self.action = action
        self.label = label
    }

    var body: some View {
        Button(action: action, label: label)
            .buttonStyle(PanelControlStyle(restingFill: restingFill, hovered: hovered))
            .onHover { hovered = $0 }
    }
}

struct PanelMoreMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        // macOS 把 Menu 标签抽取成原生按钮，标签内部的 onHover 不注册跟踪区域。
        // 反馈必须包住完整菜单，28pt 框也放在原生按钮外，避免缩回图标固有尺寸。
        MenuHoverFill {
            Menu(content: content) {
                Image(systemName: "ellipsis").frame(width: 28, height: 28)
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .frame(width: 28, height: 28)
        }
    }
}

enum PanelMenuAppearance {
    case text
    case inline
    case compactCapsule
}

struct PanelCornerGrip: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 1, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 1))
        path.move(to: CGPoint(x: rect.minX + 4.5, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 4.5))
        return path
    }
}

struct PanelSelectionMenu<Content: View, Label: View>: View {
    var appearance: PanelMenuAppearance = .text
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label

    var body: some View {
        let horizontalPadding: CGFloat = switch appearance {
        case .inline: 5
        case .compactCapsule: 6
        case .text: DesignTokens.Spacing.small
        }
        let verticalPadding: CGFloat = appearance == .text ? DesignTokens.Spacing.tight : 2
        let minHeight: CGFloat = appearance == .compactCapsule ? 22 : DesignTokens.Panel.controlHeight
        let menu = Menu(content: content, label: label)
            .menuStyle(.borderlessButton)
        MenuHoverFill(isCapsule: appearance == .compactCapsule) {
            Group {
                if appearance == .inline {
                    menu.menuIndicator(.hidden)
                } else {
                    menu
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(minHeight: minHeight)
        }
    }
}

struct PanelIconToggleButton: View {
    let isActive: Bool
    let systemName: String
    var activeColor: Color = DesignTokens.Brand.accentInk
    var inactiveColor: Color = DesignTokens.textSecondary
    var activeFill: Color = DesignTokens.Brand.accentSoftFill
    var size: CGFloat = DesignTokens.Panel.controlHeight
    var iconFontSize: CGFloat = DesignTokens.Typography.bodyMeta
    let reduceMotion: Bool
    let action: () -> Void

    var body: some View {
        PanelControlButton(restingFill: isActive ? activeFill : .clear, action: action) {
            PanelMorphIcon(systemName: systemName, reduceMotion: reduceMotion)
                .font(.system(size: iconFontSize, weight: .medium))
                .frame(width: size, height: size)
        }
        .foregroundStyle(isActive ? activeColor : inactiveColor)
        .animation(
            DesignTokens.Motion.easeOut(DesignTokens.Motion.controlStateDuration, reduceMotion: reduceMotion),
            value: isActive
        )
    }
}

struct CopyActionButton: View {
    let isCopied: Bool
    let title: String
    var copiedTitle: String = "已复制"
    var candidates: [String]? = nil
    var emphasized: Bool = false
    var horizontalPadding: CGFloat = 10
    var fontSize: CGFloat = DesignTokens.Typography.bodyControl
    var iconSize: CGFloat = DesignTokens.Typography.bodyMeta
    var isEnabled: Bool = true
    let reduceMotion: Bool
    let action: () -> Void

    var body: some View {
        let restingFill: Color = !isEnabled
            ? DesignTokens.InteractionStates.fieldFill.opacity(0.5)
            : (isCopied ? DesignTokens.Brand.accentSoftFill : DesignTokens.InteractionStates.fieldFill)
        let borderColor: Color = !isEnabled
            ? DesignTokens.Chrome.hairlineBorder.opacity(0.5)
            : (isCopied ? DesignTokens.Brand.accentInk.opacity(0.22) : DesignTokens.Chrome.hairlineBorder)
        let foregroundColor: Color = !isEnabled
            ? DesignTokens.textTertiary
            : (isCopied ? DesignTokens.Brand.accentInk : (emphasized ? DesignTokens.textPrimary : DesignTokens.textSecondary))

        PanelControlButton(restingFill: restingFill, action: action) {
            HStack(spacing: 5) {
                PanelMorphIcon(systemName: isCopied ? "checkmark" : "doc.on.doc", reduceMotion: reduceMotion)
                    .font(.system(size: iconSize, weight: .medium))
                    .frame(width: 13)
                PanelStableSlotText(
                    text: isCopied ? copiedTitle : title,
                    candidates: candidates ?? [title, copiedTitle],
                    alignment: .center,
                    reduceMotion: reduceMotion
                )
                .font(.system(size: fontSize, weight: .medium))
            }
            .lineLimit(1)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(height: DesignTokens.Panel.controlHeight)
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: DesignTokens.Chrome.borderWidth)
            }
        }
        .animation(
            DesignTokens.Motion.easeOut(DesignTokens.Motion.controlStateDuration, reduceMotion: reduceMotion),
            value: isCopied
        )
        .disabled(!isEnabled)
    }
}

struct PanelMorphIcon: View {
    let systemName: String
    let reduceMotion: Bool

    var body: some View {
        Image(systemName: systemName)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace.offUp))
            .animation(
                DesignTokens.Motion.easeOut(DesignTokens.Motion.controlStateDuration, reduceMotion: reduceMotion),
                value: systemName
            )
    }
}

struct PanelStableSlotText: View {
    let text: String
    let candidates: [String]
    var alignment: Alignment = .leading
    let reduceMotion: Bool

    var body: some View {
        ZStack(alignment: alignment) {
            ForEach(Array(candidates.enumerated()), id: \.offset) { _, candidate in
                Text(candidate)
                    .hidden()
                    .accessibilityHidden(true)
            }
            Text(text)
                .contentTransition(reduceMotion ? .identity : .opacity)
                .animation(
                    DesignTokens.Motion.easeOut(DesignTokens.Motion.controlStateDuration, reduceMotion: reduceMotion),
                    value: text
                )
        }
    }
}

private struct MenuHoverFill<Content: View>: View {
    var restingFill: Color = .clear
    var isCapsule: Bool = false
    @ViewBuilder let content: () -> Content
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride
    @State private var hovered = false

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    var body: some View {
        let isHovered = hovered && isEnabled
        let fill = isHovered ? DesignTokens.InteractionStates.hoverFill : restingFill
        let shape = isCapsule
            ? AnyShape(Capsule(style: .continuous))
            : AnyShape(RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous))
        content()
            .background {
                shape
                    .fill(fill)
                    .animation(
                        DesignTokens.Motion.easeOut(DesignTokens.Motion.controlHoverDuration, reduceMotion: reduceMotion),
                        value: isHovered
                    )
            }
            .contentShape(.rect)
            .onHover { hovered = $0 }
    }
}
