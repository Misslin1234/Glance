import AppKit
import ApplicationServices
import Foundation
import Observation

enum TCCResetOutcome: Equatable, Sendable {
    case success(String)
    case failure(String)
}

@MainActor
@Observable
final class PermissionCoordinator {
    static let standardPollInterval: TimeInterval = 1
    static let accessibilityChangedNotification = Notification.Name("com.apple.accessibility.api")
    static let accessibilityNotificationDebounce: Duration = .milliseconds(150)

    private let isTrustedNow: () -> Bool
    private let openSettingsAction: () -> Void
    private let requestAccessibilityPrompt: () -> Void
    private let runResetCommand: () async -> TCCResetOutcome
    private let runScreenRecordingResetCommand: () async -> TCCResetOutcome
    private let isScreenRecordingTrustedNow: () -> Bool
    private let openScreenRecordingSettingsAction: () -> Void
    private let requestScreenRecordingPrompt: () -> Void
    private let relaunchAction: () -> Void
    private let pollInterval: TimeInterval
    private let accessibilityPollLimit: Int
    private let screenRecordingPollLimit: Int

    private(set) var isTrusted: Bool
    private(set) var isScreenRecordingTrusted: Bool
    private(set) var lastResetResult: TCCResetOutcome?
    private(set) var lastScreenRecordingResetResult: TCCResetOutcome?

    private var remainingAccessibilityPolls = 0
    private var remainingScreenRecordingPolls = 0
    private var activeSurfaceCount = 0
    private var pollTask: Task<Void, Never>?
    private var notificationDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var accessibilityObserver: NSObjectProtocol?

    isolated deinit {
        pollTask?.cancel()
        notificationDebounceTask?.cancel()
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
    }

    init(
        isTrustedNow: @escaping () -> Bool = { AXIsProcessTrusted() },
        openSettingsAction: @escaping () -> Void = { PermissionCoordinator.openPrivacyPane("Privacy_Accessibility") },
        requestAccessibilityPrompt: @escaping () -> Void = { PermissionCoordinator.requestAccessibilityTrustPrompt() },
        runResetCommand: @escaping () async -> TCCResetOutcome = { await PermissionCoordinator.resetTCC(service: "Accessibility") },
        runScreenRecordingResetCommand: @escaping () async -> TCCResetOutcome = { await PermissionCoordinator.resetTCC(service: "ScreenCapture") },
        isScreenRecordingTrustedNow: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
        openScreenRecordingSettingsAction: @escaping () -> Void = { PermissionCoordinator.openPrivacyPane("Privacy_ScreenCapture") },
        requestScreenRecordingPrompt: @escaping () -> Void = { PermissionCoordinator.requestScreenRecordingTrustPrompt() },
        relaunchAction: @escaping () -> Void = { PermissionCoordinator.relaunchCurrentApp() },
        pollInterval: TimeInterval = PermissionCoordinator.standardPollInterval,
        accessibilityPollLimit: Int = 120,
        screenRecordingPollLimit: Int = 60,
        observesAccessibilityNotification: Bool = true
    ) {
        self.isTrustedNow = isTrustedNow
        self.openSettingsAction = openSettingsAction
        self.requestAccessibilityPrompt = requestAccessibilityPrompt
        self.runResetCommand = runResetCommand
        self.runScreenRecordingResetCommand = runScreenRecordingResetCommand
        self.isScreenRecordingTrustedNow = isScreenRecordingTrustedNow
        self.openScreenRecordingSettingsAction = openScreenRecordingSettingsAction
        self.requestScreenRecordingPrompt = requestScreenRecordingPrompt
        self.relaunchAction = relaunchAction
        self.pollInterval = pollInterval
        self.accessibilityPollLimit = max(0, accessibilityPollLimit)
        self.screenRecordingPollLimit = max(0, screenRecordingPollLimit)
        self.isTrusted = isTrustedNow()
        self.isScreenRecordingTrusted = isScreenRecordingTrustedNow()
        if observesAccessibilityNotification {
            installAccessibilityObserver()
        }
    }

