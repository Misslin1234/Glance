import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum ReplacementOutcome: Equatable, Sendable {
    case verified
    case sent
}

enum ReplacementFailure: Error, Equatable {
    case targetUnavailable
    case selectionChanged
    case clipboardConflict
    case clipboardProtected
    case deliveryFailed
    case deliveryUnconfirmed

    var message: String {
        switch self {
        case .targetUnavailable: "原来的输入位置已失效，请手动复制"
        case .selectionChanged: "当前选中内容已变化，未替换；可手动复制"
        case .clipboardConflict: "剪贴板刚被其他操作修改，未替换；可再次尝试"
        case .clipboardProtected: "当前剪贴板包含受保护或超大内容，未替换；可手动复制"
        case .deliveryFailed: "无法向原 App 发送粘贴，请手动复制"
        case .deliveryUnconfirmed: "无法确认原文已被替换，请检查或手动复制"
        }
    }
}

@MainActor
final class TextReplacer {
    typealias AccessibilityValidator = @MainActor (CapturedText, AXUIElement, CapturedTextRange, pid_t) -> ReplacementFailure?
    typealias AccessibilityTargetPreparer = @MainActor (AXUIElement, CapturedTextRange, pid_t) -> Bool
    typealias AccessibilityReplacementVerifier = @MainActor (AXUIElement, CapturedTextRange, String) -> Bool

    private let pasteboard: NSPasteboard
    private let processIsRunning: (pid_t) -> Bool
    private let processIdentity: (pid_t) -> ProcessIdentity?
    private let secureInput: @Sendable () -> Bool
    private let activateApplication: (pid_t) -> Bool
    private let isFrontmostApplication: (pid_t) -> Bool
    private let postCommandC: (pid_t) -> Bool
    private let postCommandV: (pid_t) -> Bool
    private let focusPollCount: Int
    private let focusPollInterval: Duration
    private let axWorker: AXReplacerWorker
    private let validateAccessibility: AccessibilityValidator?
    private let prepareAccessibilityTarget: AccessibilityTargetPreparer?
    private let verifyAccessibilityReplacement: AccessibilityReplacementVerifier?

