import Foundation

@MainActor
final class AccessibilityCaptureRequest {
    static let selectionRetryDelays: [Duration] = [.milliseconds(40), .milliseconds(50), .milliseconds(60)]

    @MainActor
    struct Context {
        let source: ProcessIdentity?
        let currentSource: () -> ProcessIdentity?
        let intentIsCurrent: () -> Bool

        var isCurrent: Bool {
            !Task.isCancelled && intentIsCurrent() && source != nil && currentSource() == source
        }
    }

    enum SelectionResult: Sendable {
        case selected(CapturedSelection)
        case missing(eligibilityVerified: Bool)
        case denied(ReadEligibility.Denial)
    }

    enum OperationResult<Value: Sendable>: Sendable {
        case performed(Value)
        case denied(ReadEligibility.Denial)
    }

    private let context: Context
    private let isTrusted: (Bool) -> Bool
    private let isSecureInput: () -> Bool
    private let checkEligibility: (Bool) async -> ReadEligibility
    private let fetchSelection: (Int) async -> SelectionResult

    init(
        context: Context,
        isTrusted: @escaping (Bool) -> Bool,
        isSecureInput: @escaping () -> Bool,
        checkEligibility: @escaping (Bool) async -> ReadEligibility,
        fetchSelection: @escaping (Int) async -> SelectionResult
    ) {
        self.context = context
        self.isTrusted = isTrusted
        self.isSecureInput = isSecureInput
        self.checkEligibility = checkEligibility
        self.fetchSelection = fetchSelection
    }

    var source: ProcessIdentity? { context.source }
    var isCurrent: Bool { context.isCurrent }

    func verify(preWarm: any ConnectionPreWarmPort) async -> CapturedSelection? {
        guard await eligibility(promptIfNeeded: false) == .eligible, immediateDenial() == nil else { return nil }
        for attempt in 1...(Self.selectionRetryDelays.count + 1) {
            if attempt > 1 {
                do { try await Task.sleep(for: Self.selectionRetryDelays[attempt - 2]) }
                catch { return nil }
                guard await eligibility(promptIfNeeded: false) == .eligible else { return nil }
            }
            guard immediateDenial() == nil else { return nil }
            switch await fetchSelection(attempt) {
            case .selected(let selection):
                guard immediateDenial() == nil else { return nil }
                if !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    preWarm.preWarm()
                }
                return selection
            case .denied:
                return nil
            case .missing:
                guard immediateDenial() == nil else { return nil }
            }
        }
        return nil
    }

    func read() async -> SelectionResult {
        if case .denied(let denial) = await eligibility(promptIfNeeded: true) { return .denied(denial) }
        if let denial = immediateDenial() { return .denied(denial) }
        let outcome = await fetchSelection(1)
        if let denial = immediateDenial() { return .denied(denial) }
        return outcome
    }

    func performIfEligible<Value: Sendable>(
        eligibilityAlreadyVerified: Bool = false,
        _ operation: @MainActor () async -> Value
    ) async -> OperationResult<Value> {
        if !eligibilityAlreadyVerified {
            if case .denied(let denial) = await eligibility(promptIfNeeded: true) { return .denied(denial) }
        }
        if let denial = immediateDenial() { return .denied(denial) }
        return .performed(await operation())
    }

    private func eligibility(promptIfNeeded: Bool) async -> ReadEligibility {
        guard isCurrent else { return .denied(.unavailable) }
        let result = await checkEligibility(promptIfNeeded)
        guard isCurrent else { return .denied(.unavailable) }
        return result
    }

    private func immediateDenial() -> ReadEligibility.Denial? {
        guard isCurrent else { return .unavailable }
        guard isTrusted(false) else { return .untrusted }
        guard !isSecureInput() else { return .secureInput }
        return nil
    }
}
