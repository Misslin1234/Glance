import AppKit
import Observation
import SwiftUI

final class FloatingCommandCapsulePanel: NSPanel {
    var onKeyEvent: ((NSEvent) -> Bool)?
    var onEscapeAction: (() -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    static func capsule(contentViewController: NSViewController) -> FloatingCommandCapsulePanel {
        let panel = FloatingCommandCapsulePanel(contentViewController: contentViewController)
        panel.title = "输入翻译"
        panel.styleMask = [.borderless]
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.contains(.command),
           onKeyEvent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if (firstResponder as? NSTextView)?.hasMarkedText() == true {
            super.cancelOperation(sender)
            return
        }
        if onEscapeAction?() == true { return }
        super.cancelOperation(sender)
    }
}

@MainActor
@Observable
final class InputTranslationController {
    private(set) var session: TranslationSession
    let actionState = PanelActionState()
    let speech = PanelSpeechController()

    var draft = "" {
        didSet {
            if draft != oldValue {
                inlineMessage = nil
                scheduleFrameSettle()
            }
        }
    }
    var selectedAction: HintAction = .translate
    var targetMode: TranslationTargetMode = .automatic
    var sourceLanguage: SourceLanguage? = nil
    var selectedProviderProfileID: UUID? = nil
    private(set) var splitPreference: InputCapsuleSplitPreference = .automatic
    var inlineMessage: String?
    var englishDefinitionsExpanded = false
    private(set) var focusGeneration = 0
    private(set) var selectAllGeneration = 0
    private(set) var lastSubmittedText: String?

    @ObservationIgnored private let settings: () -> LLMSettings
    @ObservationIgnored private let providerProfiles: () -> [ProviderProfile]
    @ObservationIgnored private let defaultProviderProfileID: () -> UUID?
    @ObservationIgnored private let readingTextSize: () -> ReadingTextSize
    @ObservationIgnored private let favoriteStore: FavoriteStore?
    @ObservationIgnored private let followUpWindow: FollowUpWindowController?
    @ObservationIgnored private let onOpenFollowUp: ((FollowUpSeed) -> Void)?
    @ObservationIgnored private let arbiter: IntentArbiter
    @ObservationIgnored private let preWarm: (any ConnectionPreWarmPort)?
    @ObservationIgnored private let selectionReader: any PanelSelectionReading
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let onWillSubmit: () -> Void
    @ObservationIgnored private let configureService: () -> Void
    @ObservationIgnored private let customReduceMotion: (() -> Bool)?

    @ObservationIgnored private var panel: FloatingCommandCapsulePanel?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var windowKeyObserver: NSObjectProtocol?
    @ObservationIgnored private var measuredContentHeight: CGFloat = 0
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var isDismissing = false
    @ObservationIgnored private var dismissGeneration = 0
    @ObservationIgnored private var pendingResetAfterDismiss = false

    init(
        makeSession: (() -> TranslationSession)? = nil,
        settings: @escaping () -> LLMSettings,
        providerProfiles: @escaping () -> [ProviderProfile] = { [] },
        defaultProviderProfileID: @escaping () -> UUID? = { nil },
        readingTextSize: @escaping () -> ReadingTextSize = { .standard },
        favoriteStore: FavoriteStore? = nil,
        followUpWindow: FollowUpWindowController? = nil,
        onOpenFollowUp: ((FollowUpSeed) -> Void)? = nil,
        arbiter: IntentArbiter = IntentArbiter(),
        preWarm: (any ConnectionPreWarmPort)? = nil,
        selectionReader: any PanelSelectionReading = ResponderChainSelectionReader(),
        pasteboard: NSPasteboard = .general,
        onWillSubmit: @escaping () -> Void = {},
        configureService: @escaping () -> Void = {},
        reduceMotion: (() -> Bool)? = nil
    ) {
        let sessionFactory = makeSession ?? {
            TranslationSession(service: TranslationService(), settings: settings, cache: .shared)
        }
        self.session = sessionFactory()
        self.settings = settings
        self.providerProfiles = providerProfiles
        self.defaultProviderProfileID = defaultProviderProfileID
        self.readingTextSize = readingTextSize
        self.favoriteStore = favoriteStore
        self.followUpWindow = followUpWindow
        self.onOpenFollowUp = onOpenFollowUp
        self.arbiter = arbiter
        self.preWarm = preWarm
        self.selectionReader = selectionReader
        self.pasteboard = pasteboard
        self.onWillSubmit = onWillSubmit
        self.configureService = configureService
        self.customReduceMotion = reduceMotion
    }

