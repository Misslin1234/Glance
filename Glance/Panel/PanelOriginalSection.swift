import AppKit
import SwiftUI

struct PanelOriginalSection: View {
    let phase: TranslationSession.Phase
    let isSpeaking: Bool
    let isCopied: Bool
    let isSpeechEnabled: Bool
    let speechLanguageCode: String?
    let layout: PanelContentLayout
    let speech: PanelSpeechController
    let onCopyOriginal: (String) -> Void
    let reduceMotion: Bool
    var sidebarStyle: Bool = false
    @Binding var isExpanded: Bool

    @State private var isCollapsing = false
    @State private var measuredHeights: (key: OriginalMeasureKey, collapsed: CGFloat, expanded: CGFloat)?
    @State private var cachedMetrics: (key: OriginalMeasureKey, metrics: OriginalTextMetrics)?
    @State private var originalWidth: CGFloat = 0
    @State private var isHovered = false
    @State private var sidebarFade = ScrollEdgeFadeState()
    @State private var expandedFade = ScrollEdgeFadeState()

    var body: some View {
        if sidebarStyle {
            bilingualSidebarOriginal
        } else {
            inlineMicroQuoteOriginal
        }
    }

    private var bilingualSidebarOriginal: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            HStack(spacing: DesignTokens.Spacing.tight) {
                Text("原文")
                    .font(DesignTokens.Typography.monoMetaFont())
                    .foregroundStyle(DesignTokens.textTertiary)
                Spacer(minLength: 0)
                HStack(spacing: 2) { inlineUtilityButtons }
                    .padding(.trailing, -5)
            }
            ScrollView(.vertical) {
                Text(phase.original)
                    .font(.system(size: layout.originalFontSize))
                    .lineSpacing(layout.originalLineSpacing + 1.5)
                    .foregroundStyle(DesignTokens.textTertiary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    .padding(.bottom, 12)
            }
            .trackScrollEdgeFade($sidebarFade)
            .opticalScrollEdgeFade(top: 6, bottom: 12, state: sidebarFade)
        }
    }

    private var inlineMicroQuoteOriginal: some View {
        let availableWidth = originalWidth > 0
            ? originalWidth
            : max(1, TranslationPanelView.contentWidth - 2 * DesignTokens.Spacing.xLarge - 108)
        let measureKey = OriginalMeasureKey(
            text: phase.original,
            width: availableWidth,
            fontSize: layout.originalFontSize,
            lineLimit: layout.originalLineLimit,
            lineSpacing: layout.originalLineSpacing
        )
        let metrics = cachedMetrics?.key == measureKey ? cachedMetrics!.metrics : measureMetrics(for: measureKey)
        let measured = measuredHeights?.key == measureKey ? measuredHeights : nil
        let maxExpandedHeight = max(layout.minTranslationHeight * 2.5, 144)
        let containerHeight = metrics.targetHeight(
            isExpanded: isExpanded,
            measuredCollapsed: measured?.collapsed ?? 0,
            measuredExpanded: measured?.expanded ?? 0,
            maxExpandedHeight: maxExpandedHeight
        )
        let isTruncated = !isExpanded && !isCollapsing

        return ScrollViewReader { scrollProxy in
            VStack(alignment: .leading, spacing: isExpanded ? DesignTokens.Spacing.tight : 0) {
                if isExpanded {
                    HStack(spacing: DesignTokens.Spacing.tight) {
                        Text("原文")
                            .font(DesignTokens.Typography.monoMetaFont())
                            .foregroundStyle(DesignTokens.textTertiary)
                        Spacer(minLength: 0)
                        trailingControls(showsExpansion: true, scrollProxy: scrollProxy)
                    }
                    .font(.system(size: layout.chromeFontSize))
                }

                HStack(alignment: .top, spacing: isExpanded ? 0 : DesignTokens.Spacing.small) {
                    originalScrollBody(
                        measureKey: measureKey,
                        isTruncated: isTruncated,
                        containerHeight: containerHeight
                    )
                    .trackScrollEdgeFade($expandedFade)
                    .opticalScrollEdgeFade(
                        top: isExpanded ? 6 : 0,
                        bottom: isExpanded ? 8 : 0,
                        state: isExpanded ? expandedFade : ScrollEdgeFadeState()
                    )
                    if !isExpanded {
                        trailingControls(showsExpansion: metrics.needsExpansion, scrollProxy: scrollProxy)
                    }
                }
            }
            .padding(.vertical, 2)
            .leadingMarginRule(
                width: 1.5,
                leadingPadding: 10,
                verticalInset: 2,
                opacity: (isExpanded || isHovered) ? 1.0 : 0.72
            )
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered && !isExpanded ? DesignTokens.InteractionStates.fieldFill : .clear)
            }
            .onHover { isHovered = $0 }
            .onChange(of: measureKey, initial: true) { _, key in
                if cachedMetrics?.key != key { cachedMetrics = (key, measureMetrics(for: key)) }
            }
        }
    }

    private func measureMetrics(for key: OriginalMeasureKey) -> OriginalTextMetrics {
        OriginalTextMetrics(
            text: key.text,
            availableWidth: key.width,
            fontSize: key.fontSize,
            lineLimit: key.lineLimit,
            lineSpacing: key.lineSpacing
        )
    }

    private func originalScrollBody(
        measureKey: OriginalMeasureKey,
        isTruncated: Bool,
        containerHeight: CGFloat
    ) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 0).id("originalTop")
                Text(phase.original)
                    .font(.system(size: layout.originalFontSize))
                    .lineSpacing(layout.originalLineSpacing)
                    .foregroundStyle(DesignTokens.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(isTruncated ? layout.originalLineLimit : nil)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, isExpanded ? 6 : 0)
                    .padding(.bottom, isExpanded ? 8 : 0)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        var entry: (key: OriginalMeasureKey, collapsed: CGFloat, expanded: CGFloat) =
                            measuredHeights?.key == measureKey ? measuredHeights! : (measureKey, 0, 0)
                        if isTruncated { entry.collapsed = height } else { entry.expanded = height }
                        measuredHeights = entry
                    }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { originalWidth = $0 }
        .scrollDisabled(!isExpanded)
        .scrollIndicators(isExpanded ? .automatic : .hidden)
        .frame(height: containerHeight, alignment: .top)
        .clipped()
    }

    @ViewBuilder
    private var inlineUtilityButtons: some View {
        let iconFontSize = max(layout.chromeFontSize - 1, 11)
        PanelIconToggleButton(
            isActive: isSpeaking,
            systemName: isSpeaking ? "stop.fill" : "speaker.wave.2",
            inactiveColor: DesignTokens.textTertiary,
            activeFill: .clear,
            size: 24,
            iconFontSize: iconFontSize,
            reduceMotion: reduceMotion
        ) {
            speech.toggle(text: phase.original, id: PanelPresentation.originalSpeechID, languageCode: speechLanguageCode)
        }
        .disabled(!isSpeechEnabled)
        .help(isSpeaking ? "停止朗读原文" : "朗读原文")
        .accessibilityLabel(isSpeaking ? "停止朗读原文" : "朗读原文")

        PanelIconToggleButton(
            isActive: isCopied,
            systemName: isCopied ? "checkmark" : "doc.on.doc",
            inactiveColor: DesignTokens.textTertiary,
            activeFill: .clear,
            size: 24,
            iconFontSize: iconFontSize,
            reduceMotion: reduceMotion
        ) {
            onCopyOriginal(phase.original)
        }
        .help(isCopied ? "已复制原文" : "复制原文")
        .accessibilityLabel(isCopied ? "已复制原文" : "复制原文")
    }

    private func trailingControls(showsExpansion: Bool, scrollProxy: ScrollViewProxy) -> some View {
        HStack(spacing: 2) {
            if showsExpansion {
                PanelControlButton { toggleExpansion(scrollProxy: scrollProxy) } label: {
                    PanelStableSlotText(
                        text: isExpanded ? "收起" : "展开",
                        candidates: ["展开", "收起"],
                        alignment: .center,
                        reduceMotion: reduceMotion
                    )
                    .font(.system(size: layout.chromeFontSize, weight: .medium))
                    .padding(.horizontal, 6)
                    .frame(minHeight: 24)
                }
                .foregroundStyle(DesignTokens.textSecondary)
                .help(isExpanded ? "收起原文" : "展开原文")
            }
            inlineUtilityButtons
        }
        .padding(.trailing, -5)
        .fixedSize()
    }

    @MainActor
    private func toggleExpansion(scrollProxy: ScrollViewProxy) {
        let animation = DesignTokens.Motion.easeOut(
            DesignTokens.Motion.discreteHeightDuration,
            reduceMotion: reduceMotion
        )
        if !isExpanded {
            isCollapsing = false
            withAnimation(animation) { isExpanded = true }
            return
        }
        if reduceMotion {
            isCollapsing = false
            isExpanded = false
            scrollProxy.scrollTo("originalTop", anchor: .top)
            return
        }
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            isCollapsing = true
            isExpanded = false
            scrollProxy.scrollTo("originalTop", anchor: .top)
        } completion: {
            if !isExpanded { isCollapsing = false }
        }
    }
}

