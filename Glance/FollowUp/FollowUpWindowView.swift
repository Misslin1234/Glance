import AppKit
import SwiftUI

struct FollowUpWindowView: View {
    private enum CopyTarget: Hashable {
        case initial, transcript, source, answer(UUID)
    }

    @Bindable var session: FollowUpSession
    let readingTextSize: () -> ReadingTextSize
    let focusRequest: FollowUpFocusRequest
    var configureProvider: (UUID?) -> Void = { _ in }
    var reduceMotionOverride: Bool? = nil

    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    private struct TranscriptCopyDigest: Equatable {
        let turnCount: Int
        let lastAnswerID: UUID?
        let lastTextCount: Int
        let isStreaming: Bool
    }

    @State private var isSourceOpen = false
    @State private var isSourceStripExpanded = false
    @State private var composerFocused = false
    @State private var composerFocusGeneration = 0
    @State private var composerEditorHeight = DesignTokens.FollowUp.inputMinimumHeight
    @State private var restartConfirmationPresented = false
    @State private var copyState = PanelScopedCopyState<CopyTarget>()
    @State private var expandedQuestions: Set<UUID> = []
    @State private var tailRoomRequired = true
    @State private var positionedAnswerID: UUID?
    @State private var readingPosition = FollowUpReadingPosition()
    @State private var readingFade = ScrollEdgeFadeState()
    @State private var latestHeight: CGFloat = 0
    @State private var isLatestOffscreen = false
    @State private var latestBelowViewport = false
    @State private var initialExplanationHeight: CGFloat?
    @State private var turnHeights: [UUID: CGFloat] = [:]
    @State private var refusalExpanded = false

    private var currentTextSize: ReadingTextSize {
        readingTextSize()
    }

    private var bodySize: CGFloat {
        DesignTokens.Typography.size(DesignTokens.Typography.bodyReading, textSize: currentTextSize)
    }

    private var originalSize: CGFloat {
        DesignTokens.Typography.size(DesignTokens.Typography.panelOriginal, textSize: currentTextSize)
    }

    private var markdownScale: CGFloat {
        DesignTokens.Typography.fontScale(for: currentTextSize)
    }

    private var translationLineSpacing: CGFloat {
        DesignTokens.Typography.lineSpacing(DesignTokens.Typography.translationLineSpacing, scale: markdownScale)
    }

    private var originalLineSpacing: CGFloat {
        DesignTokens.Typography.lineSpacing(DesignTokens.Typography.originalLineSpacing, scale: markdownScale)
    }

    private func easeOut(_ duration: TimeInterval = DesignTokens.Motion.controlStateDuration) -> Animation? {
        DesignTokens.Motion.easeOut(duration, reduceMotion: reduceMotion)
    }

