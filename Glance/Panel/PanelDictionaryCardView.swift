import SwiftUI

struct PanelDictionaryCardView: View, Equatable {
    let entry: LocalDictionary.Entry
    let isEnglishExpanded: Bool
    var isSpeaking: Bool = false
    var isCopied: Bool = false
    var isSpeechEnabled: Bool = true
    let translationFontSize: CGFloat
    let originalFontSize: CGFloat
    var translationLineSpacing: CGFloat = DesignTokens.Typography.translationLineSpacing
    var originalLineSpacing: CGFloat = DesignTokens.Typography.originalLineSpacing
    let reduceMotion: Bool
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast
    let onToggleEnglish: () -> Void
    var onSpeakHeadword: (() -> Void)? = nil
    var onCopyHeadword: (() -> Void)? = nil

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry
            && lhs.isEnglishExpanded == rhs.isEnglishExpanded
            && lhs.isSpeaking == rhs.isSpeaking
            && lhs.isCopied == rhs.isCopied
            && lhs.isSpeechEnabled == rhs.isSpeechEnabled
            && lhs.translationFontSize == rhs.translationFontSize
            && lhs.originalFontSize == rhs.originalFontSize
            && lhs.translationLineSpacing == rhs.translationLineSpacing
            && lhs.originalLineSpacing == rhs.originalLineSpacing
            && lhs.reduceMotion == rhs.reduceMotion
            && lhs.colorScheme == rhs.colorScheme
            && lhs.contrast == rhs.contrast
    }

    private var parsedTags: (plain: [String], starTag: (title: String, count: Int)?) {
        var plain: [String] = []
        var starTag: (String, Int)?
        for tag in entry.tags {
            let stars = tag.filter { $0 == "★" }.count
            if stars > 0 {
                let clean = tag.replacingOccurrences(of: "★", with: "").trimmingCharacters(in: .whitespaces)
                starTag = (clean.isEmpty ? "柯林斯" : clean, stars)
            } else {
                plain.append(tag)
            }
        }
        return (plain, starTag)
    }

    var body: some View {
        let headwordSize = translationFontSize + DesignTokens.Typography.dictionaryHeadwordOffset

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                HStack(alignment: .top, spacing: DesignTokens.Spacing.small) {
                    headwordAndPhonetic(headwordSize: headwordSize)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if onSpeakHeadword != nil || onCopyHeadword != nil {
                        headwordUtilityButtons
                            .padding(.trailing, -6)
                            .fixedSize()
                    }
                }
                if !entry.tags.isEmpty { tagsStrip }
                if let note = entry.inflection?.note {
                    Text(note)
                        .font(.system(size: originalFontSize))
                        .lineSpacing(originalLineSpacing)
                        .foregroundStyle(DesignTokens.textSecondary)
                        .textSelection(.enabled)
                }
            }

            definitionList(
                entry.chineseDefinitions,
                fontSize: translationFontSize,
                lineSpacing: translationLineSpacing,
                glossColor: DesignTokens.textPrimary,
                spacing: 7,
                appliesCJKSpacing: true
            )

            if !entry.englishDefinitions.isEmpty {
                let toggleTitle = isEnglishExpanded ? "收起英英释义" : "展开英英释义"
                VStack(alignment: .leading, spacing: 0) {
                    PanelControlButton {
                        withAnimation(
                            DesignTokens.Motion.easeOut(
                                DesignTokens.Motion.discreteHeightDuration,
                                reduceMotion: reduceMotion
                            )
                        ) {
                            onToggleEnglish()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .rotationEffect(.degrees(isEnglishExpanded ? 90 : 0))
                                .accessibilityHidden(true)
                            PanelStableSlotText(
                                text: toggleTitle,
                                candidates: ["展开英英释义", "收起英英释义"],
                                alignment: .leading,
                                reduceMotion: reduceMotion
                            )
                        }
                        .font(.system(size: DesignTokens.Typography.meta, weight: .medium))
                        .foregroundStyle(DesignTokens.textSecondary)
                        .padding(.horizontal, 5)
                        .frame(minHeight: 24)
                    }
                    .padding(.leading, -5)
                    .accessibilityLabel(toggleTitle)

                    VStack(alignment: .leading, spacing: 0) {
                        if isEnglishExpanded {
                            definitionList(
                                entry.englishDefinitions,
                                fontSize: originalFontSize,
                                lineSpacing: originalLineSpacing,
                                glossColor: DesignTokens.textSecondary,
                                spacing: DesignTokens.Spacing.tight
                            )
                            .padding(.top, 6)
                            .padding(.leading, 8)
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                }
            }
        }
    }

    @ViewBuilder
    private var tagsStrip: some View {
        let groups = parsedTags
        let plainView: Text? = groups.plain.isEmpty ? nil : Text(groups.plain.joined(separator: " · "))
            .font(DesignTokens.Typography.monoMetaFont())
            .foregroundStyle(DesignTokens.textTertiary)
        let starView = groups.starTag.map { star in
            let filledCount = min(max(star.count, 0), 5)
            let starsString = String(repeating: "★", count: filledCount) + String(repeating: "☆", count: 5 - filledCount)
            return HStack(spacing: 4) {
                Text(starsString)
                    .font(DesignTokens.Typography.monoMetaFont())
                    .foregroundStyle(DesignTokens.textTertiary)
                Text(star.title)
                    .font(DesignTokens.Typography.monoMetaFont())
                    .foregroundStyle(DesignTokens.textTertiary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(star.title) \(star.count) 星")
        }

        ViewThatFits(in: .horizontal) {
            HStack(spacing: DesignTokens.Spacing.small) {
                if let plainView { plainView.fixedSize(horizontal: true, vertical: false) }
                if let starView { starView.fixedSize(horizontal: true, vertical: false) }
            }
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.tight) {
                if let plainView { plainView }
                if let starView { starView }
            }
        }
    }

    @ViewBuilder
    private func headwordAndPhonetic(headwordSize: CGFloat) -> some View {
        let headwordText = Text(entry.headword)
            .font(DesignTokens.Typography.displaySerifFont(size: headwordSize, weight: .medium))
            .tracking(-0.45)
            .foregroundStyle(DesignTokens.textPrimary)
            .textSelection(.enabled)

        if let rawPhonetic = entry.phonetic, !rawPhonetic.isEmpty {
            let phoneticText = Text("/\(rawPhonetic)/")
                .font(DesignTokens.Typography.monoMetaFont())
                .foregroundStyle(DesignTokens.textTertiary)
                .textSelection(.enabled)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.medium) {
                    headwordText.fixedSize(horizontal: true, vertical: false)
                    phoneticText.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    headwordText
                    phoneticText
                }
            }
        } else {
            headwordText
        }
    }

    private var headwordUtilityButtons: some View {
        HStack(spacing: 2) {
            if let onSpeakHeadword {
                PanelIconToggleButton(
                    isActive: isSpeaking,
                    systemName: isSpeaking ? "stop.fill" : "speaker.wave.2",
                    size: 26,
                    iconFontSize: DesignTokens.Typography.meta,
                    reduceMotion: reduceMotion,
                    action: onSpeakHeadword
                )
                .disabled(!isSpeechEnabled)
                .help(isSpeaking ? "停止朗读原文" : "朗读原文")
                .accessibilityLabel(isSpeaking ? "停止朗读原文" : "朗读原文")
            }

            if let onCopyHeadword {
                PanelIconToggleButton(
                    isActive: isCopied,
                    systemName: isCopied ? "checkmark" : "doc.on.doc",
                    size: 26,
                    iconFontSize: DesignTokens.Typography.meta,
                    reduceMotion: reduceMotion,
                    action: onCopyHeadword
                )
                .help("复制原文")
                .accessibilityLabel(isCopied ? "已复制原文" : "复制原文")
            }
        }
    }

    private func definitionList(
        _ definitions: [String],
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        glossColor: Color,
        spacing: CGFloat,
        appliesCJKSpacing: Bool = false
    ) -> some View {
        let parsed = definitions.map { raw -> (raw: String, pos: String?, gloss: String) in
            let parts = Self.splitDefinitionLine(raw)
            return (raw, Self.formattedPOS(parts.pos), parts.gloss)
        }
        let posColumnWidth = Self.posColumnWidth(for: parsed.compactMap(\.pos))
        let indexWidth: CGFloat = definitions.count >= 10 ? 22 : 16
        return VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(parsed.enumerated()), id: \.offset) { index, item in
                let displayGloss = appliesCJKSpacing ? DesignTokens.Typography.cjkSpaced(item.gloss) : item.gloss
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.small) {
                    Text("\(index + 1).")
                        .font(DesignTokens.Typography.monoMetaFont())
                        .foregroundStyle(DesignTokens.textTertiary)
                        .frame(width: indexWidth, alignment: .trailing)
                    if let posColumnWidth {
                        Text(item.pos ?? "")
                            .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                            .tracking(0.5)
                            .foregroundStyle(DesignTokens.textTertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: posColumnWidth, alignment: .leading)
                    }
                    Text(displayGloss)
                        .font(.system(size: fontSize))
                        .lineSpacing(lineSpacing)
                        .foregroundStyle(glossColor)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.raw)
            }
        }
    }

    private static func formattedPOS(_ pos: String?) -> String? {
        guard let pos else { return nil }
        let cleaned = pos.replacingOccurrences(of: ".", with: "").uppercased()
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func posColumnWidth(for labels: [String]) -> CGFloat? {
        guard let maxCount = labels.map(\.count).max(), maxCount > 0 else { return nil }
        return max(26, min(52, CGFloat(maxCount) * 7 + 2))
    }

    private static func splitDefinitionLine(_ line: String) -> (pos: String?, gloss: String) {
        if let dotRange = line.range(of: ". ") {
            let prefix = String(line[..<dotRange.lowerBound])
            if !prefix.isEmpty, prefix.count <= 6,
               prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "/" || $0 == ".") }) {
                return (prefix + ".", String(line[dotRange.upperBound...]))
            }
        }
        return (nil, line)
    }
}
