import AppKit
import Foundation

@MainActor
final class HintBarCoordinator {
    static let minimumCharacters = 2
    static let maxPreDetectCharacters = 4_000
    static let standardConfirmDelay: TimeInterval = 0.3
    static let standardDismissGrace: TimeInterval = 0.3

    private let accessibility: any AccessibilityCapturePort
    private let capture: CaptureCoordinator
    private let hintBar: any HintBarPresenting
    private let preWarm: any ConnectionPreWarmPort
    private let speculator: (any TranslationSpeculating)?
    private let detectLanguage: (String) -> DetectedLanguage?
    private let settings: () -> LLMSettings
    private let isEnabled: () -> Bool
    private let currentMouseLocation: (() -> NSPoint)?
    private let confirmDelay: TimeInterval
    private let dismissGrace: TimeInterval

    private struct ReadyHint {
        let captured: CapturedText
        let selectionFrame: CGRect?
        let request: AccessibilityCaptureRequest
    }

    private enum VerificationMode { case tentativePreRead, immediate }

    private enum VerificationState {
        case idle
        case tentativeInFlight(token: IntentArbiter.Token, mouse: NSPoint)
        case tentativeReady(token: IntentArbiter.Token, mouse: NSPoint, hint: ReadyHint)
        case tentativeEmpty(token: IntentArbiter.Token)
        case confirmed(token: IntentArbiter.Token, mouse: NSPoint)
    }

    private var recognizer = SelectionGestureRecognizer()
    private var confirmTask: Task<Void, Never>?
    private var graceTask: Task<Void, Never>?
    private let arbiter: IntentArbiter
    private var verificationTask: Task<Void, Never>?
    private var verificationState: VerificationState = .idle
    private var isHandingOffToVerifiedPresent = false
    private var verified: CapturedText?
    private let monitor: MouseGestureMonitor

    init(
        accessibility: any AccessibilityCapturePort = AccessibilityCapturer(),
        capture: CaptureCoordinator,
        hintBar: any HintBarPresenting = HintBarController(),
        monitor: MouseGestureMonitor = MouseGestureMonitor(),
        arbiter: IntentArbiter = IntentArbiter(),
        preWarm: any ConnectionPreWarmPort,
        speculator: (any TranslationSpeculating)? = nil,
        detectLanguage: @escaping (String) -> DetectedLanguage? = LocalLanguageDetector.detect,
        settings: @escaping () -> LLMSettings = { LLMSettings() },
        isEnabled: @escaping () -> Bool = { true },
        currentMouseLocation: (() -> NSPoint)? = nil,
        confirmDelay: TimeInterval = HintBarCoordinator.standardConfirmDelay,
        dismissGrace: TimeInterval = HintBarCoordinator.standardDismissGrace
    ) {
        self.accessibility = accessibility
        self.capture = capture
        self.hintBar = hintBar
        self.monitor = monitor
        self.arbiter = arbiter
        self.preWarm = preWarm
        self.speculator = speculator
        self.detectLanguage = detectLanguage
        self.settings = settings
        self.isEnabled = isEnabled
        self.currentMouseLocation = currentMouseLocation
        self.confirmDelay = confirmDelay
        self.dismissGrace = dismissGrace
        arbiter.onInvalidateVerification = { [weak self] in self?.handleArbitratedInvalidation(for: $0) }
        monitor.onGestureDown = { [weak self] point, clickCount, shift in
            self?.globalMouseDown(at: point, clickCount: clickCount, shiftModified: shift)
        }
        monitor.onGestureUp = { [weak self] in self?.globalMouseUp(at: $0) }
        monitor.onLocalDown = { [weak self] in self?.localMouseDown(at: $0) }
        monitor.onMouseMoved = { [weak self] in self?.mouseMoved(to: $0) }
        monitor.onScroll = { [weak self] in self?.scrolled() }
        monitor.onDismissInteraction = { [weak self] in self?.disable() }
    }

    func start() { monitor.start() }

    func awaitSettled() async {
        await confirmTask?.value
        await verificationTask?.value
        await graceTask?.value
    }

    func globalMouseDown(at point: CGPoint, clickCount: Int, shiftModified: Bool) {
        hideBar()
        if isEnabled() { accessibility.prepareAccessibilityTree() }
        feed(.leftDown(at: point, clickCount: clickCount, shiftModified: shiftModified))
    }

    func globalMouseUp(at point: CGPoint) { feed(.leftUp(at: point)) }

    func localMouseDown(at point: CGPoint) {
        guard hintBar.isShown, let frame = hintBar.barFrame, !frame.contains(point) else { return }
        hideBar()
    }

    func mouseMoved(to point: CGPoint) {
        guard hintBar.isShown else { return }
        if let zone = hintBar.currentHotZone, !zone.contains(point) {
            reconcileGraceTimer()
        } else {
            cancelGraceTimer()
        }
    }

    func scrolled() { disable() }

    func perform(_ action: HintAction) {
        let reuse = verified
        let origin: PanelAppearOrigin = hintBar.barFrame.map(PanelAppearOrigin.anchorRect) ?? .standard
        if action != .translate { speculator?.cancelSpeculation() }
        hideBar(reason: reuse == nil ? .standard : .actionHandoff)
        guard let reuse else { return }
        isHandingOffToVerifiedPresent = true
        defer { isHandingOffToVerifiedPresent = false }
        capture.presentVerified(reuse, action: action, appearOrigin: origin)
    }

    func disable() {
        resetGestureAndVerification()
        hideBar()
    }