    init(
        pasteboard: NSPasteboard = .general,
        processIsRunning: @escaping (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0) != nil },
        processIdentity: @escaping (pid_t) -> ProcessIdentity? = { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
            return ProcessIdentity.resolve(pid: pid, launchDate: app.launchDate)
        },
        secureInput: @escaping @Sendable () -> Bool = { IsSecureEventInputEnabled() },
        activateApplication: ((pid_t) -> Bool)? = nil,
        isFrontmostApplication: ((pid_t) -> Bool)? = nil,
        postCommandC: @escaping (pid_t) -> Bool = { CommandKeyTap.postC(pid: $0) },
        postCommandV: @escaping (pid_t) -> Bool = { CommandKeyTap.postV(pid: $0) },
        axTimeout: Float = AXMessagingBudget.messagingTimeout,
        focusPollCount: Int = 8,
        focusPollInterval: Duration = .milliseconds(20),
        attributeRead: (@Sendable (AXUIElement, CFString) -> AccessibilitySelectionReader.AttributeRead)? = nil,
        attributeSettable: (@Sendable (AXUIElement, CFString) -> (status: AXError, settable: Bool))? = nil,
        parameterizedAttributeRead: (@Sendable (AXUIElement, CFString, CFTypeRef) -> AccessibilitySelectionReader.AttributeRead)? = nil,
        validateAccessibility: AccessibilityValidator? = nil,
        prepareAccessibilityTarget: AccessibilityTargetPreparer? = nil,
        verifyAccessibilityReplacement: AccessibilityReplacementVerifier? = nil
    ) {
        self.pasteboard = pasteboard
        self.processIsRunning = processIsRunning
        self.processIdentity = processIdentity
        self.secureInput = secureInput
        self.activateApplication = activateApplication ?? { pid in
            NSRunningApplication(processIdentifier: pid)?.activate() ?? processIsRunning(pid)
        }
        let liveFrontmost: (pid_t) -> Bool = { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return true }
            return app.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        self.isFrontmostApplication = isFrontmostApplication ?? (activateApplication != nil ? { _ in true } : liveFrontmost)
        self.postCommandC = postCommandC
        self.postCommandV = postCommandV
        self.focusPollCount = focusPollCount
        self.focusPollInterval = focusPollInterval
        self.axWorker = AXReplacerWorker(
            timeout: axTimeout,
            secureInput: secureInput,
            attributeRead: attributeRead,
            attributeSettable: attributeSettable,
            parameterizedAttributeRead: parameterizedAttributeRead
        )
        self.validateAccessibility = validateAccessibility
        self.prepareAccessibilityTarget = prepareAccessibilityTarget
        self.verifyAccessibilityReplacement = verifyAccessibilityReplacement
    }

    func replace(_ captured: CapturedText, with translation: String) async -> Result<ReplacementOutcome, ReplacementFailure> {
        guard captured.isReplaceable,
              let pid = captured.sourcePID,
              isTargetProcessEligible(captured, pid: pid),
              !translation.isEmpty else {
            GlanceLog.capture.notice("替换前置条件不满足，返回 targetUnavailable")
            return .failure(.targetUnavailable)
        }

        let result: Result<ReplacementOutcome, ReplacementFailure>
        if captured.method == .accessibility {
            guard let sourceElement = captured.sourceElement,
                  let range = captured.selectedRange,
                  range.length > 0 else {
                GlanceLog.capture.notice("无障碍替换缺少目标元素或范围")
                return .failure(.targetUnavailable)
            }
            result = await replaceThroughAccessibility(
                captured, element: sourceElement.value, range: range, pid: pid, translation: translation
            )
        } else {
            result = await replaceThroughClipboard(captured, pid: pid, translation: translation)
        }
        if case .failure(let reason) = result {
            GlanceLog.capture.notice("原文替换未完成：reason=\(String(describing: reason), privacy: .public)")
        }
        return result
    }

    private func isTargetProcessEligible(_ captured: CapturedText, pid: pid_t) -> Bool {
        guard !secureInput(), processIsRunning(pid) else { return false }
        guard let expectedIdentity = captured.sourceIdentity else { return true }
        return expectedIdentity.pid == pid && processIdentity(pid) == expectedIdentity
    }

    private func waitUntilFrontmost(pid: pid_t, captured: CapturedText) async -> Bool {
        for attempt in 0..<max(1, focusPollCount) {
            if attempt > 0 { try? await Task.sleep(for: focusPollInterval) }
            guard isTargetProcessEligible(captured, pid: pid) else { return false }
            if isFrontmostApplication(pid) { return true }
        }
        return false
    }

    private func replaceThroughAccessibility(
        _ captured: CapturedText, element: AXUIElement, range: CapturedTextRange,
        pid: pid_t, translation: String
    ) async -> Result<ReplacementOutcome, ReplacementFailure> {
        let targetElement = CapturedAXElement(element)
        if let prepareAccessibilityTarget {
            guard prepareAccessibilityTarget(element, range, pid) else { return .failure(.targetUnavailable) }
        } else {
            guard activateApplication(pid) else { return .failure(.targetUnavailable) }
            await axWorker.prepareTarget(element: targetElement)
        }

        var lastFailure: ReplacementFailure = .targetUnavailable
        for attempt in 0..<max(1, focusPollCount) {
            if attempt > 0 { try? await Task.sleep(for: focusPollInterval) }
            guard isTargetProcessEligible(captured, pid: pid) else { return .failure(.targetUnavailable) }
            if !isFrontmostApplication(pid) {
                lastFailure = .targetUnavailable
                continue
            }

            let failure: ReplacementFailure?
            if let validateAccessibility {
                failure = validateAccessibility(captured, element, range, pid)
            } else {
                switch await axWorker.validateSelection(captured: captured, element: targetElement, range: range, pid: pid) {
                case .ready: failure = nil
                case .focusPending: failure = .targetUnavailable
                case .failed(let terminalFailure): return .failure(terminalFailure)
                }
            }
            guard let failure else {
                var loan = ClipboardLoan(pasteboard: pasteboard)
                defer { loan.restoreUnlessKept() }
                return await deliverByPaste(
                    translation, for: captured, to: pid, loan: &loan,
                    verify: { [verifyAccessibilityReplacement, axWorker] in
                        if let verifyAccessibilityReplacement {
                            return verifyAccessibilityReplacement(targetElement.value, range, translation) ? .confirmed : .pending
                        }
                        return await axWorker.verifyReplacement(element: targetElement, range: range, translation: translation)
                    }
                )
            }
            lastFailure = failure
            if failure != .targetUnavailable { return .failure(failure) }
        }
        return .failure(lastFailure)
    }

    nonisolated static func selectionTextMatches(live: String, captured: String) -> Bool {
        CapturedText.selectionTextMatches(live: live, captured: captured)
    }

    private func replaceThroughClipboard(
        _ captured: CapturedText, pid: pid_t, translation: String
    ) async -> Result<ReplacementOutcome, ReplacementFailure> {
        guard activateApplication(pid),
              await waitUntilFrontmost(pid: pid, captured: captured),
              await isBlindTargetEligible(captured, pid: pid) else {
            return .failure(.targetUnavailable)
        }

        var loan = ClipboardLoan(pasteboard: pasteboard)
        defer { loan.restoreUnlessKept() }
        guard loan.isSnapshotComplete else { return .failure(.clipboardProtected) }

        let vault = ClipboardVault(pasteboard: pasteboard)
        let copyPoller = ClipboardPoller(
            baseline: pasteboard.changeCount,
            interval: ClipboardBudget.pollInterval,
            maxPollCount: ClipboardBudget.replacerCheckPollCount,
            changeCount: { [pasteboard] in pasteboard.changeCount },
            readString: { [pasteboard] in pasteboard.string(forType: .string) },
            isConcealed: { vault.hasConcealedContent() }
        )
        guard postCommandC(pid) else { return .failure(.deliveryFailed) }
        let copied = await copyPoller.poll()
        let afterCopyCount = pasteboard.changeCount
        guard case .text(let selected) = copied,
              Self.selectionTextMatches(live: selected, captured: captured.text) else {
            if case .clipboardConflict = copied {
                loan.keepBorrowedContents()
                return .failure(.clipboardConflict)
            }
            if case .concealed = copied {
                return .failure(.targetUnavailable)
            }
            return .failure(.selectionChanged)
        }
        guard isFrontmostApplication(pid), await isBlindTargetEligible(captured, pid: pid) else {
            return .failure(.targetUnavailable)
        }
        guard pasteboard.changeCount == afterCopyCount else {
            loan.keepBorrowedContents()
            return .failure(.clipboardConflict)
        }
        return await deliverByPaste(translation, for: captured, to: pid, loan: &loan)
    }

    private func isBlindTargetEligible(_ captured: CapturedText, pid: pid_t) async -> Bool {
        guard isTargetProcessEligible(captured, pid: pid) else { return false }
        let hasRunningApp = NSRunningApplication(processIdentifier: pid) != nil
        guard await axWorker.validateBlindFocus(pid: pid, hasRunningApp: hasRunningApp) else { return false }
        return isTargetProcessEligible(captured, pid: pid)
    }

    private func deliverByPaste(
        _ translation: String, for captured: CapturedText, to pid: pid_t,
        loan: inout ClipboardLoan,
        verify: (() async -> AXReplacerWorker.VerificationOutcome)? = nil
    ) async -> Result<ReplacementOutcome, ReplacementFailure> {
        guard loan.isSnapshotComplete else { return .failure(.clipboardProtected) }
        guard isTargetProcessEligible(captured, pid: pid), isFrontmostApplication(pid) else {
            return .failure(.targetUnavailable)
        }
        guard ClipboardVault(pasteboard: pasteboard).writeTransientString(translation) else {
            return .failure(.deliveryFailed)
        }
        let pasteCount = pasteboard.changeCount
        guard postCommandV(pid) else { return .failure(.deliveryFailed) }

        let attempts = verify == nil ? ClipboardBudget.blindDeliveryConfirmCount : ClipboardBudget.axDeliveryConfirmCount
        for _ in 0..<attempts {
            try? await Task.sleep(for: ClipboardBudget.deliveryConfirmInterval)
            guard pasteboard.changeCount == pasteCount else {
                loan.keepBorrowedContents()
                return .failure(.clipboardConflict)
            }
            if let verify {
                switch await verify() {
                case .confirmed: return .success(.verified)
                case .pending: break
                case .axError: return .failure(.deliveryUnconfirmed)
                }
            }
        }
        return verify == nil ? .success(.sent) : .failure(.deliveryUnconfirmed)
    }
}

