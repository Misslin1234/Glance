import AppKit
import Foundation

@MainActor
final class ForcedCapturer: ForcedCapturePort {
    struct Config: Sendable {
        var pollInterval: TimeInterval = ClipboardBudget.pollInterval
        var maxPollCount: Int = ClipboardBudget.capturePollCount
        static let standard = Config()
    }

    struct TargetProcess: Equatable, Sendable {
        let pid: pid_t
        let identity: ProcessIdentity?
        var bundleID: String? = nil

        @MainActor static func current() -> Self? {
            guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
            let identity = ProcessIdentity.resolve(pid: app.processIdentifier, launchDate: app.launchDate)
            return Self(pid: app.processIdentifier, identity: identity, bundleID: app.bundleIdentifier)
        }
    }

    private let config: Config
    private let pasteboard: NSPasteboard
    private let frontmostProcess: () -> TargetProcess?
    private let copySelection: (pid_t) -> Bool
    private let loanAccess: ClipboardLoanAccess
    private let excludedBundleIDs: () -> [String]
    private let sleep: (TimeInterval) async throws -> Void

    init(
        config: Config = .standard,
        pasteboard: NSPasteboard = .general,
        loanAccess: ClipboardLoanAccess = .shared,
        excludedBundleIDs: @escaping () -> [String] = { [] },
        frontmostProcess: @escaping () -> TargetProcess? = { TargetProcess.current() },
        sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        copySelection: @escaping (pid_t) -> Bool = { CommandKeyTap.postC(pid: $0) }
    ) {
        self.config = config
        self.pasteboard = pasteboard
        self.loanAccess = loanAccess
        self.excludedBundleIDs = excludedBundleIDs
        self.frontmostProcess = frontmostProcess
        self.sleep = sleep
        self.copySelection = copySelection
    }

    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome {
        guard let ticket = loanAccess.acquire(.forcedCapture) else {
            return ForcedCaptureOutcome(conclusion: .clipboardBusy)
        }
        defer { loanAccess.release(ticket) }
        guard let target = frontmostProcess() else {
            return ForcedCaptureOutcome(conclusion: .noText)
        }
        if CapturePrivacyPolicy.isExcluded(bundleID: target.bundleID, customExcluded: excludedBundleIDs()) {
            return ForcedCaptureOutcome(conclusion: .excludedApp)
        }
        if let expectedSource, target.identity != expectedSource {
            return ForcedCaptureOutcome(conclusion: .sourceChanged)
        }
        var loan = ClipboardLoan(pasteboard: pasteboard)
        defer { loan.restoreUnlessKept() }
        guard loan.isSnapshotComplete else {
            return ForcedCaptureOutcome(conclusion: .clipboardProtected)
        }

        let vault = ClipboardVault(pasteboard: pasteboard)
        let poller = ClipboardPoller(
            baseline: pasteboard.changeCount,
            interval: config.pollInterval,
            maxPollCount: config.maxPollCount,
            changeCount: { [pasteboard] in pasteboard.changeCount },
            readString: { [pasteboard] in pasteboard.string(forType: .string) },
            isConcealed: { vault.hasConcealedContent() },
            sleep: sleep
        )
        if let expectedSource, frontmostProcess()?.identity != expectedSource {
            return ForcedCaptureOutcome(conclusion: .sourceChanged)
        }
        guard copySelection(target.pid) else {
            return ForcedCaptureOutcome(conclusion: .noText)
        }
        let conclusion = await poller.poll()
        if case .clipboardConflict = conclusion {
            loan.keepBorrowedContents()
        }
        return ForcedCaptureOutcome(
            conclusion: conclusion,
            sourcePID: target.pid,
            sourceIdentity: target.identity
        )
    }
}