    private func handleArbitratedInvalidation(for intent: IntentArbiter.ArrivingIntent) {
        if intent == .verifiedPresent, isHandingOffToVerifiedPresent {
            resetGestureAndVerification()
            cancelGraceTimer()
            verified = nil
            return
        }
        disable()
    }

    private func resetGestureAndVerification() {
        recognizer.reset()
        cancelConfirmTimer()
        verificationTask?.cancel()
        verificationState = .idle
    }

    private func feed(_ event: MouseGestureEvent) {
        guard isEnabled() else {
            resetGestureAndVerification()
            return
        }
        switch recognizer.handle(event) {
        case .tentativeDoubleClick(let at):
            startVerification(mouse: NSPoint(x: at.x, y: at.y), mode: .tentativePreRead)
        case .confirmed(let gesture):
            if event == .confirmTimeout {
                confirmTentativeDoubleClick(fallbackMouse: anchor(of: gesture))
            } else {
                startVerification(mouse: anchor(of: gesture), mode: .immediate)
            }
        case nil:
            break
        }
        reconcileConfirmTimer()
    }

    private func startVerification(mouse: NSPoint, mode: VerificationMode) {
        guard isEnabled() else { return }
        arbiter.arbitrate(.verification)
        let token = arbiter.begin(.verification, nature: .discardable)
        verificationState = mode == .tentativePreRead
            ? .tentativeInFlight(token: token, mouse: mouse)
            : .confirmed(token: token, mouse: mouse)
        let request = accessibility.makeRequest(kind: .verification, isCurrent: { [weak self] in
            guard let self else { return false }
            return self.arbiter.isCurrent(token) && self.isEnabled()
        })
        verificationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.arbiter.settle(token) }
            guard let selection = await request.verify(preWarm: self.preWarm),
                  request.isCurrent else {
                self.markTentativeEmptyIfActive(token)
                return
            }
            let text = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= Self.minimumCharacters else {
                self.markTentativeEmptyIfActive(token)
                return
            }
            let hint = ReadyHint(
                captured: CapturedText(selection: selection, text: text, method: .accessibility),
                selectionFrame: selection.frame,
                request: request
            )
            switch self.verificationState {
            case .tentativeInFlight(let activeToken, let activeMouse) where activeToken == token:
                self.verificationState = .tentativeReady(token: token, mouse: activeMouse, hint: hint)
            case .confirmed(let activeToken, let activeMouse) where activeToken == token:
                self.verificationState = .idle
                self.presentHintBar(hint, mouse: activeMouse)
            default:
                return
            }
        }
    }

    private func markTentativeEmptyIfActive(_ token: IntentArbiter.Token) {
        if case .tentativeInFlight(let activeToken, _) = verificationState, activeToken == token {
            verificationState = .tentativeEmpty(token: token)
        }
    }

    private func confirmTentativeDoubleClick(fallbackMouse: NSPoint) {
        switch verificationState {
        case .tentativeReady(let token, let mouse, let hint):
            verificationState = .idle
            guard arbiter.isCurrent(token), hint.request.isCurrent else { return }
            presentHintBar(hint, mouse: mouse)
        case .tentativeInFlight(let token, let mouse):
            guard arbiter.isCurrent(token) else { verificationState = .idle; return }
            verificationState = .confirmed(token: token, mouse: mouse)
        case .tentativeEmpty:
            verificationState = .idle
        case .idle, .confirmed:
            startVerification(mouse: fallbackMouse, mode: .immediate)
        }
    }

    private func presentHintBar(_ hint: ReadyHint, mouse: NSPoint) {
        verified = hint.captured
        if hint.captured.text.count <= Self.maxPreDetectCharacters {
            _ = detectLanguage(hint.captured.text)
        }
        speculator?.beginSpeculation(for: hint.captured, settings: settings())
        monitor.startAmbient()
        hintBar.show(
            selectionFrame: hint.selectionFrame,
            mouse: mouse,
            customActions: settings().customActions
        ) { [weak self] in self?.perform($0) }
        if let liveMouse = currentMouseLocation?() ?? (monitor.isStarted ? NSEvent.mouseLocation : nil),
           let zone = hintBar.currentHotZone,
           !zone.contains(liveMouse) {
            reconcileGraceTimer()
        }
    }

    private func anchor(of gesture: SelectionGesture) -> NSPoint {
        switch gesture {
        case .dragSelect(_, let to): NSPoint(x: to.x, y: to.y)
        case .click(_, let at): NSPoint(x: at.x, y: at.y)
        }
    }

    private func reconcileConfirmTimer() {
        cancelConfirmTimer()
        guard recognizer.awaitsConfirmTimeout else { return }
        let delay = confirmDelay
        confirmTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.feed(.confirmTimeout)
        }
    }

    private func cancelConfirmTimer() {
        confirmTask?.cancel()
        confirmTask = nil
    }

    private func reconcileGraceTimer() {
        guard graceTask == nil else { return }
        let grace = dismissGrace
        graceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(grace))
            guard !Task.isCancelled else { return }
            self?.hideBar()
        }
    }

    private func cancelGraceTimer() {
        graceTask?.cancel()
        graceTask = nil
    }

    private func hideBar(reason: HintBarDismissReason = .standard) {
        cancelGraceTimer()
        verificationTask?.cancel()
        verificationState = .idle
        arbiter.invalidate(.verification)
        verified = nil
        if reason == .standard { speculator?.cancelSpeculation() }
        monitor.stopAmbient()
        hintBar.dismiss(reason: reason)
    }
}