    @discardableResult
    func refresh() -> Bool {
        let wasTrusted = isTrusted
        let wasScreenTrusted = isScreenRecordingTrusted
        isTrusted = isTrustedNow()
        isScreenRecordingTrusted = isScreenRecordingTrustedNow()
        if isTrusted != wasTrusted {
            GlanceLog.permissions.notice("辅助功能权限变更：trusted=\(self.isTrusted, privacy: .public)")
        }
        if isScreenRecordingTrusted != wasScreenTrusted {
            GlanceLog.permissions.notice("屏幕录制权限变更：trusted=\(self.isScreenRecordingTrusted, privacy: .public)")
        }
        if isTrusted { remainingAccessibilityPolls = 0 }
        if isScreenRecordingTrusted { remainingScreenRecordingPolls = 0 }
        reconcilePolling()
        return isTrusted
    }

    func startMonitoring() {
        if !isTrusted { remainingAccessibilityPolls = accessibilityPollLimit }
        reconcilePolling()
    }

    func stopMonitoring() {
        remainingAccessibilityPolls = 0
        remainingScreenRecordingPolls = 0
        pollTask?.cancel()
        pollTask = nil
    }

    func beginObservingSurface() {
        activeSurfaceCount += 1
        if !isTrusted {
            remainingAccessibilityPolls = max(remainingAccessibilityPolls, accessibilityPollLimit)
            reconcilePolling()
        }
    }

    func endObservingSurface() {
        guard activeSurfaceCount > 0 else { return }
        activeSurfaceCount -= 1
        if activeSurfaceCount == 0 {
            remainingScreenRecordingPolls = 0
            reconcilePolling()
        }
    }

    func openSystemSettings() {
        remainingAccessibilityPolls = accessibilityPollLimit
        refresh()
        if !isTrusted {
            requestAccessibilityPrompt()
        }
        openSettingsAction()
    }

    func openScreenRecordingSettings() {
        remainingScreenRecordingPolls = screenRecordingPollLimit
        refresh()
        if !isScreenRecordingTrusted {
            requestScreenRecordingPrompt()
        }
        openScreenRecordingSettingsAction()
    }

    func resetAccessibilityTCC() async {
        let outcome = await runResetCommand()
        lastResetResult = outcome
        switch outcome {
        case .success:
            GlanceLog.permissions.notice("已重置辅助功能 TCC 记录")
        case .failure(let reason):
            GlanceLog.permissions.error("重置辅助功能 TCC 记录失败：\(reason, privacy: .public)")
        }
        remainingAccessibilityPolls = accessibilityPollLimit
        refresh()
    }

    func resetScreenRecordingTCC() async {
        let outcome = await runScreenRecordingResetCommand()
        lastScreenRecordingResetResult = outcome
        switch outcome {
        case .success:
            GlanceLog.permissions.notice("已重置屏幕录制 TCC 记录")
        case .failure(let reason):
            GlanceLog.permissions.error("重置屏幕录制 TCC 记录失败：\(reason, privacy: .public)")
        }
        remainingScreenRecordingPolls = screenRecordingPollLimit
        refresh()
    }

    func relaunchApplication() {
        GlanceLog.permissions.notice("用户触发重启 Glance")
        relaunchAction()
    }

