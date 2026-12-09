import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import os

enum AXMessagingBudget {
    static let messagingTimeout: Float = 0.6
}

enum AXWorkKind: CaseIterable, Hashable, Sendable {
    case hotkey, verification, preparation
}

struct AXCaptureEnvironment: Sendable {
    let identity: ProcessIdentity
    let targetApp: String?
    let primaryTopY: CGFloat?

    @MainActor static func current() -> Self? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let identity = ProcessIdentity.resolve(pid: app.processIdentifier, launchDate: app.launchDate) else {
            return nil
        }
        return Self(
            identity: identity,
            targetApp: app.bundleIdentifier,
            primaryTopY: NSScreen.screens.first?.frame.maxY
        )
    }
}

enum AXCaptureOperation: Sendable {
    case prepare, eligibility, read
}

struct AXCaptureResult: Sendable {
    var eligibility: ReadEligibility = .eligible
    var selection: CapturedSelection?
}

@MainActor
final class AXCaptureExecutor {
    private struct Job: Sendable {
        let id: UUID
        let kind: AXWorkKind
        let cancellation: AXWorkCancellation
        let operation: AXCaptureOperation
        let source: AXCaptureEnvironment
        let canStart: @MainActor @Sendable () -> Bool
        let complete: @MainActor @Sendable (AXCaptureResult?) -> Void
    }

    private let queue = DispatchQueue(label: "dev.lin.Glance.ax-capture", qos: .userInitiated)
    private let worker: AXCaptureWorker
    private var running: UUID?
    private var pending: [AXWorkKind: Job] = [:]

    init(
        timeout: Float = AXMessagingBudget.messagingTimeout,
        focusOverride: (@Sendable () -> CapturedAXElement?)? = nil,
        isTrusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        secureInput: @escaping @Sendable () -> Bool = { IsSecureEventInputEnabled() },
        attributeRead: (@Sendable (AXUIElement, CFString) -> AccessibilitySelectionReader.AttributeRead)? = nil,
        attributeSettable: (@Sendable (AXUIElement, CFString) -> (status: AXError, settable: Bool))? = nil,
        parameterizedAttributeRead: (@Sendable (AXUIElement, CFString, CFTypeRef) -> AccessibilitySelectionReader.AttributeRead)? = nil
    ) {
        self.worker = AXCaptureWorker(
            timeout: timeout,
            hooks: .init(
                focusOverride: focusOverride,
                isTrusted: isTrusted,
                secureInput: secureInput,
                attributeRead: attributeRead,
                attributeSettable: attributeSettable,
                parameterizedAttributeRead: parameterizedAttributeRead
            )
        )
    }

    func perform(
        _ operation: AXCaptureOperation,
        source: AXCaptureEnvironment,
        kind: AXWorkKind,
        canStart: @escaping @MainActor @Sendable () -> Bool = { true }
    ) async -> AXCaptureResult? {
        let id = UUID()
        let cancellation = AXWorkCancellation()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { continuation in
                enqueue(Job(
                    id: id, kind: kind, cancellation: cancellation, operation: operation,
                    source: source, canStart: canStart,
                    complete: { continuation.resume(returning: $0) }
                ))
            }
        } onCancel: {
            cancellation.cancel()
            Task { @MainActor in self.cancelPending(id) }
        }
    }

    func prepare(
        _ source: AXCaptureEnvironment,
        canStart: @escaping @MainActor @Sendable () -> Bool = { true },
        complete: @escaping @MainActor @Sendable (AXCaptureResult?) -> Void = { _ in }
    ) {
        enqueue(Job(
            id: UUID(), kind: .preparation, cancellation: AXWorkCancellation(),
            operation: .prepare, source: source, canStart: canStart, complete: complete
        ))
    }

    var pendingWorkCount: Int { pending.count }

    private func enqueue(_ job: Job) {
        guard running != nil else { start(job); return }
        let replaced = pending.updateValue(job, forKey: job.kind)
        replaced?.cancellation.cancel()
        replaced?.complete(nil)
    }

    private func cancelPending(_ id: UUID) {
        guard let kind = pending.first(where: { $0.value.id == id })?.key,
              let job = pending.removeValue(forKey: kind) else { return }
        job.complete(nil)
    }

    private func start(_ job: Job) {
        guard !job.cancellation.isCancelled, job.canStart() else {
            job.complete(nil)
            startNext()
            return
        }
        running = job.id
        queue.async { [worker] in
            let result = worker.execute(job.operation, source: job.source, cancellation: job.cancellation)
            Task { @MainActor in
                self.running = nil
                job.complete(result)
                self.startNext()
            }
        }
    }

    private func startNext() {
        for kind in AXWorkKind.allCases {
            if let next = pending.removeValue(forKey: kind) { start(next); return }
        }
    }
}

private final class AXCaptureWorker: Sendable {
    struct Hooks: Sendable {
        let focusOverride: (@Sendable () -> CapturedAXElement?)?
        let isTrusted: @Sendable () -> Bool
        let secureInput: @Sendable () -> Bool
        let attributeRead: (@Sendable (AXUIElement, CFString) -> AccessibilitySelectionReader.AttributeRead)?
        let attributeSettable: (@Sendable (AXUIElement, CFString) -> (status: AXError, settable: Bool))?
        let parameterizedAttributeRead: (@Sendable (AXUIElement, CFString, CFTypeRef) -> AccessibilitySelectionReader.AttributeRead)?
    }

