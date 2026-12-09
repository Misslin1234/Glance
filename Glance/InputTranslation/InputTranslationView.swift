import AppKit
import SwiftUI

struct InputTranslationView: View {
    private static let dividerThickness: CGFloat = 0.5
    private static let wideSplitEditorMinHeight: CGFloat = 72

    @Bindable var controller: InputTranslationController
    var reduceMotionOverride: Bool? = nil

    @State private var editorFocused = false
    @State private var editorNaturalHeight: CGFloat = DesignTokens.Input.idleEditorMinHeight
    @State private var stackedSourceHeight: CGFloat = 0
    @State private var bodyWidth: CGFloat = 0
    @State private var resultContentHeight: CGFloat = 0
    @State private var resultFooterHeight: CGFloat = 46
    @State private var validationBannerHeight: CGFloat = 0
    @State private var downloadRequest: SystemTranslationDownloadRequest?
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    private var currentTextSize: ReadingTextSize {
        controller.currentReadingTextSize
    }
    private var fontScale: CGFloat {
        DesignTokens.Typography.fontScale(for: currentTextSize)
    }
    private var translationFontSize: CGFloat {
        DesignTokens.Typography.size(DesignTokens.Typography.bodyReading, textSize: currentTextSize)
    }
    private var originalFontSize: CGFloat {
        DesignTokens.Typography.size(DesignTokens.Typography.panelOriginal, textSize: currentTextSize)
    }
    private var translationLineSpacing: CGFloat {
        DesignTokens.Typography.lineSpacing(DesignTokens.Typography.translationLineSpacing, scale: fontScale)
    }
    private var originalLineSpacing: CGFloat {
        DesignTokens.Typography.lineSpacing(DesignTokens.Typography.originalLineSpacing, scale: fontScale)
    }
    private var controlFontSize: CGFloat { DesignTokens.Typography.bodyControl }
    private var metaFontSize: CGFloat { DesignTokens.Typography.bodyMeta }