private final class AXReplacerWorker: Sendable {
    enum SelectionValidation: Equatable, Sendable {
        case ready, focusPending
        case failed(ReplacementFailure)
    }

    enum VerificationOutcome: Equatable, Sendable {
        case confirmed, pending, axError
    }

    private enum FocusedElementCheck {
        case eligible(AXUIElement)
        case missing
        case disallowed
    }

    private let queue = DispatchQueue(label: "dev.lin.Glance.ax-replacer", qos: .userInitiated)
    private let timeout: Float
    private let secureInput: @Sendable () -> Bool
    private let attributeRead: (@Sendable (AXUIElement, CFString) -> AccessibilitySelectionReader.AttributeRead)?
    private let attributeSettable: (@Sendable (AXUIElement, CFString) -> (status: AXError, settable: Bool))?
    private let parameterizedAttributeRead: (@Sendable (AXUIElement, CFString, CFTypeRef) -> AccessibilitySelectionReader.AttributeRead)?

    init(
        timeout: Float,
        secureInput: @escaping @Sendable () -> Bool,
        attributeRead: (@Sendable (AXUIElement, CFString) -> AccessibilitySelectionReader.AttributeRead)?,
        attributeSettable: (@Sendable (AXUIElement, CFString) -> (status: AXError, settable: Bool))?,
        parameterizedAttributeRead: (@Sendable (AXUIElement, CFString, CFTypeRef) -> AccessibilitySelectionReader.AttributeRead)?
    ) {
        self.timeout = timeout
        self.secureInput = secureInput
        self.attributeRead = attributeRead
        self.attributeSettable = attributeSettable
        self.parameterizedAttributeRead = parameterizedAttributeRead
    }