    private func installAccessibilityObserver() {
        accessibilityObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.accessibilityChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleAccessibilityNotificationRefresh()
            }
        }
    }

    private func scheduleAccessibilityNotificationRefresh() {
        notificationDebounceTask?.cancel()
        notificationDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.accessibilityNotificationDebounce)
            guard !Task.isCancelled, let self else { return }
            self.refresh()
        }
    }

    private func reconcilePolling() {
        let needsAccessibilityPoll = !isTrusted && remainingAccessibilityPolls > 0
        let needsScreenRecordingPoll = !isScreenRecordingTrusted && remainingScreenRecordingPolls > 0
        if !needsAccessibilityPoll && !needsScreenRecordingPoll {
            pollTask?.cancel()
            pollTask = nil
        } else if pollTask == nil {
            let interval = pollInterval
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(interval))
                    guard !Task.isCancelled, let self else { return }
                    if !self.isTrusted {
                        self.remainingAccessibilityPolls = max(0, self.remainingAccessibilityPolls - 1)
                    }
                    if !self.isScreenRecordingTrusted {
                        self.remainingScreenRecordingPolls = max(0, self.remainingScreenRecordingPolls - 1)
                    }
                    self.refresh()
                }
            }
        }
    }

    private static func openPrivacyPane(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }

    private static func requestAccessibilityTrustPrompt() {
        guard NSClassFromString("XCTestCase") == nil else { return }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private static func requestScreenRecordingTrustPrompt() {
        guard NSClassFromString("XCTestCase") == nil else { return }
        _ = CGRequestScreenCaptureAccess()
    }

    private static func relaunchCurrentApp() {
        guard NSClassFromString("XCTestCase") == nil else { return }
        let bundlePath = Bundle.main.bundleURL.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.25; /usr/bin/open -n \"$1\"", "--", bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }

    nonisolated static var resetCommand: String {
        "tccutil reset Accessibility \(bundleID)"
    }

    nonisolated static var screenRecordingResetCommand: String {
        "tccutil reset ScreenCapture \(bundleID)"
    }

    private nonisolated static var bundleID: String {
        Bundle.main.bundleIdentifier ?? "dev.lin.Glance"
    }

    nonisolated private static func resetTCC(service: String) async -> TCCResetOutcome {
        let arguments = ["reset", service, bundleID]
        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = arguments
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            final class Buffer: @unchecked Sendable {
                private let lock = NSLock()
                private var data = Data()
                func append(_ chunk: Data) {
                    guard !chunk.isEmpty else { return }
                    lock.lock()
                    data.append(chunk)
                    lock.unlock()
                }
                func text() -> String {
                    lock.lock()
                    let snapshot = data
                    lock.unlock()
                    return String(data: snapshot, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
            }

            let outBuffer = Buffer()
            let errBuffer = Buffer()
            stdout.fileHandleForReading.readabilityHandler = { handle in
                outBuffer.append(handle.availableData)
            }
            stderr.fileHandleForReading.readabilityHandler = { handle in
                errBuffer.append(handle.availableData)
            }

            process.terminationHandler = { finished in
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                outBuffer.append(stdout.fileHandleForReading.readDataToEndOfFile())
                errBuffer.append(stderr.fileHandleForReading.readDataToEndOfFile())
                let output = [outBuffer.text(), errBuffer.text()].filter { !$0.isEmpty }.joined(separator: "\n")
                if finished.terminationStatus == 0 {
                    continuation.resume(returning: .success(output))
                } else {
                    continuation.resume(returning: .failure(output.isEmpty ? "tccutil 退出码 \(finished.terminationStatus)" : output))
                }
            }

            do {
                try process.run()
            } catch {
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: .failure("无法启动 tccutil：\(error.localizedDescription)"))
            }
        }
    }
}

@MainActor
final class PermissionSurfaceLease {
    private weak var permission: PermissionCoordinator?
    private var active = false

    func attach(to coordinator: PermissionCoordinator?) {
        guard permission !== coordinator else { return }
        end()
        permission = coordinator
    }

    func beginIfNeeded(on coordinator: PermissionCoordinator? = nil) {
        if let coordinator { attach(to: coordinator) }
        guard !active, let permission else { return }
        active = true
        permission.beginObservingSurface()
    }

    func end() {
        guard active else { return }
        active = false
        permission?.endObservingSurface()
    }

    isolated deinit { end() }
}
