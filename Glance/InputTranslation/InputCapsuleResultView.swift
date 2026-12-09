import AppKit
import SwiftUI

struct InputCapsuleResultView: View {
    let controller: InputTranslationController
    let phase: TranslationSession.Phase
    let presentation: InputCapsulePresentation
    let isWideSplit: Bool
    let translationFontSize: CGFloat
    let originalFontSize: CGFloat
    var translationLineSpacing: CGFloat = DesignTokens.Typography.translationLineSpacing
    var originalLineSpacing: CGFloat = DesignTokens.Typography.originalLineSpacing
    let chromeFontSize: CGFloat
    let metaFontSize: CGFloat
    let reduceMotion: Bool
    let reduceMotionOverride: Bool?
    let onContentHeightChange: (CGFloat) -> Void
    let onFooterHeightChange: (CGFloat) -> Void

    @Environment(\.openSettings) private var openSettings

    private var panelPresentation: PanelPresentation? { presentation.panelPresentation }

    private var paneLabel: String {
        switch phase.action {
        case .translate: "译文"
        case .explain: "解释"
        case .custom(let config): config.name
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isWideSplit {
                HStack(spacing: DesignTokens.Spacing.small) {
                    Text(paneLabel)
                        .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                        .foregroundStyle(DesignTokens.textTertiary)
                    Spacer(minLength: 4)
                    streamControlButton
                }
                .padding(.horizontal, DesignTokens.Input.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 8)
            }

            TranslationResultBody(
                phase: phase,
                isEnglishDefinitionsExpanded: panelPresentation?.isEnglishDefinitionsExpanded ?? false,
                translationArea: panelPresentation?.translationArea,
                translationFontSize: translationFontSize,
                originalFontSize: originalFontSize,
                translationLineSpacing: translationLineSpacing,
                originalLineSpacing: originalLineSpacing,
                horizontalPadding: DesignTokens.Input.horizontalInset,
                topPadding: isWideSplit ? 6 : 12,
                bottomPadding: 12,
                fadeTop: 6,
                fadeBottom: 12,
                markdownStyle: phase.action == .explain ? .explanation : .standard,
                reduceMotion: reduceMotion,
                reduceMotionOverride: reduceMotionOverride,
                onToggleEnglish: {
                    controller.englishDefinitionsExpanded.toggle()
                    controller.scheduleFrameSettle()
                },
                onContentHeightChange: onContentHeightChange
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 0) {
                if let messages = panelPresentation?.statusMessages, !messages.isEmpty {
                    PanelStatusMessages(
                        messages: messages,
                        fontSize: chromeFontSize,
                        buttonFontSize: metaFontSize,
                        reduceMotion: reduceMotion
                    ) {
                        controller.openProviderSettings()
                        openSettings()
                    }
                    .padding(.horizontal, DesignTokens.Input.horizontalInset)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                }

                if let resultActions = panelPresentation?.resultActions {
                    let showsDirtySubmitCTA = !isWideSplit
                        && presentation.isDraftDirty
                        && presentation.canSubmit
                        && resultActions.primaryAction == .copyPrimary
                    PanelResultActionBar(
                        phase: phase,
                        resultActions: resultActions,
                        showsStopButton: false,
                        emphasizeCopyWhenPrimary: false,
                        panelWidth: isWideSplit
                            ? DesignTokens.Input.splitWidth - DesignTokens.Input.splitSourcePaneWidth - 1
                            : DesignTokens.Input.compactWidth,
                        speech: controller.speech,
                        reduceMotion: reduceMotion,
                        onCopy: { controller.copyResult() },
                        onFavorite: { controller.toggleFavorite() },
                        onExecute: handleExecution,
                        leadingExtra: {
                            if !isWideSplit { streamControlButton }
                        },
                        trailingPrefix: {
                            if !isWideSplit && !presentation.isStreaming && !showsDirtySubmitCTA {
                                Text("Enter \(presentation.isDraftDirty ? presentation.submitCTATitle : "重译")")
                                    .font(DesignTokens.Typography.monoMetaFont())
                                    .foregroundStyle(DesignTokens.textTertiary)
                                    .lineLimit(1)
                                    .accessibilityHidden(true)
                            }
                        },
                        trailingFallback: {
                            if showsDirtySubmitCTA {
                                PanelRoleButton(role: .primary, isCapsule: true) { controller.submit() } label: {
                                    HStack(spacing: 4) {
                                        Text(presentation.submitCTATitle)
                                        Image(systemName: "return")
                                            .font(.system(size: 11, weight: .semibold))
                                            .accessibilityHidden(true)
                                    }
                                    .font(.system(size: chromeFontSize, weight: .semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, DesignTokens.Spacing.medium)
                                    .frame(height: DesignTokens.Panel.controlHeight)
                                }
                                .fixedSize(horizontal: true, vertical: false)
                                .help("\(presentation.submitCTATitle)（Enter）")
                                .accessibilityLabel(presentation.submitCTATitle)
                            }
                        }
                    )
                    .padding(.horizontal, DesignTokens.Input.horizontalInset)
                    .padding(.top, 4)
                    .padding(.bottom, 14)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onFooterHeightChange($0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var streamControlButton: some View {
        let isStreaming = presentation.isStreaming
        let canResend = PanelPresentation.canResend(phase: phase)
        return PanelIconToggleButton(
            isActive: isStreaming,
            systemName: isStreaming ? "stop.circle" : "arrow.clockwise",
            iconFontSize: metaFontSize,
            reduceMotion: reduceMotion
        ) {
            if isStreaming { controller.stopStreaming() } else { controller.resend() }
        }
        .disabled(!isStreaming && !canResend)
        .help(isStreaming ? "停止生成（Esc）" : "重新生成（⌘R）")
        .accessibilityLabel(isStreaming ? "停止生成" : "重新生成")
    }

    private func handleExecution(_ intent: PanelExecutionIntent) {
        switch intent {
        case .followUp: controller.openFollowUp()
        case .refineWithCloudLLM: controller.refineWithCloudLLM()
        case .explainDictionaryInContext: controller.explainDictionaryInContext()
        default: break
        }
    }
}