    func prepareTarget(element: CapturedAXElement) async {
        await perform {
            let target = element.value
            AXUIElementSetMessagingTimeout(target, self.timeout)
            let windowRead = self.readAXElement(from: target, attribute: kAXWindowAttribute as CFString)
            guard ReadEligibility.isNonErrorStatus(windowRead.status) else { return }
            if let window = windowRead.element {
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            }
            if self.attributeRead == nil {
                AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            }
        }
    }

    func validateSelection(
        captured: CapturedText, element: CapturedAXElement, range: CapturedTextRange, pid: pid_t
    ) async -> SelectionValidation {
        await perform {
            guard !self.secureInput() else { return .failed(.targetUnavailable) }
            let target = element.value
            AXUIElementSetMessagingTimeout(target, self.timeout)

            let focusedElement: AXUIElement
            switch self.readFocusedEligibleElement(pid: pid) {
            case .eligible(let focused): focusedElement = focused
            case .missing: return .focusPending
            case .disallowed: return .failed(.targetUnavailable)
            }

            var elementPID: pid_t = 0
            guard AXUIElementGetPid(target, &elementPID) == .success, elementPID == pid else {
                return .failed(.targetUnavailable)
            }
            guard CFEqual(target, focusedElement) else { return .focusPending }
            guard CapturedAXElement.isWritable(
                target,
                attributeSettable: self.attributeSettable,
                fallbackRole: self.attributeRead.map { read in
                    { read(target, kAXRoleAttribute as CFString).value as? String }
                }
            ) else { return .failed(.targetUnavailable) }

            let textRead = self.attribute(target, kAXSelectedTextAttribute as CFString)
            let rangeRead = self.attribute(target, kAXSelectedTextRangeAttribute as CFString)
            guard ReadEligibility.isNonErrorStatus(textRead.status),
                  ReadEligibility.isNonErrorStatus(rangeRead.status) else {
                return .failed(.targetUnavailable)
            }
            guard textRead.status == .success,
                  let selectedText = textRead.value as? String,
                  TextReplacer.selectionTextMatches(live: selectedText, captured: captured.text),
                  rangeRead.status == .success,
                  let selectedRangeValue = rangeRead.value,
                  CFGetTypeID(selectedRangeValue) == AXValueGetTypeID() else {
                return .failed(.selectionChanged)
            }
            var currentRange = CFRange()
            guard AXValueGetValue(unsafeDowncast(selectedRangeValue, to: AXValue.self), .cfRange, &currentRange),
                  currentRange.location == range.location,
                  currentRange.length == range.length else {
                return .failed(.selectionChanged)
            }
            return self.secureInput() ? .failed(.targetUnavailable) : .ready
        }
    }

