import AppKit
import SwiftUI

struct TranslationPanelView: View {
    static let contentWidth = PanelSizing.initialWidth

    let session: TranslationSession
    let actionState: PanelActionState
    let speech: PanelSpeechController
    let execution: PanelExecutionModule
    let sizing: PanelSizingModule
    let environment: PanelViewEnvironment
    let actions: PanelViewActions
    var reduceMotionOverride: Bool? = nil

    @State private var originalExpanded = false
    @State private var englishDefinitionsExpanded = false
    @State private var retainedPhase: TranslationSession.Phase?
    @State private var bottomResizeHovered = false
    @State private var sideResizeHovered = false
    @State private var cornerResizeHovered = false
    @State private var downloadRequest: SystemTranslationDownloadRequest?
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    var body: some View {
        GeometryReader { geometry in
            if let phase = session.phase ?? retainedPhase {
                let isFavorited = actionState.favorite
                    .matchingFavoriteID(currentResultID: phase.resultID)
                    .map(environment.isFavoriteSaved) ?? false
                let presentation = PanelPresentation(input: PanelPresentationInput(
                    phase: phase,
                    customActions: environment.customActions(),
                    providerProfiles: environment.providerProfiles(),
                    isCopied: actionState.copy.isCopied,
                    isOriginalCopied: actionState.originalCopy.isCopied,
                    isPinned: actionState.isPinned,
                    isFavorited: isFavorited,
                    speakingID: speech.speakingID,
                    replacement: actionState.replacement.status,
                    replacementBusyMessage: actionState.replacement.busyMessage,
                    replacementErrorMessage: actionState.replacement.errorMessage,
                    favoriteErrorMessage: actionState.favorite.errorMessage,
                    canReplaceOriginal: actionState.replacement.canReplaceOriginal,
                    originalExpanded: originalExpanded,
                    englishDefinitionsExpanded: englishDefinitionsExpanded,
                    systemTranslationStatus: session.currentSystemPairStatus,
                    systemLanguagePair: session.currentSystemLanguagePair,
                    hasUsableCloudService: environment.hasUsableCloudService()
                ))
                let layout = sizing.contentLayout(at: geometry.size.height, textSize: environment.readingTextSize())
                let usesWideSplit = geometry.size.width >= PanelSizing.bilingualSplitThreshold
                    && presentation.showsOriginalArea
                let supportsStackedOriginal = !usesWideSplit && presentation.showsOriginalArea
                let hasStackedOriginal = supportsStackedOriginal && layout.showsStackedOriginal

                VStack(alignment: .leading, spacing: layout.spacing) {
                    VStack(alignment: .leading, spacing: layout.spacing * 0.5) {
                        PanelResultHeader(
                            phase: phase,
                            presentation: presentation,
                            layout: layout,
                            panelWidth: geometry.size.width,
                            execution: execution,
                            actions: headerActions,
                            reduceMotion: reduceMotion
                        )
                        OpticalDivider().opacity(0.65)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        if !sizing.compactsLayout || !sizing.hasRecordedResultHeader {
                            sizing.recordResultHeader($0 + PanelSizing.regularSpacing)
                        }
                    }

                    if usesWideSplit {
                        HStack(alignment: .top, spacing: DesignTokens.Spacing.large) {
                            originalSection(for: phase, presentation: presentation, layout: layout, sidebarStyle: true)
                                .frame(width: 208, alignment: .topLeading)

                            OpticalDivider(axis: .vertical)

                            resultBody(for: phase, presentation: presentation, layout: layout)
                        }
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        if hasStackedOriginal {
                            VStack(alignment: .leading, spacing: 0) {
                                originalSection(for: phase, presentation: presentation, layout: layout, sidebarStyle: false)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.bottom, 10)

                                OpticalDivider().opacity(0.65)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                sizing.recordTopChrome($0)
                            }
                        }

                        resultBody(for: phase, presentation: presentation, layout: layout)
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        PanelResultActionBar(
                            phase: phase,
                            resultActions: presentation.resultActions,
                            showsStopButton: presentation.showsStopButton,
                            panelWidth: geometry.size.width,
                            speech: speech,
                            reduceMotion: reduceMotion,
                            onCopy: { actions.onCopy(phase.copyableText) },
                            onFavorite: { actions.onFavorite(phase) },
                            onExecute: { execution.execute($0) }
                        )
                        PanelStatusMessages(
                            messages: presentation.statusMessages,
                            fontSize: layout.chromeFontSize,
                            buttonFontSize: layout.chromeFontSize,
                            reduceMotion: reduceMotion,
                            usesAnimation: true
                        ) {
                            actions.onConfigureService()
                            NSApp.activate(ignoringOtherApps: true)
                            openSettings()
                        }
                        .padding(.top, presentation.statusMessages.isEmpty ? 0 : DesignTokens.Spacing.small)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        sizing.recordBottomChrome($0)
                    }
                }
                .onAppear {
                    if !supportsStackedOriginal { sizing.recordTopChrome(0) }
                }
                .onChange(of: supportsStackedOriginal) { _, supported in
                    if !supported { sizing.recordTopChrome(0) }
                }
                .onChange(of: hasStackedOriginal) { _, stacked in
                    if !stacked { originalExpanded = false }
                }
                .padding(.horizontal, DesignTokens.Spacing.xLarge)
                .padding(.vertical, layout.verticalPadding)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .opticalPanelSurface(radius: DesignTokens.Chrome.panelRadius)
                .overlay(alignment: .bottom) {
                    bottomResizeOverlay(verticalPadding: layout.verticalPadding)
                }
                .overlay(alignment: .trailing) {
                    sideResizeOverlay
                }
                .overlay(alignment: .bottomTrailing) {
                    cornerResizeOverlay(verticalPadding: layout.verticalPadding)
                }
                .onDisappear {
                    if bottomResizeHovered || sideResizeHovered || cornerResizeHovered {
                        bottomResizeHovered = false
                        sideResizeHovered = false
                        cornerResizeHovered = false
                        NSCursor.arrow.set()
                    }
                }
            }
        }
        .onChange(of: session.phase, initial: true) { _, next in
            guard var snapshot = next else { return }
            snapshot.image = nil
            retainedPhase = snapshot
        }
        .environment(\.glanceReduceMotionOverride, reduceMotionOverride)
        .systemTranslationDownload(request: $downloadRequest) { completion in
            await session.engine.availabilityStore.handleDownloadCompletion(completion)
        }
    }

    private func originalSection(
        for phase: TranslationSession.Phase,
        presentation: PanelPresentation,
        layout: PanelContentLayout,
        sidebarStyle: Bool
    ) -> some View {
        PanelOriginalSection(
            phase: phase,
            isSpeaking: presentation.isOriginalSpeaking,
            isCopied: presentation.isOriginalCopied,
            isSpeechEnabled: presentation.isOriginalSpeechEnabled,
            speechLanguageCode: presentation.originalSpeechLanguageCode,
            layout: layout,
            speech: speech,
            onCopyOriginal: actions.onCopyOriginal,
            reduceMotion: reduceMotion,
            sidebarStyle: sidebarStyle,
            isExpanded: $originalExpanded
        )
    }

    private func resultBody(
        for phase: TranslationSession.Phase,
        presentation: PanelPresentation,
        layout: PanelContentLayout
    ) -> some View {
        let headwordLang = presentation.originalSpeechLanguageCode ?? SourceLanguage.english.speechLanguageCode
        return TranslationResultBody(
            phase: phase,
            isEnglishDefinitionsExpanded: presentation.isEnglishDefinitionsExpanded,
            isHeadwordSpeaking: presentation.isOriginalSpeaking,
            isHeadwordCopied: presentation.isOriginalCopied,
            isHeadwordSpeechEnabled: !(phase.dictionaryEntry?.headword.isEmpty ?? true) && !presentation.showsStopButton,
            translationArea: presentation.translationArea,
            translationFontSize: layout.translationFontSize,
            originalFontSize: layout.originalFontSize,
            translationLineSpacing: layout.translationLineSpacing,
            originalLineSpacing: layout.originalLineSpacing,
            proseMaxWidth: PanelSizing.proseMaxWidth,
            horizontalPadding: 0,
            topPadding: 8,
            bottomPadding: 8,
            fadeTop: 10,
            fadeBottom: 8,
            bleedsHorizontalPadding: true,
            markdownStyle: .standard,
            reduceMotion: reduceMotion,
            reduceMotionOverride: reduceMotionOverride,
            onToggleEnglish: { englishDefinitionsExpanded.toggle() },
            onSpeakHeadword: phase.dictionaryEntry.map { entry in
                { speech.toggle(text: entry.headword, id: PanelPresentation.originalSpeechID, languageCode: headwordLang) }
            },
            onCopyHeadword: phase.dictionaryEntry.map { entry in
                { actions.onCopyOriginal(entry.headword) }
            },
            onResultChange: { englishDefinitionsExpanded = false },
            onContentHeightChange: { sizing.recordTranslationContent($0) }
        )
        .frame(minHeight: layout.minTranslationHeight, maxHeight: .infinity)
    }

    private var headerActions: PanelViewActions {
        var merged = actions
        let externalHandler = actions.onDownloadLocalLanguagePack
        merged.onDownloadLocalLanguagePack = { pair in
            downloadRequest = SystemTranslationDownloadRequest(pair: pair)
            externalHandler(pair)
        }
        return merged
    }

    private func bottomResizeOverlay(verticalPadding: CGFloat) -> some View {
        Color.clear
            .frame(height: PanelFrameGestureHandler.effectiveBottomResizeBandHeight(verticalPadding: verticalPadding))
            .contentShape(Rectangle())
            .onHover { bottomResizeHovered = $0; updateResizeCursor() }
    }

    private var sideResizeOverlay: some View {
        Color.clear
            .frame(width: PanelSizing.sideResizeBandWidth)
            .contentShape(Rectangle())
            .onHover { sideResizeHovered = $0; updateResizeCursor() }
    }

    private func cornerResizeOverlay(verticalPadding: CGFloat) -> some View {
        let cornerHeight = PanelFrameGestureHandler.effectiveCornerResizeBandHeight(verticalPadding: verticalPadding)
        return ZStack(alignment: .bottomTrailing) {
            Color.clear
            PanelCornerGrip()
                .stroke(DesignTokens.textTertiary.opacity(0.6), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
                .frame(width: 8, height: 8)
                .padding(.trailing, 6)
                .padding(.bottom, 6)
                .allowsHitTesting(false)
        }
        .frame(width: PanelSizing.cornerResizeBandSize, height: cornerHeight)
        .contentShape(Rectangle())
        .onHover { cornerResizeHovered = $0; updateResizeCursor() }
        .help("拖动底边调整高度，右边调整宽度")
    }

    private func updateResizeCursor() {
        if cornerResizeHovered || (sideResizeHovered && bottomResizeHovered) {
            NSCursor.frameResize(position: .bottomRight, directions: .all).set()
        } else if sideResizeHovered {
            NSCursor.resizeLeftRight.set()
        } else if bottomResizeHovered {
            NSCursor.resizeUpDown.set()
        } else {
            NSCursor.arrow.set()
        }
    }
}

