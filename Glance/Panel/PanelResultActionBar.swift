import SwiftUI

struct PanelResultActionBar<LeadingExtra: View, TrailingPrefix: View, TrailingFallback: View>: View {
    let phase: TranslationSession.Phase
    let resultActions: PanelPresentation.ResultActions
    let showsStopButton: Bool
    var emphasizeCopyWhenPrimary: Bool = true
    let panelWidth: CGFloat
    let speech: PanelSpeechController
    let reduceMotion: Bool
    let onCopy: () -> Void
    let onFavorite: () -> Void
    let onExecute: (PanelExecutionIntent) -> Void
    @ViewBuilder let leadingExtra: () -> LeadingExtra
    @ViewBuilder let trailingPrefix: () -> TrailingPrefix
    @ViewBuilder let trailingFallback: () -> TrailingFallback

    init(
        phase: TranslationSession.Phase,
        resultActions: PanelPresentation.ResultActions,
        showsStopButton: Bool,
        emphasizeCopyWhenPrimary: Bool = true,
        panelWidth: CGFloat,
        speech: PanelSpeechController,
        reduceMotion: Bool,
        onCopy: @escaping () -> Void,
        onFavorite: @escaping () -> Void,
        onExecute: @escaping (PanelExecutionIntent) -> Void,
        @ViewBuilder leadingExtra: @escaping () -> LeadingExtra = { EmptyView() },
        @ViewBuilder trailingPrefix: @escaping () -> TrailingPrefix = { EmptyView() },
        @ViewBuilder trailingFallback: @escaping () -> TrailingFallback = { EmptyView() }
    ) {
        self.phase = phase
        self.resultActions = resultActions
        self.showsStopButton = showsStopButton
        self.emphasizeCopyWhenPrimary = emphasizeCopyWhenPrimary
        self.panelWidth = panelWidth
        self.speech = speech
        self.reduceMotion = reduceMotion
        self.onCopy = onCopy
        self.onFavorite = onFavorite
        self.onExecute = onExecute
        self.leadingExtra = leadingExtra
        self.trailingPrefix = trailingPrefix
        self.trailingFallback = trailingFallback
    }

    private var isCompactWidth: Bool {
        panelWidth < PanelSizing.compactActionBarThreshold
    }

    private var refineTitle: String {
        isCompactWidth ? "精译" : "云端精译"
    }

    private var showsSecondaryRefine: Bool {
        if case .replace = resultActions.primaryAction {
            return resultActions.canRefineWithCloud
        }
        return false
    }

    var body: some View {
        let trailingState = TrailingBarState(
            showsStop: showsStopButton,
            primaryAction: resultActions.primaryAction,
            showsSecondaryRefine: showsSecondaryRefine
        )
        let trailingTransition: AnyTransition = reduceMotion ? .identity : .opacity
        let copyDisplayTitle = isCompactWidth ? "复制" : resultActions.copyTitle
        let favoriteLabel = resultActions.isFavorited ? "取消收藏" : "收藏"

        HStack(spacing: DesignTokens.Spacing.small) {
            CopyActionButton(
                isCopied: resultActions.isCopied,
                title: copyDisplayTitle,
                emphasized: emphasizeCopyWhenPrimary && resultActions.primaryAction == .copyPrimary && !showsStopButton,
                horizontalPadding: isCompactWidth ? 9 : 10,
                isEnabled: resultActions.isEnabled,
                reduceMotion: reduceMotion,
                action: onCopy
            )
            .help("\(resultActions.copyTitle)（⌘C）")
            .accessibilityLabel(resultActions.isCopied ? "已复制" : resultActions.copyTitle)

            PanelIconToggleButton(
                isActive: resultActions.isSpeaking,
                systemName: resultActions.isSpeaking ? "stop.fill" : "speaker.wave.2",
                reduceMotion: reduceMotion
            ) {
                speech.toggle(
                    text: phase.speakableOutputText,
                    id: PanelPresentation.translationSpeechID,
                    languageCode: resultActions.speakLanguageCode
                )
            }
            .disabled(!resultActions.isEnabled)
            .help(resultActions.speakAccessibilityLabel)
            .accessibilityLabel(resultActions.speakAccessibilityLabel)

            PanelIconToggleButton(
                isActive: resultActions.isFavorited,
                systemName: resultActions.isFavorited ? "star.fill" : "star",
                activeColor: DesignTokens.Brand.starAmber,
                activeFill: .clear,
                reduceMotion: reduceMotion,
                action: onFavorite
            )
            .disabled(!resultActions.isFavoriteEnabled)
            .help("\(favoriteLabel)（⌘S）")
            .accessibilityLabel(favoriteLabel)

            leadingExtra()

            Spacer(minLength: DesignTokens.Spacing.tight)

            trailingPrefix()

            HStack(spacing: DesignTokens.Spacing.small) {
                trailingActions(transition: trailingTransition)
            }
            .animation(
                DesignTokens.Motion.easeOut(DesignTokens.Motion.controlStateDuration, reduceMotion: reduceMotion),
                value: trailingState
            )
        }
        .geometryGroup()
        .controlSize(.small)
        .font(.system(size: DesignTokens.Typography.bodyControl))
        .foregroundStyle(DesignTokens.textPrimary)
    }