    var body: some View {
        GeometryReader { windowGeometry in
            let sourcePresentation = FollowUpSourcePresentation(
                windowWidth: windowGeometry.size.width,
                isSourceOpen: isSourceOpen,
                isStripExpanded: isSourceStripExpanded
            )
            VStack(alignment: .leading, spacing: 0) {
                header(sourcePresentation: sourcePresentation, windowWidth: windowGeometry.size.width)
                OpticalDivider()
                studyBody(sourcePresentation: sourcePresentation, windowWidth: windowGeometry.size.width)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .opticalWindowSurface()
        .environment(\.glanceReduceMotionOverride, reduceMotionOverride)
        .onAppear { composerFocusGeneration += 1 }
        .onChange(of: focusRequest.generation) { _, _ in composerFocusGeneration += 1 }
        .alert("开始新的追问？", isPresented: $restartConfirmationPresented) {
            Button("取消", role: .cancel) {}
            Button("清除并重新开始", role: .destructive) {
                resetPresentationState()
                session.restart()
                composerFocusGeneration += 1
            }
        } message: {
            Text("会清除当前问答和草稿，保留原文与初始解释。生成中的回答会停止，之后不会自动发送。需要保留的内容请先复制。")
        }
    }

    private func resetPresentationState() {
        expandedQuestions = []
        latestHeight = 0
        isLatestOffscreen = false
        latestBelowViewport = false
        turnHeights = [:]
        positionedAnswerID = nil
        copyState.clear()
        refusalExpanded = false
        tailRoomRequired = true
        readingPosition.invalidateScrollOperations()
    }

    private var canRestartFollowUp: Bool {
        !session.turns.isEmpty
            || session.isStreaming
            || !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var transcriptCopyDigest: TranscriptCopyDigest {
        let last = session.turns.last
        return TranscriptCopyDigest(
            turnCount: session.turns.count,
            lastAnswerID: last?.answerID,
            lastTextCount: last?.answer.count ?? 0,
            isStreaming: session.isStreaming
        )
    }

    private var providerMetaText: some View {
        Text("\(session.seed.providerProfileName) · \(session.seed.targetLanguage.displayName)")
            .font(DesignTokens.Typography.monoMetaFont())
            .foregroundStyle(DesignTokens.textTertiary)
            .lineLimit(1)
            .truncationMode(.tail)
            .help("服务方案：\(session.seed.providerProfileName)；回答语言：\(session.seed.targetLanguage.displayName)")
    }

    private func header(sourcePresentation: FollowUpSourcePresentation, windowWidth: CGFloat) -> some View {
        HStack(spacing: DesignTokens.Spacing.small) {
            Text(FollowUpSourcePresentation.windowTopicTitle(from: session.seed.originalText))
                .font(.system(size: DesignTokens.Typography.bodyControl, weight: .semibold))
                .foregroundStyle(DesignTokens.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            if windowWidth >= 600 {
                providerMetaText
                    .frame(maxWidth: 180, alignment: .leading)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                sourceToggleButton(sourcePresentation)
                CopyActionButton(
                    isCopied: copyState.isCopied(.transcript),
                    title: "复制对话",
                    fontSize: DesignTokens.Typography.bodyMeta,
                    iconSize: 12,
                    reduceMotion: reduceMotion
                ) {
                    if let text = session.transcriptForCopy { copy(text, target: .transcript) }
                }
                .accessibilityLabel("复制对话")
                .help(copyState.isCopied(.transcript) ? "已复制对话" : "复制完整原文、初始解释和全部可见问答（含未完成标记）")

                PanelRoleButton(role: .icon) {
                    restartConfirmationPresented = true
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
                        .frame(width: DesignTokens.Panel.controlHeight, height: DesignTokens.Panel.controlHeight)
                }
                .disabled(!canRestartFollowUp)
                .accessibilityLabel("开始新的追问")
                .accessibilityAction(named: Text("开始新的追问")) {
                    if canRestartFollowUp { restartConfirmationPresented = true }
                }
                .help(canRestartFollowUp ? "开始新的追问…" : "当前没有可清空的追问记录")
            }
            .fixedSize()
            .layoutPriority(1)
        }
        .padding(.leading, DesignTokens.FollowUp.trafficLightClearance)
        .padding(.trailing, 14)
        .frame(height: DesignTokens.FollowUp.topBarHeight)
        .background { OpticalTitlebarDragRegion() }
    }

    private func sourceToggleButton(_ presentation: FollowUpSourcePresentation) -> some View {
        PanelControlButton(
            restingFill: isSourceOpen ? DesignTokens.Brand.accentSoftFill : DesignTokens.InteractionStates.fieldFill
        ) {
            withAnimation(easeOut(DesignTokens.Motion.panelAppearDuration)) {
                isSourceOpen.toggle()
                if !isSourceOpen { isSourceStripExpanded = false }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: presentation.toggleIconName)
                    .font(.system(size: 12, weight: .medium))
                    .accessibilityHidden(true)
                PanelStableSlotText(
                    text: presentation.toggleButtonTitle,
                    candidates: ["查看原文", "收起原文"],
                    alignment: .center,
                    reduceMotion: reduceMotion
                )
                .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
            }
            .foregroundStyle(isSourceOpen ? DesignTokens.Brand.accentInk : DesignTokens.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: DesignTokens.Panel.controlHeight)
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.InteractionStates.controlFillRadius, style: .continuous)
                    .strokeBorder(
                        isSourceOpen ? DesignTokens.Brand.accentInk.opacity(0.22) : DesignTokens.Chrome.hairlineBorder,
                        lineWidth: DesignTokens.Chrome.borderWidth
                    )
            }
            .accessibilityHidden(true)
        }
        .accessibilityLabel(presentation.toggleButtonTitle)
        .help(presentation.toggleButtonHelp)
        .animation(easeOut(), value: isSourceOpen)
    }

    private func studyBody(sourcePresentation: FollowUpSourcePresentation, windowWidth: CGFloat) -> some View {
        let showsStickyStrip: Bool
        if case .stickyTopStrip = sourcePresentation.placement { showsStickyStrip = true } else { showsStickyStrip = false }

        return HStack(alignment: .top, spacing: 0) {
            if case .leftDrawer(let width) = sourcePresentation.placement {
                FollowUpSourceView(
                    mode: .drawer,
                    originalText: session.seed.originalText,
                    textSize: originalSize,
                    lineSpacing: originalLineSpacing,
                    isCopied: copyState.isCopied(.source),
                    reduceMotion: reduceMotion,
                    onCopy: { copy(session.seed.originalText, target: .source) }
                )
                .frame(width: width)
                .transition(reduceMotion ? .identity : .move(edge: .leading).combined(with: .opacity))
                OpticalDivider(axis: .vertical)
            }

            VStack(spacing: 0) {
                if case .stickyTopStrip(let expanded) = sourcePresentation.placement {
                    FollowUpSourceView(
                        mode: .stickyStrip(expanded: expanded, onToggleExpanded: {
                            withAnimation(easeOut(DesignTokens.Motion.panelAppearDuration)) {
                                isSourceStripExpanded.toggle()
                            }
                        }),
                        originalText: session.seed.originalText,
                        textSize: originalSize,
                        lineSpacing: originalLineSpacing,
                        availableWidth: windowWidth,
                        isCopied: copyState.isCopied(.source),
                        reduceMotion: reduceMotion,
                        onCopy: { copy(session.seed.originalText, target: .source) }
                    )
                    .transition(reduceMotion ? .identity : .move(edge: .top).combined(with: .opacity))
                    OpticalDivider()
                }

                reading(windowWidth: windowWidth, hasStickyHeader: showsStickyStrip).clipped()
                OpticalDivider()
                    .opacity(readingFade.showBottom ? 1 : 0)
                    .animation(easeOut(), value: readingFade.showBottom)
                composerArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func reading(windowWidth: CGFloat, hasStickyHeader: Bool) -> some View {
        let topContentPadding: CGFloat = DesignTokens.Spacing.xLarge

        return GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.FollowUp.turnSpacing) {
                        initialExplanation(windowWidth: windowWidth)
                            .id("initialExplanation")
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                if abs((initialExplanationHeight ?? -1) - height) > 0.5 {
                                    initialExplanationHeight = height
                                }
                            }

                        ForEach(session.turns) { turn in
                            FollowUpTurnView(
                                turn: turn,
                                bodySize: bodySize,
                                markdownScale: markdownScale,
                                translationLineSpacing: translationLineSpacing,
                                originalLineSpacing: originalLineSpacing,
                                colorScheme: colorScheme,
                                contrast: contrast,
                                reduceMotion: reduceMotion,
                                reduceMotionOverride: reduceMotionOverride,
                                isQuestionExpanded: expandedQuestions.contains(turn.id),
                                isCopied: copyState.isCopied(.answer(turn.answerID)),
                                canRetry: session.canRetry(turnID: turn.id),
                                onToggleQuestionExpanded: {
                                    if !expandedQuestions.insert(turn.id).inserted { expandedQuestions.remove(turn.id) }
                                },
                                onRetry: { session.retry(turnID: turn.id) },
                                onCopyAnswer: {
                                    if let text = session.answerForCopy(turnID: turn.id) {
                                        copy(text, target: .answer(turn.answerID))
                                    }
                                }
                            )
                            .id(turn.id)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("followUpReading")) } action: { frame in
                                if abs((turnHeights[turn.id] ?? -1) - frame.height) > 0.5 { turnHeights[turn.id] = frame.height }
                                if turn.id == session.turns.last?.id {
                                    if abs(latestHeight - frame.height) > 0.5 { latestHeight = frame.height }
                                    if abs(frame.minY) < 2, positionedAnswerID != turn.answerID {
                                        positionedAnswerID = turn.answerID
                                    }
                                    let offscreen = frame.maxY < 0 || frame.minY > viewport.size.height
                                    if isLatestOffscreen != offscreen { isLatestOffscreen = offscreen }
                                    let below = frame.minY > viewport.size.height
                                    if latestBelowViewport != below { latestBelowViewport = below }
                                    if tailRoomRequired,
                                       FollowUpTailRoomPolicy.canReleaseTailRoom(
                                           hasLatestAnswer: true,
                                           positionedMatches: positionedAnswerID == turn.answerID,
                                           isStreaming: session.isStreaming,
                                           isAnimatingScroll: readingPosition.isAnimatingScroll,
                                           latestMinY: frame.minY,
                                           viewportHeight: viewport.size.height
                                       ) {
                                        tailRoomRequired = false
                                    }
                                }
                            }
                        }

                        let tailRoomHeight = FollowUpTailRoomPolicy.height(
                            turnCount: session.turns.count,
                            isStreaming: session.isStreaming,
                            latestMinY: latestBelowViewport ? viewport.size.height + 1 : 0,
                            latestHeight: latestHeight,
                            contentBeforeLatestHeight: measuredContentBeforeLatestHeight(),
                            viewportHeight: viewport.size.height,
                            chromeOverhead: topContentPadding + DesignTokens.FollowUp.turnSpacing,
                            positionedAnswerIDMatches: !readingPosition.isAnimatingScroll
                                && positionedAnswerID == session.turns.last?.answerID,
                            isTailRoomRequired: tailRoomRequired
                        )
                        if tailRoomHeight > 0 { Color.clear.frame(height: tailRoomHeight) }
                    }
                    .frame(maxWidth: DesignTokens.FollowUp.readingWidth, alignment: .leading)
                    .padding(.horizontal, DesignTokens.Spacing.xLarge)
                    .padding(.top, topContentPadding)
                    .padding(.bottom, DesignTokens.FollowUp.contentInset)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .background(FollowUpReadingBridge(position: readingPosition))
                }
                .coordinateSpace(name: "followUpReading")
                .trackScrollEdgeFade($readingFade)
                .opticalScrollEdgeFade(top: hasStickyHeader ? 12 : 10, bottom: 16, state: readingFade)
                .padding(.top, hasStickyHeader ? DesignTokens.Spacing.medium : 0)
                .overlay(alignment: .bottomTrailing) {
                    let showsReturn = session.turns.last != nil && isLatestOffscreen
                    Group {
                        if let latest = session.turns.last, showsReturn {
                            returnToLatestButton(latestID: latest.id, proxy: proxy)
                                .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 6)))
                        }
                    }
                    .animation(easeOut(), value: showsReturn)
                }
                .onChange(of: session.isStreaming) { _, isStreaming in
                    let latestAnswerID = session.turns.last?.answerID
                    if !isStreaming,
                       tailRoomRequired,
                       latestBelowViewport,
                       let latestAnswerID,
                       positionedAnswerID == latestAnswerID,
                       !readingPosition.isAnimatingScroll {
                        tailRoomRequired = false
                    }
                }
                .onChange(of: session.turns.last?.answerID) { _, answerID in
                    readingPosition.invalidateScrollOperations()
                    tailRoomRequired = true
                    latestHeight = 0
                    isLatestOffscreen = false
                    latestBelowViewport = false
                    positionedAnswerID = nil
                    if answerID == nil {
                        expandedQuestions = []
                        turnHeights = [:]
                        refusalExpanded = false
                    }
                    let scrollToTarget = {
                        withAnimation(.none) {
                            if answerID != nil, let turnID = session.turns.last?.id {
                                proxy.scrollTo(turnID, anchor: .top)
                            } else {
                                proxy.scrollTo("initialExplanation", anchor: .top)
                            }
                        }
                    }
                    scrollToTarget()
                    DispatchQueue.main.async {
                        guard session.turns.last?.answerID == answerID else { return }
                        scrollToTarget()
                    }
                    if case .answer = copyState.copiedID { copyState.clear() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: transcriptCopyDigest) { _, _ in
            if copyState.isCopied(.transcript) { copyState.clear() }
        }
    }

    private func returnToLatestButton(latestID: UUID, proxy: ScrollViewProxy) -> some View {
        PanelRoleButton(title: "回到最新回答", systemImage: "arrow.down", role: .secondary, isCapsule: true) {
            positionedAnswerID = nil
            tailRoomRequired = true
            let token = readingPosition.prepareScrollToLatest()
            DispatchQueue.main.async {
                readingPosition.scrollSmoothly(token: token, duration: 0.10, reduceMotion: reduceMotion) {
                    proxy.scrollTo(latestID, anchor: .top)
                }
            }
        }
        .background(DesignTokens.Settings.cardBackground, in: Capsule(style: .continuous))
        .shadow(color: DesignTokens.Chrome.shadowColor.opacity(0.45), radius: 8, y: 3)
        .accessibilityLabel("回到最新回答")
        .padding(DesignTokens.Spacing.medium)
    }

    private func measuredContentBeforeLatestHeight() -> CGFloat? {
        guard !session.turns.isEmpty else { return 0 }
        guard let initialHeight = initialExplanationHeight else { return nil }
        return session.turns.dropLast().reduce(initialHeight) { partial, turn in
            partial + (turnHeights[turn.id] ?? 0) + DesignTokens.FollowUp.turnSpacing
        }
    }

    private func initialExplanation(windowWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            HStack(spacing: DesignTokens.Spacing.small) {
                Text("初始解释")
                    .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                    .foregroundStyle(DesignTokens.textTertiary)
                    .fixedSize()
                if windowWidth < 600 {
                    Text("·")
                        .font(DesignTokens.Typography.monoMetaFont())
                        .foregroundStyle(DesignTokens.textTertiary.opacity(0.6))
                    providerMetaText
                }
                Spacer(minLength: 0)
                CopyActionButton(
                    isCopied: copyState.isCopied(.initial),
                    title: "复制",
                    fontSize: DesignTokens.Typography.bodyMeta,
                    iconSize: 11.5,
                    reduceMotion: reduceMotion
                ) {
                    copy(session.seed.initialExplanation, target: .initial)
                }
                .fixedSize()
                .accessibilityLabel("复制初始解释")
                .help(copyState.isCopied(.initial) ? "已复制初始解释" : "复制初始解释")
            }

            FollowUpMarkdownBody(
                text: session.seed.initialExplanation, bodySize: bodySize, markdownScale: markdownScale,
                lineSpacing: translationLineSpacing,
                colorScheme: colorScheme, contrast: contrast
            )

            if !session.turns.isEmpty {
                OpticalDivider().padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var visibleStatusMessage: String? {
        guard let message = session.statusMessage,
              message != FollowUpBudget.questionExceededMessage else { return nil }
        return message
    }

    private var composerArea: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if let message = visibleStatusMessage {
                    HStack(alignment: .top, spacing: DesignTokens.Spacing.small) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DesignTokens.Status.warning)
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
                            Text(message).lineLimit(refusalExpanded ? nil : 2)
                            HStack(spacing: DesignTokens.Spacing.medium) {
                                if message.count > 65 {
                                    Button(refusalExpanded ? "收起详情" : "查看详情") { refusalExpanded.toggle() }
                                        .buttonStyle(.borderless)
                                        .foregroundStyle(DesignTokens.Brand.accentInk)
                                }
                                if session.needsProviderConfiguration {
                                    Button("配置服务…") {
                                        configureProvider(session.seed.providerProfileID)
                                        NSApp.activate(ignoringOtherApps: true)
                                        openSettings()
                                    }
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(DesignTokens.Brand.accentInk)
                                }
                            }
                        }
                    }
                    .font(.system(size: DesignTokens.Typography.bodyMeta))
                    .foregroundStyle(DesignTokens.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        DesignTokens.Status.warning.opacity(colorScheme == .dark ? 0.14 : 0.08),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(DesignTokens.Status.warning.opacity(0.28), lineWidth: 0.5)
                    }
                    .animation(easeOut(DesignTokens.Motion.panelAppearDuration), value: refusalExpanded)
                    .padding(.bottom, DesignTokens.Spacing.small)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            .clipped()
            .animation(easeOut(), value: visibleStatusMessage)

            floatingPillComposer
        }
        .frame(maxWidth: DesignTokens.FollowUp.readingWidth, alignment: .leading)
        .padding(.horizontal, DesignTokens.Spacing.xLarge)
        .padding(.top, DesignTokens.Spacing.medium)
        .padding(.bottom, DesignTokens.Spacing.large)
        .frame(maxWidth: .infinity)
    }

    private var floatingPillComposer: some View {
        let pillShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let isOverLimit = session.draft.count > FollowUpBudget.questionCharacters

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            OpticalTextEditor(
                text: $session.draft,
                placeholder: "继续提问…",
                fontSize: DesignTokens.Typography.bodyControl,
                lineSpacing: DesignTokens.Typography.originalLineSpacing,
                focusGeneration: composerFocusGeneration,
                isSubmitEnabled: { session.canSend },
                accessibilityLabelText: "追问输入框",
                onFocusChange: { composerFocused = $0 },
                onSubmit: { session.submit() },
                onEscape: {
                    guard session.isStreaming else { return false }
                    session.stop()
                    return true
                },
                onHeightChange: { measured in
                    let clamped = min(DesignTokens.FollowUp.inputMaximumHeight, max(DesignTokens.FollowUp.inputMinimumHeight, measured))
                    if abs(composerEditorHeight - clamped) > 0.5 { composerEditorHeight = clamped }
                }
            )
            .frame(height: composerEditorHeight)

            if isOverLimit {
                Text(verbatim: "问题超过 \(FollowUpBudget.questionCharacters) 字，请缩短后发送。")
                    .font(.system(size: DesignTokens.Typography.bodyMeta))
                    .foregroundStyle(DesignTokens.Status.warning)
                    .help(FollowUpBudget.questionExceededMessage)
            }

            HStack(alignment: .center, spacing: DesignTokens.Spacing.small) {
                if session.isStreaming {
                    Text("完成后可发送下一问")
                        .font(.system(size: DesignTokens.Typography.bodyMeta))
                        .foregroundStyle(DesignTokens.textSecondary)
                } else {
                    Text("Enter 发送 · ⇧Enter 换行")
                        .font(.system(size: DesignTokens.Typography.bodyMeta))
                        .foregroundStyle(DesignTokens.textTertiary)
                        .lineLimit(1)
                        .accessibilityLabel("Enter 发送 · Shift+Enter 换行")
                }

                Spacer(minLength: DesignTokens.Spacing.small)

                if session.draft.count >= FollowUpBudget.questionCharacters * 4 / 5 {
                    Text(verbatim: "\(session.draft.count)/\(FollowUpBudget.questionCharacters)")
                        .font(DesignTokens.Typography.monoMetaFont())
                        .foregroundStyle(isOverLimit ? DesignTokens.Status.warning : DesignTokens.textTertiary)
                        .accessibilityLabel(Text(verbatim: "问题字数 \(session.draft.count)，上限 \(FollowUpBudget.questionCharacters)"))
                        .help(isOverLimit
                              ? "问题超过 \(FollowUpBudget.questionCharacters) 字，请缩短后发送"
                              : "问题最多 \(FollowUpBudget.questionCharacters) 字")
                }

                morphingActionCTA
            }
            .frame(minHeight: DesignTokens.Panel.controlHeight)
        }
        .padding(14)
        .background(DesignTokens.Settings.cardBackground, in: pillShape)
        .overlay {
            pillShape.strokeBorder(
                composerFocused
                    ? DesignTokens.Brand.accentInk.opacity(colorScheme == .dark ? 0.58 : 0.45)
                    : DesignTokens.Chrome.hairlineBorder,
                lineWidth: composerFocused ? 1.25 : DesignTokens.Chrome.borderWidth
            )
        }
        .shadow(
            color: composerFocused
                ? DesignTokens.Brand.accentInk.opacity(colorScheme == .dark ? 0.16 : 0.09)
                : DesignTokens.Chrome.shadowColor.opacity(0.32),
            radius: composerFocused ? 10 : 8,
            y: 2
        )
        .animation(easeOut(), value: composerFocused)
    }

    @ViewBuilder
    private var morphingActionCTA: some View {
        if session.isStreaming {
            PanelRoleButton(title: "停止", systemImage: "stop.fill", role: .secondary, isCapsule: true) {
                session.stop()
            }
            .accessibilityLabel("停止")
            .help("停止生成（Esc）")
        } else {
            PanelRoleButton(title: "发送", systemImage: "arrow.up", role: .primary, isCapsule: true) {
                session.submit()
            }
            .disabled(!session.canSend)
            .accessibilityLabel("发送")
            .help("发送问题（Enter / ⌘Enter）")
        }
    }

    private func copy(_ text: String, target: CopyTarget) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copyState.flash(target)
    }
}
