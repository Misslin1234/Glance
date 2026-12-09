import Foundation

@MainActor
protocol AccessibilityCapturePort {
    func makeRequest(kind: AXWorkKind, isCurrent: @escaping @MainActor () -> Bool) -> AccessibilityCaptureRequest
    func prepareAccessibilityTree()
}

@MainActor
protocol ForcedCapturePort {
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome
}

@MainActor
final class CaptureCoordinator {
    private let accessibility: any AccessibilityCapturePort
    private let forced: any ForcedCapturePort
    private let present: (CaptureOutcome, HintAction, PanelAppearOrigin) -> Void
    private let isEnabled: () -> Bool
    private let arbiter: IntentArbiter
    private let preWarm: (any ConnectionPreWarmPort)?
    var captureTask: Task<Void, Never>?

    var isCapturing: Bool { arbiter.isOccupied(.hotkeyCapture) }

    init(
        accessibility: any AccessibilityCapturePort,
        forced: any ForcedCapturePort,
        arbiter: IntentArbiter = IntentArbiter(),
        preWarm: (any ConnectionPreWarmPort)? = nil,
        isEnabled: @escaping () -> Bool = { true },
        present: @escaping (CaptureOutcome, HintAction, PanelAppearOrigin) -> Void
    ) {
        self.accessibility = accessibility
        self.forced = forced
        self.arbiter = arbiter
        self.preWarm = preWarm
        self.isEnabled = isEnabled
        self.present = present
    }

    func presentVerified(
        _ verified: CapturedText,
        action: HintAction = .translate,
        appearOrigin: PanelAppearOrigin = .standard
    ) {
        guard isEnabled() else { return }
        arbiter.arbitrate(.verifiedPresent)
        present(.captured(verified), action, appearOrigin)
    }

    func capture(action: HintAction = .translate) {
        guard isEnabled() else { return }
        guard arbiter.arbitrate(.hotkeyCapture) else { return }
        preWarm?.preWarm()
        let token = arbiter.begin(.hotkeyCapture, nature: .mustComplete)
        let request = accessibility.makeRequest(kind: .hotkey, isCurrent: { [arbiter, isEnabled] in
            arbiter.isCurrent(token) && isEnabled()
        })
        captureTask = Task {
            guard request.isCurrent else {
                arbiter.settle(token)
                return
            }
            let outcome = await runCapture(request: request)
            arbiter.settle(token)
            guard request.isCurrent else { return }
            present(outcome, action, .standard)
        }
    }

    func runCapture(request: AccessibilityCaptureRequest? = nil) async -> CaptureOutcome {
        let request = request ?? accessibility.makeRequest(kind: .hotkey, isCurrent: { true })
        let eligibilityVerified: Bool
        switch await request.read() {
        case .selected(let selection):
            return Self.outcome(forCaptured: selection, method: .accessibility)
        case .denied(let denial):
            return Self.outcome(forDenial: denial)
        case .missing(let verified):
            eligibilityVerified = verified
        }
        let expectedSource = request.source
        let result = await request.performIfEligible(eligibilityAlreadyVerified: eligibilityVerified) {
            await forced.captureSelectedText(expectedSource: expectedSource)
        }
        switch result {
        case .denied(let denial):
            return Self.outcome(forDenial: denial)
        case .performed(let forcedOutcome):
            return Self.outcome(forForced: forcedOutcome)
        }
    }

    private static func outcome(forForced forcedOutcome: ForcedCaptureOutcome) -> CaptureOutcome {
        switch forcedOutcome.conclusion {
        case .clipboardBusy:
            .skipped(.clipboardBusy)
        case .clipboardProtected:
            .skipped(.clipboardProtected)
        case .concealed:
            .skipped(.concealedContent)
        case .excludedApp:
            .skipped(.excludedApp)
        case .text(let text):
            outcome(
                forCaptured: CapturedSelection(
                    text: text, frame: nil,
                    sourcePID: forcedOutcome.sourcePID,
                    sourceIdentity: forcedOutcome.sourceIdentity
                ),
                method: .forced
            )
        case .clipboardConflict:
            .skipped(.clipboardConflict)
        case .sourceChanged:
            .skipped(.captureUnavailable)
        case .noText:
            .skipped(.noSelection)
        }
    }

    private static func outcome(forDenial denial: ReadEligibility.Denial) -> CaptureOutcome {
        switch denial {
        case .untrusted: .failed(.accessibilityPermission)
        case .secureInput: .skipped(.secureInput)
        case .passwordField: .skipped(.passwordField)
        case .excludedApp: .skipped(.excludedApp)
        case .unavailable: .skipped(.captureUnavailable)
        }
    }

    private static func outcome(forCaptured selection: CapturedSelection, method: CaptureMethod) -> CaptureOutcome {
        guard let captured = CapturedText(normalizing: selection, method: method) else {
            return .skipped(.noSelection)
        }
        return .captured(captured)
    }
}