    isolated deinit {
        settleTask?.cancel()
        settleTask = nil
        removeMonitors()
        speech.stop()
        session.stop()
        teardownPanel()
    }

    var isVisible: Bool { panel?.isVisible == true && !isDismissing }
    var isKeyWindow: Bool { panel?.isKeyWindow == true && !isDismissing }
    var capsuleWindowNumber: Int? { panel?.windowNumber }
    var capsuleFrame: CGRect? { panel?.frame }
    var capsuleLevel: NSWindow.Level? { panel?.level }
    var currentReadingTextSize: ReadingTextSize { readingTextSize() }
    var reduceMotion: Bool {
        customReduceMotion?() ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var characterCount: Int { draft.count }
    var canSubmit: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && characterCount <= TranslationSession.maxCharacters
    }

    private var hasConfiguredCloudProvider: Bool {
        !providerProfiles().isEmpty || session.engine.cloud.isServiceConfigured(settings())
    }

    var presentation: InputCapsulePresentation {
        let snapshot = settings()
        let isFavorited = session.phase
            .flatMap { actionState.favorite.matchingFavoriteID(currentResultID: $0.resultID) }
            .map { favoriteStore?.contains($0) ?? false } ?? false
        return InputCapsulePresentation(input: InputCapsulePresentationInput(
            draft: draft,
            selectedAction: selectedAction,
            targetMode: targetMode,
            sourceLanguage: sourceLanguage,
            selectedProviderProfileID: selectedProviderProfileID,
            splitPreference: splitPreference,
            inlineMessage: inlineMessage,
            phase: session.phase,
            customActions: snapshot.customActions,
            providerProfiles: providerProfiles(),
            defaultProviderProfileID: defaultProviderProfileID(),
            defaultTargetLanguage: snapshot.targetLanguage,
            isCopied: actionState.copy.isCopied,
            isFavorited: isFavorited,
            speakingID: speech.speakingID,
            favoriteErrorMessage: actionState.favorite.errorMessage,
            englishDefinitionsExpanded: englishDefinitionsExpanded,
            systemTranslationStatus: session.currentSystemPairStatus,
            systemLanguagePair: session.currentSystemLanguagePair,
            hasUsableCloudService: hasConfiguredCloudProvider
        ))
    }

    func show() {
        arbiter.arbitrate(.inputTranslation)
        preWarm?.preWarm()

        if isDismissing {
            dismissGeneration += 1
            isDismissing = false
            if pendingResetAfterDismiss {
                pendingResetAfterDismiss = false
                resetSessionState(resetActionAndSource: true)
            }
        }

        if draft.isEmpty && session.phase == nil {
            let snapshot = settings()
            targetMode = snapshot.automaticallySelectTargetLanguage
                ? .automatic : .fixed(snapshot.targetLanguage)
            selectedProviderProfileID = defaultProviderProfileID() ?? snapshot.providerProfileID
        }
        inlineMessage = nil

        let wasVisible = isVisible
        let capsule = ensurePanel()
        capsule.ignoresMouseEvents = false
        capsule.title = "输入翻译"
        capsule.level = .floating

        if !wasVisible {
            let visible = ScreenAnchor.visibleFrame(containing: NSEvent.mouseLocation)
            let size = InputCapsuleLayout.targetSize(
                mode: presentation.layoutMode,
                measuredContentHeight: measuredContentHeight,
                visibleFrame: visible
            )
            capsule.setFrame(
                InputCapsuleLayout.targetFrame(size: size, previousFrame: nil, visibleFrame: visible),
                display: false
            )
        }

        NSApp.activate(ignoringOtherApps: true)
        FloatingPanelMotion.cancelAnimations(on: capsule)
        capsule.alphaValue = 1
        capsule.makeKeyAndOrderFront(nil)
        installMonitorsIfNeeded()
        focusGeneration += 1
        scheduleFrameSettle()
    }

