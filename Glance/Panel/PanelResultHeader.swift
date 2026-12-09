import AppKit
import SwiftUI

struct PanelResultHeader: View {
    @Environment(\.openSettings) private var openSettings
    let phase: TranslationSession.Phase
    let presentation: PanelPresentation
    let layout: PanelContentLayout
    let panelWidth: CGFloat
    let execution: PanelExecutionModule
    let actions: PanelViewActions
    let reduceMotion: Bool

    private var isCompactWidth: Bool {
        panelWidth < PanelSizing.compactActionBarThreshold
    }

    var body: some View {
        HStack(spacing: 0) {
            actionTitleControl
                .layoutPriority(1)

            if let direction = presentation.directionArea {
                Rectangle()
                    .fill(DesignTokens.Chrome.subtleDivider)
                    .frame(width: 1, height: 12)
                    .padding(.horizontal, isCompactWidth ? 1 : 2)
                    .accessibilityHidden(true)

                PanelLanguageDirectionBar(
                    sourceLabel: compactLanguageLabel(direction.sourceMenuLabel),
                    sourceHelp: "原文语言：\(direction.recognitionSummary)",
                    targetLabel: compactLanguageLabel(direction.targetMenuLabel),
                    targetHelp: direction.targetMenuHelp,
                    targetAccessibilityLabel: "输出语言：\(direction.targetMenuLabel)",
                    showsLowConfidenceWarning: direction.showsLowConfidenceWarning,
                    showsTargetAutoItem: direction.showsTargetAutoItem,
                    isEnabled: direction.canChangeDirection,
                    appearance: .inline,
                    fontSize: DesignTokens.Typography.monoMeta,
                    sourceWeight: .medium,
                    targetColor: DesignTokens.textSecondary,
                    arrowSize: 9.5,
                    arrowColor: DesignTokens.textTertiary.opacity(direction.canChangeDirection ? 0.85 : 0.45),
                    warningLeadingPadding: 4,
                    warningFontSize: 11.5,
                    fixesLabelWidth: isCompactWidth,
                    onSelectSource: { execution.execute($0.map(PanelExecutionIntent.correctSource) ?? .detectSource) },
                    onSelectTarget: { execution.execute($0.map(PanelExecutionIntent.targetLanguage) ?? .automaticTarget) }
                )
            }

            Spacer(minLength: DesignTokens.Spacing.tight)

            trailingCluster
                .padding(.trailing, -6)
                .layoutPriority(2)
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .font(.system(size: DesignTokens.Typography.bodyControl))
        .foregroundStyle(DesignTokens.textPrimary)
        .frame(height: DesignTokens.Panel.controlHeight)
        .background {
            OpticalTitlebarDragRegion()
                .padding(.top, -layout.verticalPadding)
        }
    }

    private var actionTitleControl: some View {
        let titleText = Text(presentation.actionTitle)
            .font(.system(size: DesignTokens.Typography.bodyControl, weight: .semibold))
            .lineLimit(1)

        return Group {
            if !phase.isScreenshot {
                PanelSelectionMenu(appearance: .text) {
                    Button("翻译") { execution.execute(.changeAction(.translate)) }
                        .disabled(phase.action == .translate)
                    Button("通俗解释") { execution.execute(.changeAction(.explain)) }
                        .disabled(phase.action == .explain)
                    ForEach(presentation.configuredCustomActions) { config in
                        Button(config.name) { execution.execute(.changeAction(.custom(config))) }
                            .disabled(phase.action == .custom(config))
                    }
                } label: {
                    titleText
                }
                .padding(.leading, -DesignTokens.Spacing.small)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(presentation.resendingBlocked)
                .help("选择翻译、通俗解释或自定义动作")
                .accessibilityLabel("选择动作：\(presentation.actionTitle)")
            } else {
                titleText
                    .padding(.trailing, 5)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var trailingCluster: some View {
        let isPinned = presentation.isPinned
        let iconBox = DesignTokens.Panel.controlHeight

        return HStack(spacing: 2) {
            PanelIconToggleButton(
                isActive: isPinned,
                systemName: isPinned ? "pin.fill" : "pin",
                reduceMotion: reduceMotion,
                action: actions.onTogglePin
            )
            .help(isPinned ? "取消置顶，译文仍保留（⌘P）" : "钉住窗口，保持置顶（⌘P）")
            .accessibilityLabel(isPinned ? "取消钉住窗口" : "钉住窗口")
            .accessibilityValue(isPinned ? "已钉住" : "未钉住")

            PanelMoreMenu {
                if presentation.showsStopButton {
                    Button { execution.execute(.stop) } label: {
                        Label("停止生成", systemImage: "stop.circle")
                    }
                } else {
                    Button { execution.execute(.resend) } label: {
                        Label(
                            "\(presentation.isFailed ? "重试" : "重新生成")（⌘R）",
                            systemImage: "arrow.clockwise"
                        )
                    }
                    .disabled(presentation.resendingBlocked)
                }

                if phase.isScreenshot {
                    Divider()
                    Menu("截图翻译方式：\(phase.screenshotMode.displayName)") {
                        ForEach(ScreenshotTranslationMode.allCases, id: \.self) { mode in
                            let isCurrent = mode == phase.screenshotMode
                            Button { execution.execute(.changeScreenshotMode(mode)) } label: {
                                if isCurrent { Label(mode.displayName, systemImage: "checkmark") }
                                else { Text(mode.displayName) }
                            }
                            .disabled(isCurrent)
                        }
                    }
                    .disabled(!presentation.canChangeScreenshotMode)
                }

                Divider()
                if let title = presentation.providerSubmenuTitle {
                    Menu("\(title)（当前：\(presentation.providerProfileName)）") {
                        ForEach(presentation.providerItems) { profile in
                            Button { execution.execute(.changeProvider(profile.id)) } label: {
                                if profile.isCurrent { Label(profile.name, systemImage: "checkmark") }
                                else { Text(profile.name) }
                            }
                            .disabled(profile.isCurrent)
                        }
                    }
                    .disabled(presentation.resendingBlocked)
                } else {
                    Text("当前服务：\(presentation.providerProfileName)")
                }

                if let pair = presentation.downloadLocalPackPair {
                    Button("本地翻译（下载语言包）") {
                        actions.onDownloadLocalLanguagePack(pair)
                    }
                }

                Divider()
                Menu("窗口大小") {
                    Button("紧凑") { actions.onSelectSizePreset(.compact) }
                    Button("标准") { actions.onSelectSizePreset(.standard) }
                    Button("宽敞") { actions.onSelectSizePreset(.spacious) }
                }
                Divider()
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                } label: {
                    Label("设置…", systemImage: "gearshape")
                }
            }
            .foregroundStyle(DesignTokens.textSecondary)
            .help("更多操作")
            .accessibilityLabel("更多操作")

            PanelRoleButton(role: .icon, action: actions.onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                    .frame(width: iconBox, height: iconBox)
            }
            .help("关闭（Esc / ⌘W）")
            .accessibilityLabel("关闭")
        }
    }

    private func compactLanguageLabel(_ label: String) -> String {
        guard isCompactWidth else { return label }
        switch label {
        case "自动检测": return "自动"
        case "简体中文": return "中文"
        case "繁体中文": return "繁中"
        default: return label
        }
    }
}

struct PanelLanguageDirectionBar: View {
    let sourceLabel: String
    let sourceHelp: String
    let targetLabel: String
    let targetHelp: String
    let targetAccessibilityLabel: String
    let showsLowConfidenceWarning: Bool
    let showsTargetAutoItem: Bool
    let isEnabled: Bool
    let appearance: PanelMenuAppearance
    var fontSize: CGFloat = DesignTokens.Typography.monoMeta
    var sourceWeight: Font.Weight = .medium
    var targetColor: Color = DesignTokens.textSecondary
    var arrowSize: CGFloat = 9.5
    var arrowColor: Color = DesignTokens.textTertiary
    var warningLeadingPadding: CGFloat = 6
    var warningFontSize: CGFloat = DesignTokens.Typography.monoMeta
    var fixesLabelWidth: Bool = false
    let onSelectSource: (SourceLanguage?) -> Void
    let onSelectTarget: (TargetLanguage?) -> Void

    var body: some View {
        HStack(spacing: 2) {
            if showsLowConfidenceWarning {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(DesignTokens.Status.warning)
                    .font(.system(size: warningFontSize, weight: .medium))
                    .padding(.leading, warningLeadingPadding)
                    .help("识别置信度较低，可在语言栏手动纠正")
                    .accessibilityLabel("识别置信度较低，可手动纠正")
            }

            PanelSelectionMenu(appearance: appearance) {
                Button("自动检测") { onSelectSource(nil) }
                Divider()
                ForEach(SourceLanguage.allCases, id: \.self) { language in
                    Button(language.displayName) { onSelectSource(language) }
                }
            } label: {
                Text(sourceLabel)
                    .font(DesignTokens.Typography.monoMetaFont(size: fontSize, weight: sourceWeight))
                    .lineLimit(1)
                    .fixedSize(horizontal: fixesLabelWidth, vertical: false)
                    .foregroundStyle(DesignTokens.textSecondary)
            }
            .help(sourceHelp)
            .accessibilityLabel(sourceHelp)

            Image(systemName: "arrow.right")
                .font(.system(size: arrowSize, weight: .semibold))
                .foregroundStyle(arrowColor)
                .accessibilityHidden(true)

            PanelSelectionMenu(appearance: appearance) {
                if showsTargetAutoItem {
                    Button("自动选择") { onSelectTarget(nil) }
                    Divider()
                }
                ForEach(TargetLanguage.allCases, id: \.self) { language in
                    Button(language.displayName) { onSelectTarget(language) }
                }
            } label: {
                Text(targetLabel)
                    .font(DesignTokens.Typography.monoMetaFont(size: fontSize, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: fixesLabelWidth, vertical: false)
                    .foregroundStyle(targetColor)
            }
            .help(targetHelp)
            .accessibilityLabel(targetAccessibilityLabel)
        }
        .menuStyle(.borderlessButton)
        .disabled(!isEnabled)
    }
}