    private struct Focus {
        var element: AXUIElement?
        var unavailable = false
    }

    private let log = Logger(subsystem: "dev.lin.Glance", category: "AX")
    private let treeGate = OSAllocatedUnfairLock(initialState: AccessibilityTreeGate())
    private let timeout: Float
    private let hooks: Hooks

    init(timeout: Float = AXMessagingBudget.messagingTimeout, hooks: Hooks) {
        self.timeout = timeout
        self.hooks = hooks
    }

    func execute(_ operation: AXCaptureOperation, source: AXCaptureEnvironment, cancellation: AXWorkCancellation) -> AXCaptureResult {
        precondition(!Thread.isMainThread, "AX IPC 不得占用主线程")
        guard !cancellation.isCancelled else { return AXCaptureResult(eligibility: .denied(.unavailable)) }
        switch operation {
        case .prepare:
            if hooks.isTrusted(), !hooks.secureInput(), !treeGate.withLock({ $0.contains(source.identity) }) {
                _ = configuredApp(source: source)
            }
            return AXCaptureResult()
        case .eligibility:
            let focus = focusedElement(source: source, cancellation: cancellation)
            let first = eligibility(focus, cancellation: cancellation)
            guard first == .eligible else { return AXCaptureResult(eligibility: first) }
            let stable = sameFocus(focus, focusedElement(source: source, cancellation: cancellation))
            if !stable {
                log.info("capture-check result=unavailable stage=focus-stability target=\(source.targetApp ?? "unknown", privacy: .public)")
            }
            return AXCaptureResult(eligibility: stable ? .eligible : .denied(.unavailable))
        case .read:
            return read(source: source, cancellation: cancellation)
        }
    }

    private func liveDenial(_ cancellation: AXWorkCancellation) -> ReadEligibility.Denial? {
        if cancellation.isCancelled { return .unavailable }
        if !hooks.isTrusted() { return .untrusted }
        if hooks.secureInput() { return .secureInput }
        return nil
    }

    private func read(source: AXCaptureEnvironment, cancellation: AXWorkCancellation) -> AXCaptureResult {
        var result = AXCaptureResult()
        let focus = focusedElement(source: source, cancellation: cancellation)
        result.eligibility = eligibility(focus, cancellation: cancellation)
        guard result.eligibility == .eligible, let focused = focus.element else { return result }

        let roleRead = attribute(focused, kAXRoleAttribute as CFString)
        guard ReadEligibility.isNonErrorStatus(roleRead.status) else {
            return AXCaptureResult(eligibility: .denied(.unavailable))
        }
        let role = roleRead.value as? String

        let reader = AccessibilitySelectionReader(
            attribute: { name in
                guard self.liveDenial(cancellation) == nil else { return (.apiDisabled, nil) }
                return self.attribute(focused, name)
            },
            parameterizedAttribute: { name, parameter in
                guard self.liveDenial(cancellation) == nil else { return (.apiDisabled, nil) }
                return self.parameterized(focused, name, parameter)
            }
        )
        let readResult = reader.read(targetApp: source.targetApp, role: role)
        if let denial = liveDenial(cancellation) {
            return AXCaptureResult(eligibility: .denied(denial))
        }

        let selection: AccessibilitySelectionReader.Selection?
        switch readResult {
        case .unavailable:
            return AXCaptureResult(eligibility: .denied(.unavailable))
        case .empty:
            selection = nil
        case .selected(let found):
            selection = found
        }

        let frame = selection.flatMap { self.bounds(for: $0, element: focused, topY: source.primaryTopY, cancellation: cancellation) }
        guard !cancellation.isCancelled else { return AXCaptureResult(eligibility: .denied(.unavailable)) }

        let after = focusedElement(source: source, cancellation: cancellation)
        result.eligibility = eligibility(after, cancellation: cancellation)
        guard result.eligibility == .eligible, let current = after.element, CFEqual(current, focused) else {
            if result.eligibility == .eligible { result.eligibility = .denied(.unavailable) }
            return result
        }

        if let selection {
            guard !cancellation.isCancelled else { return AXCaptureResult(eligibility: .denied(.unavailable)) }
            let hasValidRange = (selection.range?.length ?? 0) > 0
            let isReplaceable = hasValidRange && CapturedAXElement.isWritable(
                focused,
                attributeSettable: hooks.attributeSettable,
                fallbackRole: hooks.attributeRead.map { _ in { role } }
            )
            result.selection = CapturedSelection(
                text: selection.text,
                frame: frame,
                sourcePID: source.identity.pid,
                sourceIdentity: source.identity,
                sourceElement: CapturedAXElement(focused),
                selectedRange: selection.range.map { CapturedTextRange(location: $0.location, length: $0.length) },
                isReplaceable: isReplaceable,
                selectionContext: selection.selectionContext
            )
        }
        return result
    }