struct TranslationResultBody: View {
    let phase: TranslationSession.Phase
    var isEnglishDefinitionsExpanded: Bool = false
    var isHeadwordSpeaking: Bool = false
    var isHeadwordCopied: Bool = false
    var isHeadwordSpeechEnabled: Bool = true
    let translationArea: PanelPresentation.TranslationArea?
    let translationFontSize: CGFloat
    let originalFontSize: CGFloat
    var translationLineSpacing: CGFloat = DesignTokens.Typography.translationLineSpacing
    var originalLineSpacing: CGFloat = DesignTokens.Typography.originalLineSpacing
    var proseMaxWidth: CGFloat = .infinity
    var horizontalPadding: CGFloat = 0
    var topPadding: CGFloat = 8
    var bottomPadding: CGFloat = 8
    var fadeTop: CGFloat = 10
    var fadeBottom: CGFloat = 8
    var bleedsHorizontalPadding: Bool = false
    var markdownStyle: PanelMarkdown.Style = .standard
    let reduceMotion: Bool
    let reduceMotionOverride: Bool?
    let onToggleEnglish: () -> Void
    var onSpeakHeadword: (() -> Void)? = nil
    var onCopyHeadword: (() -> Void)? = nil
    var onResultChange: (() -> Void)? = nil
    let onContentHeightChange: (CGFloat) -> Void

