import AppKit
import SwiftUI

@MainActor
final class TranslationPanelController {
    private var panel: NonActivatingPanel?
    private var contentContainer: PanelContentContainer<TranslationPanelView>?
    private let makeSession: () -> TranslationSession
    private var session: TranslationSession?
    private var monitors: [Any] = []
    private var sizing: PanelSizingModule?
    private var actionState: PanelActionState?
    private(set) var execution: PanelExecutionModule?
    private let selectionReader: any PanelSelectionReading
    private let pasteboard: NSPasteboard
    private let settings: () -> LLMSettings
    private let providerProfiles: () -> [ProviderProfile]
    private let replacement: PanelReplacementModule
    private let favoriteStore: FavoriteStore?
    private let readingTextSize: () -> ReadingTextSize
    private let followUpWindow: FollowUpWindowController?
    private let configureService: () -> Void
    private let customReduceMotion: (() -> Bool)?
    private let speech = PanelSpeechController()
    private let frameGestures = PanelFrameGestureHandler()
    private var settlePendingFor: PanelSizingModule?
    var onWillPresent: () -> Void = {}

    private var hasConfiguredCloudProvider: Bool {
        if !providerProfiles().isEmpty { return true }
        let snapshot = settings()
        return session?.engine.cloud.isServiceConfigured(snapshot) ?? snapshot.hasUsableService
    }

    private var environment: PanelViewEnvironment {
        PanelViewEnvironment(
            customActions: { [settings] in settings().customActions },
            providerProfiles: providerProfiles,
            hasUsableCloudService: { [weak self] in self?.hasConfiguredCloudProvider },
            readingTextSize: readingTextSize,
            isFavoriteSaved: { [weak favoriteStore] id in favoriteStore?.contains(id) ?? false }
        )
    }

    init(
        selectionReader: any PanelSelectionReading = ResponderChainSelectionReader(),
        pasteboard: NSPasteboard = .general,
        settings: @escaping () -> LLMSettings = { LLMSettings() },
        makeSession: (() -> TranslationSession)? = nil,
        providerProfiles: @escaping () -> [ProviderProfile] = { [] },
        replacer: TextReplacer = TextReplacer(),
        loanAccess: ClipboardLoanAccess = .shared,
        replacementModule: PanelReplacementModule? = nil,
        favoriteStore: FavoriteStore? = nil,
        readingTextSize: @escaping () -> ReadingTextSize = { .standard },
        followUpWindow: FollowUpWindowController? = nil,
        configureService: @escaping () -> Void = {},
        reduceMotion: (() -> Bool)? = nil
    ) {
        self.selectionReader = selectionReader
        self.pasteboard = pasteboard
        self.settings = settings
        self.makeSession = makeSession ?? {
            TranslationSession(service: TranslationService(), settings: settings, cache: .shared)
        }
        self.providerProfiles = providerProfiles
        replacement = replacementModule ?? PanelReplacementModule(access: loanAccess) { captured, translation in
            await replacer.replace(captured, with: translation)
        }
        self.favoriteStore = favoriteStore
        self.readingTextSize = readingTextSize
        self.followUpWindow = followUpWindow
        self.configureService = configureService
        self.customReduceMotion = reduceMotion
    }

    isolated deinit {
        removeMonitors()
        tearDownActiveState()
        if let panel {
            contentContainer?.clearContent()
            panel.contentViewController = nil
            panel.contentView = nil
            panel.close()
        }
    }

    func show(captured: CapturedText, action: HintAction, appearOrigin: PanelAppearOrigin = .standard) {
        show(entry: .text(captured, action: action), appearOrigin: appearOrigin)
    }

    func show(image: CapturedImage, selectionFrame: CGRect?) {
        show(entry: .image(image, selectionFrame: selectionFrame))
    }

    private func show(entry: PanelEntry, appearOrigin: PanelAppearOrigin = .standard) {
        onWillPresent()
        let preservedPin = isPinned
        let placement = entry.replacementPlacement(pinnedFrame: preservedPin ? panelFrame : nil)

        if let panel, let container = contentContainer {
            replacePanel(
                panel,
                container: container,
                entry: entry,
                preservedPin: preservedPin,
                placement: placement,
                appearOrigin: appearOrigin
            )
            return
        }
        if panel != nil { dismiss() }

        let hostingView = installFreshHostingView(for: entry, isPinned: preservedPin)
        present(
            hostingView: hostingView,
            initialHeight: PanelSizing.estimatedInitialHeight(for: entry),
            placement: placement,
            isPinned: preservedPin,
            activatesKey: entry.activatesKeyOnAppear || NSWorkspace.shared.isVoiceOverEnabled,
            appearOrigin: appearOrigin
        )
    }

