import SwiftUI

struct FollowUpSourceView: View {
    enum Mode {
        case stickyStrip(expanded: Bool, onToggleExpanded: () -> Void)
        case drawer
    }

    let mode: Mode
    let originalText: String
    let textSize: CGFloat
    var lineSpacing: CGFloat = DesignTokens.Typography.originalLineSpacing
    var availableWidth: CGFloat = DesignTokens.FollowUp.minimumSize.width
    let isCopied: Bool
    let reduceMotion: Bool
    let onCopy: () -> Void

    @State private var scrollFade = ScrollEdgeFadeState()
    @State private var measuredBodyWidth: CGFloat = 0
    @State private var cachedStickyExpansion: (key: StickyMeasureKey, needsExpansion: Bool)?
    @Environment(\.colorScheme) private var colorScheme

    private var lineCount: Int {
        originalText.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    private var isDrawer: Bool {
        if case .drawer = mode { true } else { false }
    }

    private var effectiveStickyWidth: CGFloat {
        measuredBodyWidth > 0
            ? measuredBodyWidth
            : max(1, availableWidth - 2 * DesignTokens.Spacing.xLarge - 10)
    }

    private var stickyMeasureKey: StickyMeasureKey? {
        guard !isDrawer else { return nil }
        return StickyMeasureKey(
            width: effectiveStickyWidth,
            fontSize: textSize,
            lineSpacing: lineSpacing,
            text: originalText
        )
    }

    private var showsStickyExpansionToggle: Bool {
        guard case .stickyStrip(let expanded, _) = mode else { return false }
        if expanded { return true }
        guard let key = stickyMeasureKey else { return false }
        return cachedStickyExpansion?.key == key
            ? cachedStickyExpansion!.needsExpansion
            : measureStickyExpansion(for: key)
    }

    private func measureStickyExpansion(for key: StickyMeasureKey) -> Bool {
        OriginalTextMetrics(
            text: key.text,
            availableWidth: key.width,
            fontSize: key.fontSize,
            lineLimit: 2,
            lineSpacing: key.lineSpacing
        ).needsExpansion
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isDrawer ? DesignTokens.Spacing.small : 6) {
            HStack(spacing: DesignTokens.Spacing.small) {
                HStack(spacing: 6) {
                    Text("原文")
                        .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                        .foregroundStyle(DesignTokens.textTertiary)
                    if !isDrawer, lineCount > 1 {
                        Text("\(lineCount) 行")
                            .font(DesignTokens.Typography.monoMetaFont())
                            .foregroundStyle(DesignTokens.textTertiary)
                    }
                }
                Spacer(minLength: 4)
                if case .stickyStrip(let expanded, let onToggle) = mode, showsStickyExpansionToggle {
                    PanelRoleButton(
                        title: expanded ? "收起" : "展开",
                        systemImage: expanded ? "chevron.up" : "chevron.down",
                        role: .secondary,
                        action: onToggle
                    )
                    .accessibilityLabel(expanded ? "收起原文预览" : "展开完整原文")
                    .help(expanded ? "收起原文预览" : "展开完整原文")
                }
                PanelIconToggleButton(
                    isActive: isCopied,
                    systemName: isCopied ? "checkmark" : "doc.on.doc",
                    reduceMotion: reduceMotion,
                    action: onCopy
                )
                .accessibilityLabel("复制原文")
                .help(isCopied ? "已复制原文" : "复制原文")
            }

            switch mode {
            case .drawer:
                ScrollView {
                    sourceBodyText
                        .padding(.top, 2)
                        .leadingMarginRule(width: 1.5, leadingPadding: 10, verticalInset: 2, opacity: 0.85)
                        .padding(.bottom, 14)
                }
                .trackScrollEdgeFade($scrollFade)
                .opticalScrollEdgeFade(top: 6, bottom: 14, state: scrollFade)
            case .stickyStrip(let expanded, _):
                Group {
                    if expanded {
                        ScrollView {
                            sourceBodyText.padding(.top, 6).padding(.bottom, 12)
                        }
                        .frame(maxHeight: DesignTokens.FollowUp.stickyStripMaxHeight)
                        .trackScrollEdgeFade($scrollFade)
                        .opticalScrollEdgeFade(top: 6, bottom: 12, state: scrollFade)
                    } else {
                        sourceBodyText.lineLimit(2)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if abs(measuredBodyWidth - width) > 0.5 { measuredBodyWidth = width }
                }
                .leadingMarginRule(width: 1.5, leadingPadding: 10, verticalInset: 2, opacity: 0.85)
            }
        }
        .padding(.horizontal, isDrawer ? 16 : DesignTokens.Spacing.xLarge)
        .padding(.top, isDrawer ? DesignTokens.Spacing.xLarge : 10)
        .padding(.bottom, isDrawer ? 12 : 10)
        .frame(maxHeight: isDrawer ? .infinity : nil, alignment: .topLeading)
        .background(
            colorScheme == .dark
                ? Color.white.opacity(0.025)
                : DesignTokens.Brand.cobalt.opacity(isDrawer ? 0.018 : 0.02)
        )
        .onChange(of: stickyMeasureKey, initial: true) { _, key in
            guard let key, cachedStickyExpansion?.key != key else { return }
            cachedStickyExpansion = (key, measureStickyExpansion(for: key))
        }
    }

    private var sourceBodyText: some View {
        Text(originalText)
            .font(.system(size: textSize))
            .lineSpacing(lineSpacing)
            .foregroundStyle(DesignTokens.textSecondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StickyMeasureKey: Equatable, Sendable {
    let width: CGFloat
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let text: String
}