    @State private var scrollFollow = PanelScrollFollow()
    @State private var edgeFade = ScrollEdgeFadeState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("top")
                    content
                        .font(.system(size: translationFontSize))
                        .lineSpacing(translationLineSpacing)
                        .foregroundStyle(DesignTokens.textPrimary)
                        .frame(maxWidth: proseMaxWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, topPadding)
                        .padding(.bottom, bottomPadding)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            onContentHeightChange($0)
                        }
                    Color.clear.frame(height: 0).id("bottom")
                }
                .padding(.horizontal, bleedsHorizontalPadding ? DesignTokens.Spacing.small : 0)
            }
            .padding(.horizontal, bleedsHorizontalPadding ? -DesignTokens.Spacing.small : 0)
            .onScrollPhaseChange { _, newPhase, context in
                scrollFollow.phaseChanged(to: newPhase, geometry: context.geometry)
            }
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, geometry in
                scrollFollow.geometryChanged(geometry)
                let nextFade = ScrollEdgeFadeState.from(geometry)
                if nextFade != edgeFade { edgeFade = nextFade }
            }
            .opticalScrollEdgeFade(top: fadeTop, bottom: fadeBottom, state: edgeFade)
            .onChange(of: phase.translation) { _, _ in
                guard scrollFollow.shouldFollowOutput else { return }
                withAnimation(.none) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: phase.resultID, initial: true) { _, _ in
                onResultChange?()
                let isContextualExplainStream = phase.action != .explain
                    && phase.dictionaryEntry != nil
                    && !phase.isPureLocalDictionaryResult
                let startsAtTop = (phase.action == .explain || phase.dictionaryEntry != nil)
                    && !isContextualExplainStream
                scrollFollow.reset(followOutput: !startsAtTop)
                withAnimation(.none) {
                    if isContextualExplainStream {
                        proxy.scrollTo("contextualExplain", anchor: .top)
                    } else {
                        proxy.scrollTo(startsAtTop ? "top" : "bottom", anchor: startsAtTop ? .top : .bottom)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let entry = phase.dictionaryEntry {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
                PanelDictionaryCardView(
                    entry: entry,
                    isEnglishExpanded: isEnglishDefinitionsExpanded,
                    isSpeaking: isHeadwordSpeaking,
                    isCopied: isHeadwordCopied,
                    isSpeechEnabled: isHeadwordSpeechEnabled,
                    translationFontSize: translationFontSize,
                    originalFontSize: originalFontSize,
                    translationLineSpacing: translationLineSpacing,
                    originalLineSpacing: originalLineSpacing,
                    reduceMotion: reduceMotion,
                    colorScheme: colorScheme,
                    contrast: contrast,
                    onToggleEnglish: onToggleEnglish,
                    onSpeakHeadword: onSpeakHeadword,
                    onCopyHeadword: onCopyHeadword
                )
                .equatable()

                if let area = translationArea, area.showsLowerSection {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
                        OpticalDivider()
                        VStack(alignment: .leading, spacing: 6) {
                            if let sectionTitle = area.sectionTitle {
                                Text(sectionTitle)
                                    .font(.system(size: DesignTokens.Typography.bodyControl, weight: .semibold))
                                    .foregroundStyle(DesignTokens.textPrimary)
                            }
                            lowerContent(area: area)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id("contextualExplain")
                }
            }
        } else if let area = translationArea {
            lowerContent(area: area)
        }
    }

    @ViewBuilder
    private func lowerContent(area: PanelPresentation.TranslationArea) -> some View {
        if let placeholder = area.placeholderText {
            StreamingWaitLabel(
                text: placeholder,
                isAnimating: area.streamingState == .streaming,
                reduceMotionOverride: reduceMotionOverride
            )
        } else if !phase.translation.isEmpty {
            PanelMarkdownText(
                text: phase.translation,
                fontScale: translationFontSize / DesignTokens.Typography.translation,
                style: markdownStyle,
                streamingState: area.streamingState,
                reduceMotion: reduceMotion,
                colorScheme: colorScheme,
                contrast: contrast
            )
            .equatable()
            .textSelection(.enabled)
            .allowsHitTesting(area.isTextSelectionEnabled)
        }
    }
}

struct PanelStatusMessages: View {
    let messages: [PanelPresentation.StatusMessage]
    let fontSize: CGFloat
    let buttonFontSize: CGFloat
    let reduceMotion: Bool
    var usesAnimation: Bool = false
    let onOpenSettings: () -> Void

    var body: some View {
        let messageIDs = messages.map(\.id)
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            ForEach(messages) { message in
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.small) {
                    Label(message.text, systemImage: message.iconName)
                        .font(.system(size: fontSize))
                        .foregroundStyle(message.isWarning ? DesignTokens.Status.warning : DesignTokens.textSecondary)
                    if message.offersSettings {
                        Spacer(minLength: 4)
                        PanelRoleButton(role: .secondary, action: onOpenSettings) {
                            Text("前往设置…")
                                .font(.system(size: buttonFontSize, weight: .medium))
                                .padding(.horizontal, DesignTokens.Spacing.small)
                                .frame(minHeight: 24)
                        }
                        .accessibilityLabel("前往设置…")
                    }
                }
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .animation(
            usesAnimation ? DesignTokens.Motion.easeOut(
                messages.isEmpty ? DesignTokens.Motion.panelDismissDuration : DesignTokens.Motion.panelAppearDuration,
                reduceMotion: reduceMotion
            ) : nil,
            value: messageIDs
        )
    }
}