    func toggle() {
        if isVisible && isKeyWindow { dismiss() } else { show() }
    }

    func dismiss() {
        settleTask?.cancel()
        settleTask = nil
        let hadResult = session.phase != nil
        if session.isStreaming { session.cancel() }
        speech.stop()
        removeMonitors()
        inlineMessage = nil

        guard let panel, panel.isVisible, !reduceMotion else {
            dismissGeneration += 1
            isDismissing = false
            pendingResetAfterDismiss = false
            teardownPanel()
            if hadResult { resetSessionState(resetActionAndSource: true) }
            return
        }

        isDismissing = true
        pendingResetAfterDismiss = hadResult
        dismissGeneration += 1
        let generation = dismissGeneration
        panel.ignoresMouseEvents = true

        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, self.isDismissing, self.dismissGeneration == generation else { return }
            self.isDismissing = false
            self.teardownPanel()
            if self.pendingResetAfterDismiss {
                self.pendingResetAfterDismiss = false
                self.resetSessionState(resetActionAndSource: true)
            }
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = DesignTokens.Motion.panelDismissDuration
            context.timingFunction = DesignTokens.Motion.caTimingFunction
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { finish() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + DesignTokens.Motion.panelDismissDuration + 0.08) {
            MainActor.assumeIsolated { finish() }
        }
    }

    private func teardownPanel() {
        guard let panel else { return }
        self.panel = nil
        selectAllGeneration = 0
        panel.onKeyEvent = nil
        panel.onEscapeAction = nil
        panel.orderOut(nil)
        panel.contentViewController = nil
        panel.close()
    }

    private func resetSessionState(resetActionAndSource: Bool) {
        session.stop()
        actionState.copy.clear()
        actionState.favorite.clear()
        draft = ""
        lastSubmittedText = nil
        splitPreference = .automatic
        selectAllGeneration = 0
        if resetActionAndSource {
            selectedAction = .translate
            sourceLanguage = nil
        }
        englishDefinitionsExpanded = false
        measuredContentHeight = 0
    }

    func submit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSubmit else {
            inlineMessage = trimmed.isEmpty
                ? "请输入要翻译的内容"
                : "超过 \(TranslationSession.maxCharacters.formatted()) 字，暂不能发送"
            return
        }
        inlineMessage = nil
        arbiter.arbitrate(.inputTranslation)
        onWillSubmit()
        lastSubmittedText = trimmed
        let intent = resolvedIntent(for: selectedAction, targetMode: targetMode)
        performInPlace {
            session.translate(
                trimmed,
                action: selectedAction,
                intent: intent,
                providerProfileID: selectedProviderProfileID,
                sourceLanguage: selectedAction.usesTargetLanguage ? sourceLanguage : nil,
                origin: .input
            )
        }
    }

    func submitOrResend() {
        guard !session.isStreaming else { return }
        if let phase = session.phase,
           !presentation.isDraftDirty,
           PanelPresentation.canResend(phase: phase) {
            performInPlace { session.resend() }
            return
        }
        submit()
    }

    func stopStreaming() { session.cancel() }

    func clearDraft() {
        speech.stop()
        resetSessionState(resetActionAndSource: false)
        inlineMessage = nil
        focusGeneration += 1
        scheduleFrameSettle()
    }

    func selectAction(_ action: HintAction) {
        guard !session.isStreaming else { return }
        selectedAction = action
        if !action.usesTargetLanguage { sourceLanguage = nil }
        guard session.phase != nil else { scheduleFrameSettle(); return }
        let intent = resolvedIntent(for: action, targetMode: targetMode)
        applyOrSubmit { session.resend(intent: intent, action: action) }
    }

    func selectTargetMode(_ mode: TranslationTargetMode) {
        guard !session.isStreaming else { return }
        targetMode = mode
        guard session.phase != nil, selectedAction.usesTargetLanguage else { return }
        let intent = resolvedIntent(for: selectedAction, targetMode: mode)
        applyOrSubmit { session.resend(intent: intent) }
    }

