import SwiftUI

struct SettingsNavigationRail: View {
    static let railWidth: CGFloat = DesignTokens.Settings.sidebarWidth
    static let rowHeight: CGFloat = 34
    static let rowCornerRadius: CGFloat = 7
    static let iconSize: CGFloat = 16

    @Binding var selection: SettingsSection
    var focusedSection: FocusState<SettingsSection?>.Binding
    let reduceMotion: Bool

    @State private var hoveredSection: SettingsSection?
    @Namespace private var selectionNamespace

    var body: some View {
        let hoverAnimation = DesignTokens.Motion.easeOut(
            DesignTokens.Motion.controlHoverDuration,
            reduceMotion: reduceMotion
        )
        VStack(alignment: .leading, spacing: 0) {
            masthead
            VStack(spacing: 3) {
                ForEach(SettingsSection.allCases) { item in
                    let isSelected = selection == item
                    let isHovered = hoveredSection == item
                    Button {
                        selection = item
                        focusedSection.wrappedValue = item
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: item.iconName)
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: Self.iconSize, height: Self.iconSize)
                                .scaleEffect(isHovered && !isSelected && !reduceMotion ? 1.04 : 1.0)
                                .animation(hoverAnimation, value: isHovered)
                                .accessibilityHidden(true)
                            Text(item.rawValue)
                                .font(.system(
                                    size: DesignTokens.Typography.bodyControl,
                                    weight: isSelected ? .medium : .regular
                                ))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(
                            isSelected
                                ? DesignTokens.Brand.accentInk
                                : (isHovered ? DesignTokens.textPrimary : DesignTokens.textSecondary)
                        )
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
                        .selectableListRow(
                            isSelected: isSelected,
                            isHovered: isHovered,
                            cornerRadius: Self.rowCornerRadius,
                            namespace: selectionNamespace,
                            selectionID: "settingsSelectedRow"
                        )
                    }
                    .buttonStyle(.plain)
                    .focused(focusedSection, equals: item)
                    .accessibilityLabel(item.rawValue)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .onHover { hovering in
                        if hovering {
                            hoveredSection = item
                        } else if hoveredSection == item {
                            hoveredSection = nil
                        }
                    }
                }
            }
            .animation(hoverAnimation, value: hoveredSection)
            .padding(.horizontal, 12)
            Spacer(minLength: 0)
        }
        .animation(hoverAnimation, value: selection)
        .padding(.bottom, DesignTokens.Settings.navigationBottomPadding)
        .frame(width: Self.railWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(DesignTokens.Settings.navigationBackground)
        .onDisappear { hoveredSection = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("设置分类")
        .onMoveCommand { direction in
            let cases = SettingsSection.allCases
            let current = focusedSection.wrappedValue ?? selection
            guard let index = cases.firstIndex(of: current),
                  direction == .up || direction == .down else { return }
            let nextIndex = index + (direction == .up ? -1 : 1)
            guard cases.indices.contains(nextIndex) else { return }
            selection = cases[nextIndex]
            focusedSection.wrappedValue = cases[nextIndex]
        }
    }

    private var masthead: some View {
        HStack(spacing: 8) {
            GlanceBracketMark(size: 16)
            Text("Glance")
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(DesignTokens.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Glance 设置")
    }
}