    @ViewBuilder
    private func trailingActions(transition: AnyTransition) -> some View {
        if showsStopButton {
            PanelRoleButton(role: .secondary) {
                onExecute(.stop)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("停止").fontWeight(.medium)
                }
                .lineLimit(1)
                .padding(.horizontal, DesignTokens.Spacing.medium)
                .frame(height: DesignTokens.Panel.controlHeight)
            }
            .fixedSize(horizontal: true, vertical: false)
            .help("停止生成，保留已有内容")
            .accessibilityLabel("停止生成")
            .transition(transition)
        } else {
            switch resultActions.primaryAction {
            case .replace(let replace):
                if resultActions.canRefineWithCloud {
                    PanelControlButton {
                        onExecute(.refineWithCloudLLM)
                    } label: {
                        Text(refineTitle)
                            .fontWeight(.medium)
                            .lineLimit(1)
                            .foregroundStyle(DesignTokens.textSecondary)
                            .padding(.horizontal, DesignTokens.Spacing.small)
                            .frame(height: DesignTokens.Panel.controlHeight)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .help("用云端服务重新精译（⌘E）")
                    .accessibilityLabel("云端精译")
                    .transition(transition)
                }

                PanelRoleButton(role: .primary, isCapsule: true) {
                    onExecute(.replaceOriginal)
                } label: {
                    PanelStableSlotText(
                        text: replace.title,
                        candidates: ["替换", "已替换", "已粘贴", "✓"],
                        alignment: .center,
                        reduceMotion: reduceMotion
                    )
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: DesignTokens.Panel.controlHeight)
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(replace.isDisabled)
                .accessibilityLabel(replace.accessibilityLabel)
                .help(replace.accessibilityLabel)
                .transition(transition)

            case .followUp:
                primaryActionButton(
                    title: "继续问",
                    help: "在独立窗口围绕这份解释继续提问（打开不发请求）",
                    accessibilityLabel: "继续问",
                    transition: transition
                ) { onExecute(.followUp) }

            case .refineWithCloud:
                primaryActionButton(
                    title: refineTitle,
                    help: "用云端服务重新精译（⌘E）",
                    accessibilityLabel: "云端精译",
                    transition: transition
                ) { onExecute(.refineWithCloudLLM) }

            case .contextualExplain:
                primaryActionButton(
                    title: "语境解释",
                    help: "结合上下文进一步解释（⌘E）",
                    accessibilityLabel: "语境解释",
                    transition: transition
                ) { onExecute(.explainDictionaryInContext) }

            case .copyPrimary:
                trailingFallback()
            }
        }
    }

    private func primaryActionButton(
        title: String,
        systemImage: String? = nil,
        help: String,
        accessibilityLabel: String,
        transition: AnyTransition,
        action: @escaping () -> Void
    ) -> some View {
        PanelRoleButton(role: .primary, isCapsule: true, action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: .semibold))
                        .accessibilityHidden(true)
                }
                Text(title).fontWeight(.semibold).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: DesignTokens.Panel.controlHeight)
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .transition(transition)
    }
}

private struct TrailingBarState: Equatable {
    let showsStop: Bool
    let primaryAction: PanelPrimaryAction
    let showsSecondaryRefine: Bool
}