    func selectSourceLanguage(_ language: SourceLanguage?) {
        guard !session.isStreaming else { return }
        sourceLanguage = language
        guard session.phase != nil, selectedAction.usesTargetLanguage else { return }
        let sourceIntent: SourceLanguageIntent = language.map(SourceLanguageIntent.corrected) ?? .automatic
        applyOrSubmit { session.resend(sourceIntent: sourceIntent) }
    }

    func selectProvider(_ profileID: UUID) {
        guard !session.isStreaming else { return }
        selectedProviderProfileID = profileID
        guard session.phase != nil else { return }
        applyOrSubmit { session.resend(providerProfileID: profileID) }
    }

    func resend() {
        guard let phase = session.phase, PanelPresentation.canResend(phase: phase) else { return }
        applyOrSubmit { session.resend() }
    }

    func refineWithCloudLLM() {
        guard let phase = session.phase,
              PanelPresentation.canExecute(.refineWithCloudLLM, phase: phase, hasConfiguredCloudProvider: hasConfiguredCloudProvider)
        else { return }
        performInPlace { session.refineWithCloudLLM() }
    }

    func explainDictionaryInContext() {
        guard let phase = session.phase,
              PanelPresentation.canExecute(.explainDictionaryInContext, phase: phase, hasConfiguredCloudProvider: hasConfiguredCloudProvider)
        else { return }
        performInPlace { session.explainDictionaryInContext() }
    }

    func toggleSplitLayout() {
        splitPreference = presentation.layoutMode.isWideSplit ? .forcedCompact : .forcedSplit
        scheduleFrameSettle()
    }

    func focusAndSelectSource() {
        focusGeneration += 1
        selectAllGeneration += 1
    }

    func copyResult() {
        guard let phase = session.phase, PanelPresentation.canCopy(phase: phase) else { return }
        pasteboard.clearContents()
        pasteboard.setString(phase.copyableText, forType: .string)
        actionState.copy.flash()
    }

    func toggleFavorite() {
        guard let phase = session.phase else { return }
        actionState.favorite.toggle(phase: phase, in: favoriteStore)
    }

    func openFollowUp() {
        guard let phase = session.phase, PanelPresentation.canFollowUp(phase: phase) else { return }
        panel?.level = .normal
        let seed = FollowUpSeed(phase: phase)
        if let onOpenFollowUp { onOpenFollowUp(seed) } else { followUpWindow?.open(seed: seed) }
    }

    func openProviderSettings() {
        panel?.level = .normal
        configureService()
        NSApp.activate(ignoringOtherApps: true)
    }

    func handleEscapeAction() -> Bool {
        if session.isStreaming { stopStreaming() } else { dismiss() }
        return true
    }

    @discardableResult
    func handleKey(_ input: InputCapsuleKeyRouting.Input) -> Bool {
        switch InputCapsuleKeyRouting.action(for: input) {
        case .passThrough: return false
        case .stopStreaming: stopStreaming()
        case .dismiss: dismiss()
        case .submitOrResend: submitOrResend()
        case .focusAndSelectSource: focusAndSelectSource()
        case .copyResultIfUnselected: copyFromKeyboard()
        case .resend: resend()
        case .toggleFavorite: toggleFavorite()
        case .toggleSplit: toggleSplitLayout()
        case .refine:
            if let phase = session.phase,
               let intent = PanelPresentation.refineIntent(for: phase, hasConfiguredCloudProvider: hasConfiguredCloudProvider) {
                if intent == .refineWithCloudLLM { refineWithCloudLLM() }
                else if intent == .explainDictionaryInContext { explainDictionaryInContext() }
            }
        }
        return true
    }

    func reportMeasuredContentHeight(_ height: CGFloat) {
        guard height.isFinite, height > 0 else { return }
        let rounded = ceil(height)
        guard abs(rounded - measuredContentHeight) > 0.5 else { return }
        measuredContentHeight = rounded
        scheduleFrameSettle()
    }