    static func appearTransformParameters(
        origin: PanelAppearOrigin,
        panelFrame: CGRect,
        maxOffset: CGFloat = DesignTokens.Motion.panelHandoffMaxOffset
    ) -> (offset: CGVector, scale: CGFloat) {
        guard case .anchorRect(let rect) = origin, !rect.isNull, !rect.isEmpty else {
            return (CGVector(dx: 0, dy: -DesignTokens.Motion.panelRise), DesignTokens.Motion.panelAppearScale)
        }
        let limit = max(maxOffset, 0)
        return (
            CGVector(
                dx: min(max(rect.midX - panelFrame.midX, -limit), limit),
                dy: min(max(rect.midY - panelFrame.midY, -limit), limit)
            ),
            DesignTokens.Motion.panelHandoffScale
        )
    }

    static func replacementTransition(
        relocated: Bool,
        reduceMotion: Bool,
        appearOrigin: PanelAppearOrigin = .standard,
        panelFrame: CGRect = .zero
    ) -> PanelContentTransition {
        guard !reduceMotion else { return .none }
        guard relocated else { return .crossfade(duration: DesignTokens.Motion.panelReplaceDuration) }
        let params = appearTransformParameters(origin: appearOrigin, panelFrame: panelFrame)
        return .reveal(
            duration: DesignTokens.Motion.panelReplaceDuration,
            offset: params.offset,
            scale: DesignTokens.Motion.panelHandoffScale
        )
    }

    private func replacePanel(
        _ panel: NonActivatingPanel,
        container: PanelContentContainer<TranslationPanelView>,
        entry: PanelEntry,
        preservedPin: Bool,
        placement: TranslationPanelGeometry.Placement,
        appearOrigin: PanelAppearOrigin
    ) {
        let previousFrame = panel.frame
        let clampedWidth = preservedPin
            ? min(max(previousFrame.width, PanelSizing.minWidth), PanelSizing.maxWidth)
            : TranslationPanelView.contentWidth
        let clampedHeight = min(max(previousFrame.height, PanelSizing.minHeight), PanelSizing.defaultMaxHeight)
        let nextSize = NSSize(width: clampedWidth, height: clampedHeight)
        let nextOrigin = TranslationPanelGeometry.origin(
            placement: placement, mouse: NSEvent.mouseLocation, panelSize: nextSize
        )
        let nextFrame = NSRect(origin: nextOrigin, size: nextSize)
        let relocated = abs(nextFrame.minX - previousFrame.minX) > 1
            || abs(nextFrame.maxY - previousFrame.maxY) > 1
        let transition = Self.replacementTransition(
            relocated: relocated,
            reduceMotion: reduceMotion,
            appearOrigin: appearOrigin,
            panelFrame: nextFrame
        )

        container.replaceContentView(transition: transition) {
            tearDownActiveState()
            let hostingView = installFreshHostingView(for: entry, isPinned: preservedPin)
            panel.level = preservedPin ? .floating : .normal
            FloatingPanelMotion.cancelAnimations(on: panel)
            panel.setFrame(nextFrame, display: false)
            return hostingView
        }
        if previousFrame.size != nextFrame.size { panel.invalidateShadow() }
        let shouldActivateKey = entry.activatesKeyOnAppear || NSWorkspace.shared.isVoiceOverEnabled
        panel.allowsKeyStatus = shouldActivateKey
        if !shouldActivateKey, panel.isKeyWindow {
            panel.orderOut(nil)
        }
        panel.orderFrontRegardless()
        if shouldActivateKey { panel.makeKey() }
        if monitors.isEmpty { installMonitors() }
    }