    private static let nonEditableStaticRoles: Set<String> = [
        "AXStaticText", "AXLink", "AXHeading", "AXImage",
        "AXButton", "AXScrollBar", "AXToolbar", "AXOutline", "AXTable",
    ]

    func validateBlindFocus(pid: pid_t, hasRunningApp: Bool) async -> Bool {
        await perform {
            guard !self.secureInput() else { return false }
            if self.attributeRead == nil && !hasRunningApp { return true }
            switch self.readFocusedEligibleElement(pid: pid) {
            case .disallowed:
                return false
            case .missing:
                return !self.secureInput()
            case .eligible(let focused):
                let roleRead = self.attribute(focused, kAXRoleAttribute as CFString)
                if let role = roleRead.value as? String,
                   Self.nonEditableStaticRoles.contains(role),
                   !CapturedAXElement.isWritable(
                       focused,
                       attributeSettable: self.attributeSettable,
                       fallbackRole: self.attributeRead.map { _ in { role } }
                   ) {
                    return false
                }
                return !self.secureInput()
            }
        }
    }

    func verifyReplacement(
        element: CapturedAXElement, range: CapturedTextRange, translation: String
    ) async -> VerificationOutcome {
        await perform {
            let target = element.value
            AXUIElementSetMessagingTimeout(target, self.timeout)
            let translationLength = (translation as NSString).length
            guard range.location >= 0, translationLength >= 0 else { return .pending }

            var queryRange = CFRange(location: range.location, length: translationLength)
            if let query = AXValueCreate(.cfRange, &queryRange) {
                let rangedRead = self.parameterized(target, kAXStringForRangeParameterizedAttribute as CFString, query)
                if rangedRead.status == .success {
                    return (rangedRead.value as? String) == translation ? .confirmed : .pending
                }
                if !ReadEligibility.isNonErrorStatus(rangedRead.status)
                    && rangedRead.status != .illegalArgument
                    && rangedRead.status != .failure {
                    return .axError
                }
            }

            let valueRead = self.attribute(target, kAXValueAttribute as CFString)
            if !ReadEligibility.isNonErrorStatus(valueRead.status) { return .axError }
            guard valueRead.status == .success, let fullText = valueRead.value as? String else { return .pending }
            let text = fullText as NSString
            let end = range.location + translationLength
            return (end <= text.length
                && text.substring(with: NSRange(location: range.location, length: translationLength)) == translation)
                ? .confirmed : .pending
        }
    }

    private func readAXElement(from source: AXUIElement, attribute name: CFString) -> (status: AXError, element: AXUIElement?) {
        let read = attribute(source, name)
        guard read.status == .success, let value = read.value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return (read.status, nil)
        }
        let element = unsafeDowncast(value, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, timeout)
        return (read.status, element)
    }

    private func readFocusedEligibleElement(pid: pid_t) -> FocusedElementCheck {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        let focus = readAXElement(from: app, attribute: kAXFocusedUIElementAttribute as CFString)
        guard ReadEligibility.isNonErrorStatus(focus.status) else { return .disallowed }
        guard let focused = focus.element else { return .missing }
        let subroleRead = attribute(focused, kAXSubroleAttribute as CFString)
        return ReadEligibility.subroleEligibility(subroleRead) == .eligible ? .eligible(focused) : .disallowed
    }

    private func perform<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                precondition(!Thread.isMainThread, "AX 替换调用不得占用主线程")
                continuation.resume(returning: work())
            }
        }
    }

    private func attribute(_ element: AXUIElement, _ name: CFString) -> AccessibilitySelectionReader.AttributeRead {
        if let attributeRead { return attributeRead(element, name) }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name, &value)
        return (status, value)
    }

    private func parameterized(
        _ element: AXUIElement, _ name: CFString, _ parameter: CFTypeRef
    ) -> AccessibilitySelectionReader.AttributeRead {
        if let parameterizedAttributeRead { return parameterizedAttributeRead(element, name, parameter) }
        var value: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(element, name, parameter, &value)
        return (status, value)
    }
}