    func scheduleFrameSettle() {
        guard panel?.isVisible == true, settleTask == nil else { return }
        settleTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.settleTask = nil
            self.applyTargetFrame()
        }
    }

    private func resolvedIntent(for action: HintAction, targetMode: TranslationTargetMode) -> TargetIntent {
        InputCapsulePresentation.resolveIntent(
            targetMode: targetMode, action: action, fallbackTarget: settings().targetLanguage
        )
    }

    private func applyOrSubmit(_ perform: () -> Void) {
        if presentation.isDraftDirty {
            if canSubmit { submit() }
            return
        }
        performInPlace(perform)
    }

    private func performInPlace(_ perform: () -> Void) {
        speech.stop()
        actionState.copy.clear()
        actionState.favorite.clear()
        englishDefinitionsExpanded = false
        perform()
        scheduleFrameSettle()
    }

    private func ensurePanel() -> FloatingCommandCapsulePanel {
        if let panel { return panel }
        let hosting = NSHostingController(
            rootView: InputTranslationView(controller: self, reduceMotionOverride: customReduceMotion?())
        )
        hosting.sizingOptions = []
        let capsule = FloatingCommandCapsulePanel.capsule(contentViewController: hosting)
        capsule.onKeyEvent = { [weak self] event in self?.handleKeyEvent(event) ?? false }
        capsule.onEscapeAction = { [weak self] in self?.handleEscapeAction() ?? false }
        self.panel = capsule
        return capsule
    }

    private func applyTargetFrame() {
        guard let panel, isVisible else { return }
        let current = panel.frame
        let visible = ScreenAnchor.visibleFrame(containing: NSPoint(x: current.midX, y: current.midY))
        let size = InputCapsuleLayout.targetSize(
            mode: presentation.layoutMode,
            measuredContentHeight: measuredContentHeight,
            visibleFrame: visible
        )
        let target = InputCapsuleLayout.targetFrame(size: size, previousFrame: current, visibleFrame: visible)
        let delta = max(
            abs(target.origin.x - current.origin.x),
            abs(target.origin.y - current.origin.y),
            abs(target.size.width - current.size.width),
            abs(target.size.height - current.size.height)
        )
        guard delta > 0.5 else { return }
        let widthChanged = abs(target.size.width - current.size.width) > 1
        if !reduceMotion && (widthChanged || !session.isStreaming) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DesignTokens.Motion.discreteHeightDuration
                context.timingFunction = DesignTokens.Motion.caTimingFunction
                context.allowsImplicitAnimation = true
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak panel] in
                MainActor.assumeIsolated { panel?.invalidateShadow() }
            }
        } else {
            panel.setFrame(target, display: true)
            panel.invalidateShadow()
        }
    }

    private func copyFromKeyboard() {
        let editorIsFirstResponder = (panel?.firstResponder as? NSTextView)?.isEditable == true
        if !editorIsFirstResponder,
           PanelKeyRouting.copySelectionIfPresent(from: selectionReader, to: pasteboard, copyState: actionState.copy) {
            return
        }
        copyResult()
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let textView = panel?.firstResponder as? NSTextView
        let isEditor = textView?.isEditable == true
        let phase = session.phase
        return handleKey(InputCapsuleKeyRouting.Input(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            character: PanelKeyRouting.asciiShortcutCharacter(from: event),
            isEditorFirstResponder: isEditor,
            editorHasSelection: isEditor && (textView?.selectedRange().length ?? 0) > 0,
            hasMarkedText: isEditor && (textView?.hasMarkedText() ?? false),
            isStreaming: session.isStreaming,
            hasResult: phase != nil,
            canCopyResult: phase.map(PanelPresentation.canCopy(phase:)) ?? false
        ))
    }

    private func installMonitorsIfNeeded() {
        if monitors.isEmpty {
            let keyDown = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let panel = self.panel,
                          event.window === panel, !event.modifierFlags.contains(.command) else { return false }
                    return self.handleKeyEvent(event)
                }
                return handled ? nil : event
            }
            monitors = [keyDown].compactMap { $0 }
        }
        if windowKeyObserver == nil {
            windowKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let becameKey = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel, let becameKey else { return }
                    if becameKey === panel {
                        panel.level = .floating
                    } else if becameKey.level == .normal {
                        panel.level = .normal
                    }
                }
            }
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let windowKeyObserver {
            NotificationCenter.default.removeObserver(windowKeyObserver)
            self.windowKeyObserver = nil
        }
    }
}
