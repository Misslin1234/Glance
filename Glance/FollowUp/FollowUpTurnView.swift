import AppKit
import SwiftUI

struct FollowUpTurnView: View {
    let turn: FollowUpSession.Turn
    let bodySize: CGFloat
    let markdownScale: CGFloat
    var translationLineSpacing: CGFloat = DesignTokens.Typography.translationLineSpacing
    var originalLineSpacing: CGFloat = DesignTokens.Typography.originalLineSpacing
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast
    let reduceMotion: Bool
    let reduceMotionOverride: Bool?
    let isQuestionExpanded: Bool
    let isCopied: Bool
    let canRetry: Bool
    let onToggleQuestionExpanded: () -> Void
    let onRetry: () -> Void
    let onCopyAnswer: () -> Void

    @State private var questionWidth: CGFloat = 400
    @State private var expansionCache = QuestionExpansionCache()

    var body: some View {
        let needsExpansion = expansionCache.needsExpansion(
            question: turn.question,
            width: questionWidth,
            bodySize: bodySize
        )
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
            VStack(alignment: .leading, spacing: 6) {
                Text(turn.question)
                    .font(.system(size: bodySize, weight: .semibold))
                    .lineSpacing(originalLineSpacing)
                    .foregroundStyle(DesignTokens.textPrimary)
                    .lineLimit(isQuestionExpanded ? nil : 4)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { questionWidth = $0 }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if needsExpansion {
                    Button(isQuestionExpanded ? "收起问题" : "展开问题", action: onToggleQuestionExpanded)
                        .buttonStyle(.borderless)
                        .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                        .foregroundStyle(DesignTokens.Brand.accentInk)
                }
            }
            .padding(.vertical, 2)
            .leadingMarginRule(width: 1.5, leadingPadding: 12, verticalInset: 2)
            .animation(
                DesignTokens.Motion.easeOut(DesignTokens.Motion.panelAppearDuration, reduceMotion: reduceMotion),
                value: isQuestionExpanded
            )

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                if !turn.answer.isEmpty {
                    FollowUpMarkdownBody(
                        text: turn.answer, bodySize: bodySize, markdownScale: markdownScale,
                        lineSpacing: translationLineSpacing,
                        streamingState: turn.isStreaming ? .streaming : .settled,
                        reduceMotion: reduceMotion,
                        colorScheme: colorScheme, contrast: contrast
                    )
                } else if turn.isStreaming {
                    StreamingWaitLabel(
                        text: turn.isThinking ? "正在思考…" : "回答生成中…",
                        isAnimating: true,
                        reduceMotionOverride: reduceMotionOverride
                    )
                }

                if let message = turn.incompleteMessage {
                    if case .stopped = turn.status {
                        Label("已停止，回答未完成", systemImage: "stop.circle")
                            .font(.system(size: DesignTokens.Typography.bodyMeta))
                            .foregroundStyle(DesignTokens.textSecondary)
                    } else {
                        HStack(alignment: .top, spacing: DesignTokens.Spacing.small) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(DesignTokens.Status.warning)
                            Text(message).textSelection(.enabled)
                        }
                        .font(.system(size: DesignTokens.Typography.bodyMeta))
                        .foregroundStyle(DesignTokens.textPrimary)
                    }
                }

                HStack(spacing: 6) {
                    PanelIconToggleButton(
                        isActive: isCopied,
                        systemName: isCopied ? "checkmark" : "doc.on.doc",
                        reduceMotion: reduceMotion,
                        action: onCopyAnswer
                    )
                    .padding(.leading, -6)
                    .accessibilityLabel("复制回答")
                    .help(isCopied ? "已复制回答" : "复制回答")
                    .disabled(!turn.canCopyAnswer)
                    .opacity(turn.canCopyAnswer ? 1 : 0.45)

                    if canRetry {
                        PanelRoleButton(title: "重试", systemImage: "arrow.clockwise", role: .secondary, action: onRetry)
                            .accessibilityLabel("重试")
                            .help("重新生成当前回答")
                    }

                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .id(turn.answerID)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FollowUpMarkdownBody: View {
    let text: String
    let bodySize: CGFloat
    let markdownScale: CGFloat
    var lineSpacing: CGFloat = DesignTokens.Typography.translationLineSpacing
    var streamingState: StreamingRenderState = .settled
    var reduceMotion: Bool = false
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast

    var body: some View {
        PanelMarkdownText(
            text: text,
            fontScale: markdownScale,
            style: .explanation,
            streamingState: streamingState,
            reduceMotion: reduceMotion,
            colorScheme: colorScheme,
            contrast: contrast
        )
        .equatable()
        .font(.system(size: bodySize))
        .lineSpacing(lineSpacing)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private final class QuestionExpansionCache {
    private struct Key: Equatable {
        let question: String
        let width: CGFloat
        let bodySize: CGFloat
    }

    private var cachedKey: Key?
    private var cachedValue = false

    func needsExpansion(question: String, width: CGFloat, bodySize: CGFloat) -> Bool {
        let key = Key(question: question, width: max(1, width.rounded(.toNearestOrAwayFromZero)), bodySize: bodySize)
        if cachedKey == key { return cachedValue }
        let font = NSFont.systemFont(ofSize: bodySize, weight: .semibold)
        let height = NSAttributedString(string: question, attributes: [.font: font]).boundingRect(
            with: NSSize(width: key.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        let result = height > 4 * NSLayoutManager().defaultLineHeight(for: font)
        cachedKey = key
        cachedValue = result
        return result
    }
}