    private func installFreshHostingView(
        for entry: PanelEntry,
        isPinned: Bool
    ) -> NSHostingView<TranslationPanelView> {
        let session = makeSession()
        entry.start(session: session)
        self.session = session

        let replacementState = replacement.makeState(entry: entry)
        let actionState = PanelActionState(replacement: replacementState)
        actionState.isPinned = isPinned
        self.actionState = actionState

        let execution = PanelExecutionModule(
            session: session, replacement: replacement,
            replacementState: replacementState,
            hasConfiguredCloudProvider: { [weak self] in self?.hasConfiguredCloudProvider ?? false },
            stopSpeech: { [speech] in speech.stop() },
            openFollowUp: { [weak followUpWindow] seed in followUpWindow?.open(seed: seed) }
        )
        self.execution = execution

        let sizing = PanelSizingModule()
        sizing.onInvalidate = { [weak self, weak sizing] in
            guard let self, let sizing else { return }
            self.scheduleSettle(for: sizing)
        }
        self.sizing = sizing
        frameGestures.reset()

        let rootView = TranslationPanelView(
            session: session,
            actionState: actionState,
            speech: speech,
            execution: execution,
            sizing: sizing,
            environment: environment,
            actions: PanelViewActions(
                onClose: { [weak self] in self?.dismiss() },
                onTogglePin: { [weak self] in self?.togglePin() },
                onSelectSizePreset: { [weak self] preset in self?.applySizePreset(preset) },
                onCopy: { [weak self] text in self?.copy(text) },
                onCopyOriginal: { [weak self] text in self?.copyOriginal(text) },
                onFavorite: { [weak self] phase in self?.toggleFavorite(phase) },
                onConfigureService: { [weak self] in self?.configureService() }
            ),
            reduceMotionOverride: customReduceMotion?()
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        return hostingView
    }

    private func present(
        hostingView: NSHostingView<TranslationPanelView>,
        initialHeight: CGFloat,
        placement: TranslationPanelGeometry.Placement,
        isPinned: Bool,
        activatesKey: Bool,
        appearOrigin: PanelAppearOrigin
    ) {
        let container = PanelContentContainer(contentView: hostingView)
        let panel = NonActivatingPanel.floating(contentViewController: container)
        panel.isMovable = true
        panel.isMovableByWindowBackground = false
        panel.level = isPinned ? .floating : .normal
        panel.acceptsMouseMovedEvents = true
        panel.setContentSize(NSSize(width: TranslationPanelView.contentWidth, height: initialHeight))
        panel.setFrameOrigin(
            TranslationPanelGeometry.origin(
                placement: placement, mouse: NSEvent.mouseLocation, panelSize: panel.frame.size
            )
        )
        let params = Self.appearTransformParameters(origin: appearOrigin, panelFrame: panel.frame)
        FloatingPanelMotion.appear(
            panel,
            offset: params.offset,
            scale: params.scale,
            duration: DesignTokens.Motion.panelAppearDuration,
            reduceMotion: reduceMotion,
            makeKey: activatesKey
        )

        self.panel = panel
        self.contentContainer = container
        installMonitors()
    }

    private func tearDownActiveState() {
        endFrameGesture()
        execution?.invalidate()
        execution = nil
        speech.stop()
        session?.stop()
        session = nil
        actionState = nil
        sizing?.onInvalidate = nil
        sizing = nil
        settlePendingFor = nil
    }

    func dismissForCompetingIntent() {
        onWillPresent()
        dismiss()
    }

    func dismiss() {
        tearDownActiveState()
        removeMonitors()
        let container = contentContainer
        contentContainer = nil
        guard let panel else { return }
        self.panel = nil
        panel.allowsKeyStatus = false
        panel.ignoresMouseEvents = true
        FloatingPanelMotion.fadeOutAndClose(
            panel,
            duration: DesignTokens.Motion.panelDismissDuration,
            reduceMotion: reduceMotion
        ) {
            container?.clearContent()
            panel.contentViewController = nil
            panel.contentView = nil
        }
    }

    private var reduceMotion: Bool {
        customReduceMotion?() ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    var panelFrame: CGRect? { panel?.frame }
    var sizingModuleForTesting: PanelSizingModule? { sizing }
    var panelWindowNumber: Int? { panel?.windowNumber }
    var isPinned: Bool { actionState?.isPinned ?? false }

    var panelIsKeyWindow: Bool {
        guard let panel else { return false }
        return panel.allowsKeyStatus && panel.isKeyWindow
    }

    func togglePin() {
        guard let actionState, let panel else { return }
        actionState.isPinned.toggle()
        panel.level = actionState.isPinned ? .floating : .normal
    }

    static func screenPoint(for event: NSEvent) -> NSPoint {
        event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    @discardableResult
    func beginFrameGestureIfHit(at location: NSPoint) -> Bool {
        guard let panel else { return false }
        return frameGestures.beginIfHit(at: location, panel: panel, sizing: sizing)
    }

    func moveWindowWithFrameGesture(at location: NSPoint) {
        guard let panel else { return }
        frameGestures.move(at: location, panel: panel, sizing: sizing)
    }

    func endFrameGesture() {
        if frameGestures.end(panel: panel, sizing: sizing) == .restoredAutoGrowth, let sizing {
            scheduleSettle(for: sizing)
        }
    }

    func applyUserResize(to height: CGFloat) {
        guard let panel, let sizing else { return }
        frameGestures.applyUserResize(to: height, panel: panel, sizing: sizing)
    }

    func applyUserResize(toWidth width: CGFloat) {
        guard let panel else { return }
        frameGestures.applyUserResize(toWidth: width, panel: panel)
    }

    func applySizePreset(_ preset: PanelSizePreset) {
        endFrameGesture()
        guard let panel, let sizing else { return }
        frameGestures.applySizePreset(preset, panel: panel, sizing: sizing)
    }

    private func scheduleSettle(for module: PanelSizingModule) {
        guard settlePendingFor !== module else { return }
        settlePendingFor = module
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.settlePendingFor === module else { return }
            self.settlePendingFor = nil
            self.applyTargetFrame()
        }
    }

    private func applyTargetFrame() {
        guard let panel, let sizing else { return }
        let visible = ScreenAnchor.visibleFrame(containing: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        let safe = ScreenAnchor.insetVisibleFrame(from: visible)
        if let target = sizing.targetFrame(current: panel.frame, visibleMinY: safe.minY) {
            panel.setFrame(target, display: true)
        }
    }

    func handleKey(_ key: PanelKeyRouting.Key) -> Bool {
        switch PanelKeyRouting.action(for: key, panelIsKey: panelIsKeyWindow) {
        case .passThrough: return false
        case .close: dismiss()
        case .copy: copyFromKeyboard()
        case .retry: execution?.execute(.resend)
        case .pin: togglePin()
        case .favorite:
            if let phase = session?.phase, FavoriteEligibility.allows(phase: phase) {
                toggleFavorite(phase)
            }
        case .refine:
            if let phase = session?.phase,
               let intent = PanelPresentation.refineIntent(for: phase, hasConfiguredCloudProvider: hasConfiguredCloudProvider) {
                execution?.execute(intent)
            }
        }
        return true
    }

    func copyFromKeyboard() {
        if PanelKeyRouting.copySelectionIfPresent(from: selectionReader, to: pasteboard, copyState: actionState?.copy) {
            return
        }
        guard let phase = session?.phase, PanelPresentation.canCopy(phase: phase) else { return }
        copy(phase.copyableText)
    }

    private func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        actionState?.copy.flash()
    }

    private func copyOriginal(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        actionState?.originalCopy.flash()
    }

    func replaceOriginal() {
        execution?.execute(.replaceOriginal)
    }

    private func toggleFavorite(_ phase: TranslationSession.Phase) {
        actionState?.favorite.toggle(phase: phase, in: favoriteStore)
    }

    private func installMonitors() {
        let keyDown = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let key = PanelKeyRouting.key(from: event)
            let handled = MainActor.assumeIsolated { self?.handleKey(key) ?? false }
            return handled ? nil : event
        }
        let localMouse = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.panel else { return false }
                let point = Self.screenPoint(for: event)
                self.handleLocalMouseDown(at: point)
                return event.type == .leftMouseDown && self.beginFrameGestureIfHit(at: point)
            }
            return consumed ? nil : event
        }
        let dragged = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            MainActor.assumeIsolated { self?.moveWindowWithFrameGesture(at: Self.screenPoint(for: event)) }
            return event
        }
        let up = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            MainActor.assumeIsolated { self?.endFrameGesture() }
            return event
        }
        monitors = [keyDown, localMouse, dragged, up].compactMap { $0 }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    func handleLocalMouseDown(at location: NSPoint) {
        guard let panel, NSMouseInRect(location, panel.frame, false) else { return }
        panel.allowsKeyStatus = true
        panel.makeKey()
    }
}