struct OriginalTextMetrics: Equatable, Sendable {
    let fullHeight: CGFloat
    let collapsedLimitHeight: CGFloat
    private let hasText: Bool

    init(text: String, availableWidth: CGFloat, fontSize: CGFloat, lineLimit: Int, lineSpacing: CGFloat) {
        hasText = !text.isEmpty
        let clampedWidth = max(1, availableWidth)
        let clampedLineLimit = max(0, lineLimit)
        let font = NSFont.systemFont(ofSize: fontSize)
        let singleLine = NSLayoutManager().defaultLineHeight(for: font)
        collapsedLimitHeight = CGFloat(clampedLineLimit) * singleLine
            + CGFloat(max(0, clampedLineLimit - 1)) * lineSpacing
        if text.isEmpty {
            fullHeight = 0
        } else {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = lineSpacing
            let measured = NSAttributedString(
                string: text,
                attributes: [.font: font, .paragraphStyle: paragraph]
            ).boundingRect(
                with: NSSize(width: clampedWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            ).height
            fullHeight = ceil(max(0, measured))
        }
    }

    var needsExpansion: Bool { hasText && fullHeight > collapsedLimitHeight + 2 }

    func collapsedHeight(measured: CGFloat) -> CGFloat {
        max(0, measured > 0 ? measured : min(fullHeight, collapsedLimitHeight))
    }

    func expandedHeight(measured: CGFloat, maxHeight: CGFloat) -> CGFloat {
        guard hasText else { return 0 }
        let natural = measured > 0 ? measured : fullHeight
        return max(0, min(max(natural, collapsedLimitHeight), maxHeight))
    }

    func targetHeight(
        isExpanded: Bool,
        measuredCollapsed: CGFloat,
        measuredExpanded: CGFloat,
        maxExpandedHeight: CGFloat
    ) -> CGFloat {
        isExpanded
            ? expandedHeight(measured: measuredExpanded, maxHeight: maxExpandedHeight)
            : collapsedHeight(measured: measuredCollapsed)
    }
}

private struct OriginalMeasureKey: Equatable, Sendable {
    let text: String
    let width: CGFloat
    let fontSize: CGFloat
    let lineLimit: Int
    let lineSpacing: CGFloat
}