    var body: some View {
        let presentation = controller.presentation
        let totalHeight = computeTotalNaturalHeight(for: presentation)
        let isWideSplit = presentation.layoutMode.isWideSplit
        let bodyLayout = isWideSplit
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        let leftWidth = min(
            DesignTokens.Input.splitSourcePaneWidth,
            max(220, floor((bodyWidth > 0 ? bodyWidth : DesignTokens.Input.splitWidth) * 0.485))
        )

        VStack(alignment: .leading, spacing: 0) {
            commandToolbar(presentation: presentation)

            if isWideSplit {
                OpticalDivider()
            }

            bodyLayout {
                sourcePane(presentation: presentation)
                    .frame(width: isWideSplit ? leftWidth : nil, alignment: .topLeading)
                    .frame(
                        maxWidth: isWideSplit ? nil : .infinity,
                        maxHeight: isWideSplit ? .infinity : nil,
                        alignment: .topLeading
                    )
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if !presentation.layoutMode.isWideSplit, abs(stackedSourceHeight - height) > 0.5 {
                            stackedSourceHeight = height
                        }
                    }

                if isWideSplit || (presentation.hasResult && controller.session.phase != nil) {
                    OpticalDivider(axis: isWideSplit ? .vertical : .horizontal)
                    resultPane(presentation: presentation, isWideSplit: isWideSplit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if abs(bodyWidth - width) > 0.5 { bodyWidth = width }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opticalPanelSurface(radius: DesignTokens.Input.capsuleCornerRadius)
        .environment(\.glanceReduceMotionOverride, reduceMotionOverride)
        .onAppear { controller.reportMeasuredContentHeight(totalHeight) }
        .onChange(of: totalHeight) { _, newHeight in controller.reportMeasuredContentHeight(newHeight) }
        .onChange(of: presentation.hasResult) { _, hasResult in
            if !hasResult { resultContentHeight = 0 }
        }
        .systemTranslationDownload(request: $downloadRequest) { completion in
            await controller.session.engine.availabilityStore.handleDownloadCompletion(completion)
        }
    }

    private func resultView(
        phase: TranslationSession.Phase,
        presentation: InputCapsulePresentation,
        isWideSplit: Bool
    ) -> some View {
        InputCapsuleResultView(
            controller: controller,
            phase: phase,
            presentation: presentation,
            isWideSplit: isWideSplit,
            translationFontSize: translationFontSize,
            originalFontSize: originalFontSize,
            translationLineSpacing: translationLineSpacing,
            originalLineSpacing: originalLineSpacing,
            chromeFontSize: controlFontSize,
            metaFontSize: metaFontSize,
            reduceMotion: reduceMotion,
            reduceMotionOverride: reduceMotionOverride,
            onContentHeightChange: { resultContentHeight = $0 },
            onFooterHeightChange: { resultFooterHeight = $0 }
        )
    }

    private func sourceEditor() -> some View {
        OpticalTextEditor(
            text: $controller.draft,
            placeholder: "输入或粘贴需要翻译或解释的内容…",
            fontSize: originalFontSize,
            lineSpacing: originalLineSpacing,
            focusGeneration: controller.focusGeneration,
            selectAllGeneration: controller.selectAllGeneration,
            isSubmitEnabled: { controller.canSubmit },
            accessibilityLabelText: "待翻译原文",
            onFocusChange: { editorFocused = $0 },
            onSubmit: { controller.submitOrResend() },
            onEscape: { controller.handleEscapeAction() },
            onHeightChange: { editorNaturalHeight = $0 }
        )
    }

    private func commandToolbar(presentation: InputCapsulePresentation) -> some View {
        let isWide = presentation.layoutMode.isWideSplit
        let splitIcon = isWide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        let splitLabel = isWide ? "切换为紧凑模式" : "切换为双栏对比"
        return ZStack {
            OpticalTitlebarDragRegion()

            HStack(spacing: DesignTokens.Spacing.small) {
                actionPillsBar(presentation: presentation)
                if presentation.showsDirectionBar { directionCapsule(presentation: presentation) }
                Spacer(minLength: 4)
                providerControl(presentation: presentation)

                PanelRoleButton(role: .icon) { controller.toggleSplitLayout() } label: {
                    PanelMorphIcon(systemName: splitIcon, reduceMotion: reduceMotion)
                        .font(.system(size: metaFontSize, weight: .medium))
                        .frame(width: DesignTokens.Panel.controlHeight, height: DesignTokens.Panel.controlHeight)
                }
                .help("\(splitLabel)（⌘\\）")
                .accessibilityLabel(splitLabel)

                PanelRoleButton(role: .icon) { _ = controller.handleEscapeAction() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: metaFontSize, weight: .medium))
                        .frame(width: DesignTokens.Panel.controlHeight, height: DesignTokens.Panel.controlHeight)
                }
                .padding(.trailing, -5)
                .help(presentation.isStreaming ? "停止生成（Esc）" : "关闭（Esc）")
                .accessibilityLabel(presentation.isStreaming ? "停止生成" : "关闭")
            }
            .padding(.horizontal, DesignTokens.Input.horizontalInset)
        }
        .frame(height: DesignTokens.Input.topBarHeight)
    }

    private func actionPillsBar(presentation: InputCapsulePresentation) -> some View {
        let overflowPills = presentation.overflowActionPills
        let selectedOverflow = overflowPills.first(where: \.isSelected)
        let isCompact = !presentation.layoutMode.isWideSplit

        return HStack(spacing: 2) {
            ForEach(presentation.visibleActionPills) { pill in
                InputActionPillButton(
                    title: pill.title,
                    isSelected: pill.isSelected,
                    fontSize: metaFontSize,
                    maxTitleWidth: isCompact ? 58 : nil,
                    reduceMotion: reduceMotion
                ) {
                    controller.selectAction(pill.action)
                }
                .disabled(pill.isDisabled)
                .accessibilityLabel(pill.accessibilityLabel)
                .accessibilityAddTraits(pill.isSelected ? .isSelected : [])
            }

            if !overflowPills.isEmpty {
                PanelSelectionMenu(appearance: .inline) {
                    ForEach(overflowPills) { pill in
                        Button { controller.selectAction(pill.action) } label: {
                            if pill.isSelected { Label(pill.title, systemImage: "checkmark") }
                            else { Text(pill.title) }
                        }
                        .disabled(pill.isDisabled)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(selectedOverflow?.title ?? "更多")
                            .font(.system(size: metaFontSize, weight: selectedOverflow != nil ? .semibold : .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: isCompact ? 50 : nil)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(selectedOverflow != nil ? DesignTokens.Brand.accentInk : DesignTokens.textSecondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(
                        selectedOverflow != nil ? DesignTokens.Brand.accentSoftFill : Color.clear,
                        in: Capsule(style: .continuous)
                    )
                }
                .disabled(presentation.isStreaming)
                .help("更多动作")
                .accessibilityLabel(selectedOverflow?.accessibilityLabel ?? "更多")
            }
        }
        .padding(2)
        .background(DesignTokens.InteractionStates.fieldFill, in: Capsule(style: .continuous))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func directionCapsule(presentation: InputCapsulePresentation) -> some View {
        let direction = presentation.panelPresentation?.directionArea
        let sourceLabel = direction?.sourceMenuLabel ?? presentation.idleSourceLabel
        let targetLabel = direction?.targetMenuLabel ?? presentation.idleDirectionLabel
        let isEnabled = !presentation.isStreaming && (direction?.canChangeDirection ?? true)

        return PanelLanguageDirectionBar(
            sourceLabel: sourceLabel,
            sourceHelp: "原文语言：\(sourceLabel)",
            targetLabel: targetLabel,
            targetHelp: direction?.targetMenuHelp ?? (controller.selectedAction == .explain ? "解释使用的语言" : "译文语言"),
            targetAccessibilityLabel: "目标语言：\(targetLabel)",
            showsLowConfidenceWarning: direction?.showsLowConfidenceWarning == true,
            showsTargetAutoItem: direction?.showsTargetAutoItem ?? (controller.selectedAction == .translate),
            isEnabled: isEnabled,
            appearance: .compactCapsule,
            fontSize: DesignTokens.Typography.monoMeta,
            sourceWeight: .medium,
            targetColor: DesignTokens.textSecondary,
            arrowColor: DesignTokens.textTertiary.opacity(isEnabled ? 0.9 : 0.4),
            warningFontSize: DesignTokens.Typography.monoMeta,
            onSelectSource: { controller.selectSourceLanguage($0) },
            onSelectTarget: { controller.selectTargetMode($0.map(TranslationTargetMode.fixed) ?? .automatic) }
        )
        .padding(.horizontal, 4)
        .frame(height: 26)
        .background(DesignTokens.InteractionStates.fieldFill, in: Capsule(style: .continuous))
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func providerControl(presentation: InputCapsulePresentation) -> some View {
        let downloadPair = presentation.panelPresentation?.downloadLocalPackPair
        let label = Text(presentation.providerName)
            .font(.system(size: metaFontSize))
            .foregroundStyle(DesignTokens.textTertiary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: presentation.layoutMode.isWideSplit ? 92 : 74, alignment: .trailing)

        if !presentation.providerItems.isEmpty || downloadPair != nil {
            PanelSelectionMenu(appearance: .text) {
                ForEach(presentation.providerItems) { item in
                    Button(item.name) { controller.selectProvider(item.id) }
                        .disabled(item.isCurrent || presentation.isStreaming)
                }
                if !presentation.providerItems.isEmpty && downloadPair != nil { Divider() }
                if let pair = downloadPair {
                    Button("本地翻译（下载语言包）") {
                        downloadRequest = SystemTranslationDownloadRequest(pair: pair)
                    }
                }
            } label: {
                label
            }
            .disabled(downloadPair == nil && presentation.isStreaming)
            .help("切换服务方案：\(presentation.providerName)")
            .accessibilityLabel("服务方案：\(presentation.providerName)")
        } else {
            label
                .padding(.horizontal, 4)
                .help("服务方案：\(presentation.providerName)")
        }
    }

    private func sourcePane(presentation: InputCapsulePresentation) -> some View {
        let isWideSplit = presentation.layoutMode.isWideSplit
        let isExpanded = presentation.hasResult
        let minH = isExpanded ? DesignTokens.Input.expandedSourceMinHeight : DesignTokens.Input.idleEditorMinHeight
        let maxH = isExpanded ? DesignTokens.Input.expandedSourceMaxHeight : DesignTokens.Input.idleEditorMaxHeight
        let editorHeight = min(max(editorNaturalHeight, minH), maxH)
        let submitHint = presentation.hasResult && !presentation.isDraftDirty ? "重译" : presentation.submitCTATitle

        return VStack(alignment: .leading, spacing: 0) {
            if isWideSplit {
                HStack(spacing: 6) {
                    Text("原文")
                        .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                        .foregroundStyle(DesignTokens.textTertiary)
                    Spacer(minLength: 4)
                    characterCounterText(presentation: presentation)
                    sourceUtilityButtons()
                }
                .padding(.bottom, DesignTokens.Spacing.small)
            }

            HStack(alignment: .top, spacing: isWideSplit ? 0 : DesignTokens.Spacing.small) {
                sourceEditor()
                    .frame(
                        minHeight: isWideSplit ? Self.wideSplitEditorMinHeight : editorHeight,
                        maxHeight: isWideSplit ? .infinity : editorHeight
                    )
                    .leadingMarginRule(
                        width: 1.5,
                        leadingPadding: (isWideSplit || isExpanded) ? 10 : 12,
                        verticalInset: 2,
                        opacity: editorFocused ? 1.0 : 0.72
                    )
                if !isWideSplit && isExpanded { sourceUtilityButtons() }
            }

            validationBanner(message: presentation.validationMessage)
                .layoutPriority(isWideSplit ? 1 : 0)

            if isWideSplit {
                HStack(spacing: 6) {
                    Text("Enter \(submitHint) · ⇧Enter 换行")
                        .font(.system(size: metaFontSize))
                        .foregroundStyle(DesignTokens.textTertiary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !presentation.hasResult || presentation.isDraftDirty {
                        submitButton(presentation: presentation, showsReturnIcon: false, horizontalPadding: 12)
                    }
                }
                .frame(minHeight: DesignTokens.Panel.controlHeight)
                .padding(.top, 10)
                .layoutPriority(1)
            } else if !isExpanded {
                HStack(spacing: 10) {
                    Text("Enter \(presentation.submitCTATitle) · ⇧Enter 换行")
                        .font(.system(size: metaFontSize))
                        .foregroundStyle(DesignTokens.textTertiary)
                        .lineLimit(1)
                        .accessibilityLabel("Enter \(presentation.submitCTATitle) · Shift+Enter 换行")
                    Spacer(minLength: 4)
                    if presentation.showsCharacterCounter { characterCounterText(presentation: presentation) }
                    submitButton(presentation: presentation, showsReturnIcon: true, horizontalPadding: 14)
                        .help("\(presentation.submitCTATitle)（Enter / ⌘Enter）")
                }
                .padding(.top, DesignTokens.Spacing.small)
            }
        }
        .padding(.horizontal, DesignTokens.Input.horizontalInset)
        .padding(.top, isWideSplit ? 14 : (isExpanded ? 6 : 8))
        .padding(.bottom, isWideSplit ? 14 : (isExpanded ? 10 : 12))
    }

    private func submitButton(
        presentation: InputCapsulePresentation,
        showsReturnIcon: Bool,
        horizontalPadding: CGFloat
    ) -> some View {
        PanelRoleButton(role: .primary, isCapsule: true) { controller.submit() } label: {
            HStack(spacing: 5) {
                Text(presentation.submitCTATitle)
                if showsReturnIcon {
                    Image(systemName: "return")
                        .font(.system(size: 11, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: controlFontSize, weight: .semibold))
            .padding(.horizontal, horizontalPadding)
            .frame(height: DesignTokens.Panel.controlHeight)
        }
        .disabled(!presentation.canSubmit)
        .accessibilityLabel(presentation.submitCTATitle)
    }

    @ViewBuilder
    private func resultPane(presentation: InputCapsulePresentation, isWideSplit: Bool) -> some View {
        if let phase = controller.session.phase {
            resultView(phase: phase, presentation: presentation, isWideSplit: isWideSplit)
        } else {
            let idleTitle: String = switch controller.selectedAction {
            case .translate: "译文"
            case .explain: "解释"
            case .custom(let config):
                config.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "结果" : config.name
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(idleTitle)
                    .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                    .foregroundStyle(DesignTokens.textTertiary)
                    .frame(height: DesignTokens.Panel.controlHeight, alignment: .leading)
                Spacer(minLength: 0)
                Text("按 Enter 在右侧查看结果")
                    .font(.system(size: controlFontSize))
                    .foregroundStyle(DesignTokens.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DesignTokens.Input.horizontalInset)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func sourceUtilityButtons() -> some View {
        let speakingOriginal = controller.speech.speakingID == PanelPresentation.originalSpeechID
        let speakableSource = controller.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceLanguageCode = controller.sourceLanguage?.speechLanguageCode
            ?? controller.session.phase?.detectedLanguage?.speechLanguageCode

        return HStack(spacing: 2) {
            PanelIconToggleButton(
                isActive: speakingOriginal,
                systemName: speakingOriginal ? "stop.fill" : "speaker.wave.2",
                iconFontSize: metaFontSize,
                reduceMotion: reduceMotion
            ) {
                controller.speech.toggle(
                    text: speakableSource,
                    id: PanelPresentation.originalSpeechID,
                    languageCode: sourceLanguageCode
                )
            }
            .disabled(speakableSource.isEmpty)
            .help(speakingOriginal ? "停止朗读原文" : "朗读原文")
            .accessibilityLabel(speakingOriginal ? "停止朗读原文" : "朗读原文")

            PanelRoleButton(role: .icon) { controller.clearDraft() } label: {
                Image(systemName: "trash")
                    .font(.system(size: metaFontSize, weight: .medium))
                    .frame(width: DesignTokens.Panel.controlHeight, height: DesignTokens.Panel.controlHeight)
            }
            .disabled(controller.draft.isEmpty && controller.session.phase == nil)
            .help("清空原文")
            .accessibilityLabel("清空原文")
        }
    }

    private func validationBanner(message: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.system(size: metaFontSize))
                    .foregroundStyle(DesignTokens.Status.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if abs(validationBannerHeight - height) > 0.5 { validationBannerHeight = height }
        }
        .animation(
            DesignTokens.Motion.easeOut(DesignTokens.Motion.controlStateDuration, reduceMotion: reduceMotion),
            value: message
        )
    }

    private func characterCounterText(presentation: InputCapsulePresentation) -> some View {
        let label = presentation.isOverLimit
            ? "\(presentation.characterCount.formatted()) / \(TranslationSession.maxCharacters.formatted()) 字"
            : "\(presentation.characterCount.formatted()) 字"
        return Text(label)
            .font(DesignTokens.Typography.monoMetaFont())
            .foregroundStyle(presentation.isOverLimit ? DesignTokens.Status.warning : DesignTokens.textTertiary)
    }

    private func computeTotalNaturalHeight(for presentation: InputCapsulePresentation) -> CGFloat {
        let topBar = DesignTokens.Input.topBarHeight
        switch presentation.layoutMode {
        case .compact:
            return stackedSourceHeight > 0 ? topBar + stackedSourceHeight : 0
        case .verticalExpanded:
            guard stackedSourceHeight > 0 else { return 0 }
            return topBar + stackedSourceHeight + Self.dividerThickness + max(resultContentHeight, 44) + resultFooterHeight
        case .wideSplit:
            let leftEditorH = min(max(editorNaturalHeight, Self.wideSplitEditorMinHeight), 360)
            let leftPane = 28 + 8 + leftEditorH + validationBannerHeight + 10 + 28 + 28
            let rightPane = presentation.hasResult ? (50 + max(resultContentHeight, 120) + resultFooterHeight) : 260
            return topBar + Self.dividerThickness + max(leftPane, rightPane)
        }
    }
}

private struct InputActionPillButton: View {
    let title: String
    let isSelected: Bool
    let fontSize: CGFloat
    var maxTitleWidth: CGFloat? = nil
    let reduceMotion: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        let fill: Color = isSelected
            ? DesignTokens.Brand.accentSoftFill
            : (hovered && isEnabled ? DesignTokens.InteractionStates.hoverFill : .clear)
        let foreground: Color = !isEnabled
            ? DesignTokens.textTertiary
            : (isSelected ? DesignTokens.Brand.accentInk : DesignTokens.textSecondary)

        Button(action: action) {
            Text(title)
                .font(.system(size: fontSize, weight: isSelected ? .semibold : .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: maxTitleWidth)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .frame(minHeight: 24)
                .foregroundStyle(foreground)
                .background(fill, in: Capsule(style: .continuous))
                .animation(
                    DesignTokens.Motion.easeOut(DesignTokens.Motion.controlHoverDuration, reduceMotion: reduceMotion),
                    value: isSelected || (hovered && isEnabled)
                )
        }
        .buttonStyle(.plain)
        .contentShape(Capsule(style: .continuous))
        .onHover { hovered = $0 }
    }
}