    private func sameFocus(_ lhs: Focus, _ rhs: Focus) -> Bool {
        guard !lhs.unavailable, !rhs.unavailable else { return false }
        switch (lhs.element, rhs.element) {
        case (nil, nil): return true
        case let (first?, second?): return CFEqual(first, second)
        default: return false
        }
    }

    private func eligibility(_ focus: Focus, cancellation: AXWorkCancellation) -> ReadEligibility {
        if let denial = liveDenial(cancellation) { return .denied(denial) }
        guard !focus.unavailable else { return .denied(.unavailable) }
        if let element = focus.element {
            let subrole = attribute(element, kAXSubroleAttribute as CFString)
            switch ReadEligibility.subroleEligibility(subrole) {
            case .eligible:
                break
            case .denied(.unavailable):
                log.info("capture-check result=unavailable stage=subrole status=\(subrole.status.rawValue) element_pid=\(Self.pid(element) ?? -1)")
                return .denied(.unavailable)
            case .denied(let denial):
                return .denied(denial)
            }
        }
        if let denial = liveDenial(cancellation) { return .denied(denial) }
        return .eligible
    }

    private func configuredApp(source: AXCaptureEnvironment) -> AXUIElement? {
        if hooks.focusOverride != nil { return nil }
        let app = AXUIElementCreateApplication(source.identity.pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        if !treeGate.withLock({ $0.contains(source.identity) }) {
            let enhanced = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            let manual = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            if ReadEligibility.isNonErrorStatus(enhanced) || ReadEligibility.isNonErrorStatus(manual) {
                treeGate.withLock { $0.markOpened(source.identity) }
            }
        }
        return app
    }

    private func focusedElement(source: AXCaptureEnvironment, cancellation: AXWorkCancellation) -> Focus {
        guard liveDenial(cancellation) == nil else { return Focus(unavailable: true) }
        if let focusOverride = hooks.focusOverride {
            guard let element = focusOverride()?.value else { return Focus() }
            AXUIElementSetMessagingTimeout(element, timeout)
            return Focus(element: element, unavailable: Self.pid(element) != source.identity.pid)
        }
        guard let app = configuredApp(source: source) else { return Focus(unavailable: true) }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        for root in [app, system] {
            guard liveDenial(cancellation) == nil else { return Focus(unavailable: true) }
            let read = attribute(root, kAXFocusedUIElementAttribute as CFString)
            if let element = Self.element(read) {
                AXUIElementSetMessagingTimeout(element, timeout)
                let mismatch = Self.pid(element) != source.identity.pid
                if mismatch {
                    log.info("capture-check result=unavailable stage=focus-owner target=\(source.targetApp ?? "unknown", privacy: .public) source_pid=\(source.identity.pid) element_pid=\(Self.pid(element) ?? -1)")
                }
                return Focus(element: element, unavailable: mismatch)
            }
            if !ReadEligibility.isNonErrorStatus(read.status) {
                log.info("capture-check result=unavailable stage=focus-query target=\(source.targetApp ?? "unknown", privacy: .public) status=\(read.status.rawValue)")
                return Focus(unavailable: true)
            }
        }
        return Focus()
    }

    private static func pid(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    private static func element(_ read: AccessibilitySelectionReader.AttributeRead) -> AXUIElement? {
        guard read.status == .success, let value = read.value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func attribute(_ element: AXUIElement, _ name: CFString) -> AccessibilitySelectionReader.AttributeRead {
        if let attributeRead = hooks.attributeRead { return attributeRead(element, name) }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name, &value)
        return (status, value)
    }

    private func parameterized(_ element: AXUIElement, _ name: CFString, _ parameter: CFTypeRef) -> AccessibilitySelectionReader.AttributeRead {
        if let parameterizedAttributeRead = hooks.parameterizedAttributeRead {
            return parameterizedAttributeRead(element, name, parameter)
        }
        var value: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(element, name, parameter, &value)
        return (status, value)
    }

    private func bounds(
        for selection: AccessibilitySelectionReader.Selection,
        element: AXUIElement,
        topY: CGFloat?,
        cancellation: AXWorkCancellation
    ) -> CGRect? {
        guard liveDenial(cancellation) == nil else { return nil }
        if let marker = selection.markerRange,
           let rect = Self.frame(parameterized(element, "AXBoundsForTextMarkerRange" as CFString, marker).value, topY: topY) {
            return rect
        }
        guard var range = selection.range, let query = AXValueCreate(.cfRange, &range) else { return nil }
        return Self.frame(parameterized(element, kAXBoundsForRangeParameterizedAttribute as CFString, query).value, topY: topY)
    }

    private static func frame(_ value: CFTypeRef?, topY: CGFloat?) -> CGRect? {
        guard let value, let topY, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect()
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgRect, &rect), rect.width > 0, rect.height > 0 else { return nil }
        return CGRect(x: rect.minX, y: topY - rect.maxY, width: rect.width, height: rect.height)
    }
}

private final class AXWorkCancellation: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    var isCancelled: Bool { cancelled.withLock { $0 } }
    func cancel() { cancelled.withLock { $0 = true } }
}
