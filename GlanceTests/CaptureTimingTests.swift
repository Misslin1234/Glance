import AppKit
import ApplicationServices
import os
import XCTest
@testable import Glance

@MainActor
final class CaptureResponsivenessMeasurements: XCTestCase {
    func testExistingPanelCanPinAndCloseWhileAXResponseIsPending() async throws {
        try await withFixture { element, ready, pid in
            let session = TranslationSession(service: AXMeasurementTranslation(), settings: { LLMSettings() })
            let panel = TranslationPanelController(makeSession: { session })
            defer { panel.dismiss() }
            panel.show(
                captured: CapturedText(text: "Panel responsiveness fixture", method: .accessibility),
                action: .translate
            )
            await self.waitUntil { session.phase?.content == .done }
            let window = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(panel.panelWindowNumber)))
            let fixed = CapturedAXElement(element)
            let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid, startedAt: 0), targetApp: nil, primaryTopY: nil)
            let port = AccessibilityCapturer(executor: AXCaptureExecutor(focusOverride: { fixed }), environment: { source })
            let request = port.makeRequest(kind: .verification, isCurrent: { true })
            var finished = false
            let task = Task { let value = await request.read(); finished = true; return value }
            await self.waitUntil { FileManager.default.fileExists(atPath: ready.path + ".reading") }
            XCTAssertFalse(finished)
            let oldLevel = window.level
            panel.togglePin()
            XCTAssertNotEqual(window.level, oldLevel)
            panel.dismiss()
            XCTAssertNil(panel.panelWindowNumber)
            XCTAssertNil(session.phase)
            XCTAssertFalse(finished)
            let selection = await task.value
            guard case .selected = selection else { return XCTFail("真实 AX 应答应返回选区") }
            XCTAssertFalse(window.isVisible)
            XCTAssertNil(panel.panelWindowNumber)
        }
    }

    func testSourceChangeDuringAXReadCannotPresentOrCopy() async throws {
        try await withFixture { element, ready, pid in
            var current = AXCaptureEnvironment(
                identity: ProcessIdentity(pid: pid, startedAt: 0),
                targetApp: "dev.lin.GlanceAXFixture",
                primaryTopY: nil
            )
            let fixed = CapturedAXElement(element)
            let port = AccessibilityCapturer(executor: AXCaptureExecutor(focusOverride: { fixed }), environment: { current })
            let forced = TimedForcedStub()
            var outcomes: [CaptureOutcome] = []
            let capture = CaptureCoordinator(accessibility: port, forced: forced) { outcome, _ in outcomes.append(outcome) }
            capture.capture()
            await self.waitUntil { FileManager.default.fileExists(atPath: ready.path + ".reading") }
            current = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid + 1, startedAt: 1), targetApp: nil, primaryTopY: nil)
            await capture.awaitSettled()
            XCTAssertTrue(outcomes.isEmpty)
            XCTAssertEqual(forced.calls, 0)
            XCTAssertFalse(capture.isCapturing)
        }
    }

    func testSecurityChangesDuringAXReadRejectResultAndNeverCopy() async throws {
        for password in [false, true] {
            try await withFixture { element, ready, pid in
                let state = AXMeasurementState(element: CapturedAXElement(element))
                let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid, startedAt: 0), targetApp: nil, primaryTopY: nil)
                let port = AccessibilityCapturer(
                    executor: AXCaptureExecutor(focusOverride: { state.element }, secureInput: { state.isSecure }),
                    environment: { source }
                )
                let forced = TimedForcedStub()
                let coordinator = CaptureCoordinator(accessibility: port, forced: forced, present: { _, _ in })
                let task = Task { await coordinator.runCapture() }
                await self.waitUntil { FileManager.default.fileExists(atPath: ready.path + ".reading") }
                if password {
                    try Data().write(to: URL(fileURLWithPath: ready.path + ".password"))
                } else {
                    state.makeSecure()
                }
                let outcome = await task.value
                XCTAssertEqual(outcome, .skipped(password ? .passwordField : .secureInput))
                XCTAssertEqual(forced.calls, 0)
            }
        }
    }

    func testFocusChangeInsideSameAppDuringAXReadDoesNotCopy() async throws {
        try await withFixture { element, ready, pid in
            let state = AXMeasurementState(
                element: CapturedAXElement(element),
                alternate: CapturedAXElement(AXUIElementCreateApplication(pid))
            )
            let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid, startedAt: 0), targetApp: nil, primaryTopY: nil)
            let port = AccessibilityCapturer(executor: AXCaptureExecutor(focusOverride: { state.focus() }), environment: { source })
            let forced = TimedForcedStub()
            let coordinator = CaptureCoordinator(accessibility: port, forced: forced, present: { _, _ in })
            let task = Task { await coordinator.runCapture() }
            await self.waitUntil { FileManager.default.fileExists(atPath: ready.path + ".reading") }
            state.changeFocus()
            let outcome = await task.value
            XCTAssertEqual(outcome, .skipped(.captureUnavailable))
            XCTAssertEqual(forced.calls, 0)
        }
    }

    func testFocusChangeDuringSlowPasswordCheckNeverReadsOrCopies() async throws {
        try await withFixture(delay: 0, securityDelay: 300) { element, ready, pid in
            let state = AXMeasurementState(
                element: CapturedAXElement(element),
                alternate: CapturedAXElement(AXUIElementCreateApplication(pid))
            )
            let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid, startedAt: 0), targetApp: nil, primaryTopY: nil)
            let port = AccessibilityCapturer(executor: AXCaptureExecutor(focusOverride: { state.focus() }), environment: { source })
            let forced = TimedForcedStub()
            try? FileManager.default.removeItem(atPath: ready.path + ".checking")
            let coordinator = CaptureCoordinator(accessibility: port, forced: forced, present: { _, _ in })
            let task = Task { await coordinator.runCapture() }
            await self.waitUntil { FileManager.default.fileExists(atPath: ready.path + ".checking") }
            state.changeFocus()
            let outcome = await task.value
            XCTAssertEqual(outcome, .skipped(.captureUnavailable))
            XCTAssertEqual(forced.calls, 0)
        }
    }

    func testAXTimeoutFailsClosedWithoutClipboardFallback() async throws {
        try await withFixture(delay: 900) { element, _, pid in
            let fixed = CapturedAXElement(element)
            let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid, startedAt: 0), targetApp: nil, primaryTopY: nil)
            let port = AccessibilityCapturer(
                executor: AXCaptureExecutor(timeout: 0.05, focusOverride: { fixed }),
                environment: { source }
            )
            let forced = TimedForcedStub()
            let outcome = await CaptureCoordinator(accessibility: port, forced: forced, present: { _, _ in }).runCapture()
            XCTAssertEqual(outcome, .skipped(.captureUnavailable))
            XCTAssertEqual(forced.calls, 0)
        }
    }

    func testQueuedRequestRechecksSourceAndIntentBeforeStartingAX() async throws {
        try await withFixture(delay: 0) { element, _, pid in
            for sourceChanges in [false, true] {
                let state = AXMeasurementState(element: CapturedAXElement(element), blocksFirstFocus: true)
                defer { state.release() }
                let executor = AXCaptureExecutor(focusOverride: { state.focus() })
                let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid, startedAt: 0), targetApp: nil, primaryTopY: nil)
                @MainActor final class ValidityFlag { var value = true }
                var current = source
                let valid = ValidityFlag()
                let port = AccessibilityCapturer(executor: executor, environment: { current })
                let request = port.makeRequest(kind: .verification, isCurrent: { valid.value })
                let running = Task { await executor.perform(.eligibility, source: source, kind: .hotkey) }
                await self.waitUntil { state.started }
                let pending = Task { await request.read() }
                await self.waitUntil { executor.pendingWorkCount == 1 }
                if sourceChanges {
                    current = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid + 1, startedAt: 1), targetApp: nil, primaryTopY: nil)
                } else {
                    valid.value = false
                }
                state.release()
                _ = await running.value
                let eligibility = await pending.value
                guard case .denied(.unavailable) = eligibility else { return XCTFail("失效请求应拒绝读取") }
                XCTAssertEqual(state.focusCalls, 2)
            }
        }
    }

    func testExecutorCoalescesPendingWorkAndCancelsWithoutOverlappingIPC() async throws {
        try await withFixture(delay: 0) { element, _, pid in
            let state = AXMeasurementState(element: CapturedAXElement(element), blocksFirstFocus: true)
            defer { state.release() }
            let executor = AXCaptureExecutor(focusOverride: { state.focus() })
            let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid, startedAt: 0), targetApp: nil, primaryTopY: nil)
            let running = Task { await executor.perform(.eligibility, source: source, kind: .hotkey) }
            await self.waitUntil { state.started }
            let stale = Task { await executor.perform(.eligibility, source: source, kind: .verification) }
            await self.waitUntil { executor.pendingWorkCount == 1 }
            let cancelled = Task { await executor.perform(.eligibility, source: source, kind: .verification) }
            let staleResult = await stale.value
            XCTAssertNil(staleResult)
            cancelled.cancel()
            let cancelledResult = await cancelled.value
            XCTAssertNil(cancelledResult)
            XCTAssertEqual(executor.pendingWorkCount, 0)
            let latest = Task { await executor.perform(.eligibility, source: source, kind: .verification) }
            let hotkey = Task { await executor.perform(.eligibility, source: source, kind: .hotkey) }
            await self.waitUntil { executor.pendingWorkCount == 2 }
            for _ in 0..<100 { executor.prepare(source) }
            XCTAssertEqual(executor.pendingWorkCount, 3)
            XCTAssertEqual(state.focusCalls, 1)
            state.release()
            let firstResult = await running.value
            let lastResult = await latest.value
            let hotkeyResult = await hotkey.value
            XCTAssertEqual(firstResult?.eligibility, .eligible)
            XCTAssertEqual(lastResult?.eligibility, .eligible)
            XCTAssertEqual(hotkeyResult?.eligibility, .eligible)
            XCTAssertEqual(state.focusCalls, 6)
        }
    }

    private func withFixture(delay: Int = 300, securityDelay: Int = 0, _ body: @MainActor (AXUIElement, URL, pid_t) async throws -> Void) async throws {
        guard let executable = ProcessInfo.processInfo.environment["GLANCE_AX_FIXTURE_EXECUTABLE"] else {
            throw XCTSkip("通过 measure-capture-responsiveness.py 运行实际 AX 验证")
        }
        guard AXIsProcessTrusted() else { XCTFail("测试宿主必须已有辅助功能授权"); return }
        let ready = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [String(delay), ready.path, String(securityDelay)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning { process.terminate(); process.waitUntilExit() }
            for suffix in ["", ".reading", ".password", ".checking"] { try? FileManager.default.removeItem(atPath: ready.path + suffix) }
        }
        await waitUntil({ FileManager.default.fileExists(atPath: ready.path) }, timeout: 5)
        let element = try fixtureElement(pid: process.processIdentifier)
        try await body(element, ready, process.processIdentifier)
    }

    private func fixtureElement(pid: pid_t) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        var pending = [app]
        var visited = 0
        while !pending.isEmpty, visited < 40 {
            let element = pending.removeFirst()
            visited += 1
            var identifier: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &identifier)
            if identifier as? String == "capture-responsiveness-fixture" {
                AXUIElementSetMessagingTimeout(element, 0.6)
                return element
            }
            var children: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
               let children = children as? [AXUIElement] {
                pending.append(contentsOf: children)
            }
        }
        throw NSError(domain: "CaptureMeasurement", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "未找到固定 AX fixture 元素"])
    }
}

private final class TimedForcedStub: ForcedCapturePort {
    var calls = 0
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome { calls += 1; return ForcedCaptureOutcome(conclusion: .noText) }
}

private final class AXMeasurementState: @unchecked Sendable {
    let element: CapturedAXElement
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private let blocksFirstFocus: Bool
    private var secure = false
    private var calls = 0
    private var changed = false
    private let alternate: CapturedAXElement?
    init(element: CapturedAXElement, blocksFirstFocus: Bool = false, alternate: CapturedAXElement? = nil) {
        self.element = element; self.blocksFirstFocus = blocksFirstFocus; self.alternate = alternate
    }
    var isSecure: Bool { lock.withLock { secure } }
    var started: Bool { lock.withLock { calls > 0 } }
    var focusCalls: Int { lock.withLock { calls } }
    func makeSecure() { lock.withLock { secure = true } }
    func release() { gate.signal() }
    func changeFocus() { lock.withLock { changed = true } }
    func focus() -> CapturedAXElement {
        let count = lock.withLock { calls += 1; return calls }
        if blocksFirstFocus && count == 1 { _ = gate.wait(timeout: .now() + 5) }
        return lock.withLock { changed ? (alternate ?? element) : element }
    }
}

private struct AXMeasurementTranslation: TranslationPort {
    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        LLMStream { continuation in
            continuation.yield(.text("Fixed panel response"))
            continuation.finish()
        }
    }
    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        LLMStream { $0.finish() }
    }
}

@MainActor
final class CaptureFocusCompatibilityTests: XCTestCase {
    func testSourceAppCaptureDoesNotDependOnSystemFocusedApplication() async throws {
        let fixture = CaptureFocusFixture(systemAppStatus: .noValue)
        let (outcome, forced) = await capture(fixture)
        guard case .captured(let text) = outcome else {
            return XCTFail("来源 App 已固定且可读，系统 AXFocusedApplication 缺失不应变成未选中文字：\(outcome)")
        }
        XCTAssertEqual(text.text, "hello")
        XCTAssertEqual(text.method, .accessibility)
        XCTAssertEqual(forced.calls, 0)
    }

    func testNotImplementedFocusFallsBackToExplicitCopy() async throws {
        let fixture = CaptureFocusFixture(focusStatus: .notImplemented)
        let (outcome, forced) = await capture(fixture)
        XCTAssertEqual(outcome, .captured(CapturedText(text: "copied", method: .forced)))
        XCTAssertEqual(forced.calls, 1)
    }

    func testTransientFocusFailureDoesNotClaimNothingIsSelected() async {
        let (outcome, forced) = await capture(CaptureFocusFixture(focusStatus: .cannotComplete))
        XCTAssertEqual(outcome.retryHintMessage, "当前应用暂时无法取词，请重新选中后重试")
        XCTAssertEqual(forced.calls, 0)
    }

    func testNotImplementedSubroleAllowsKnownSelection() async {
        let (outcome, forced) = await capture(CaptureFocusFixture(subroleStatus: .notImplemented))
        guard case .captured(let text) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(text.text, "hello")
        XCTAssertEqual(forced.calls, 0)
    }

    func testNotImplementedSelectionFallsBackToExplicitCopy() async {
        let (outcome, forced) = await capture(CaptureFocusFixture(selectionStatus: .notImplemented))
        XCTAssertEqual(outcome, .captured(CapturedText(text: "copied", method: .forced)))
        XCTAssertEqual(forced.calls, 1)
    }

    func testPasswordFocusNeverReadsSelectionOrCopies() async {
        let (outcome, forced) = await capture(CaptureFocusFixture(subrole: "AXSecureTextField"))
        XCTAssertEqual(outcome, .skipped(.passwordField))
        XCTAssertEqual(forced.calls, 0)
    }

    func testUnresponsiveSubroleNeverFallsBackToCopy() async {
        let (outcome, forced) = await capture(CaptureFocusFixture(subroleStatus: .cannotComplete))
        XCTAssertEqual(outcome, .skipped(.captureUnavailable))
        XCTAssertEqual(forced.calls, 0)
    }

    func testFocusFromAnotherProcessNeverReadsOrCopies() async {
        let (outcome, forced) = await capture(CaptureFocusFixture(focusPID: 42421))
        XCTAssertEqual(outcome, .skipped(.captureUnavailable))
        XCTAssertEqual(forced.calls, 0)
    }

    func testEditableReadOnlyAndMarkerSelectionsReportReplaceability() async {
        let (editable, _) = await capture(CaptureFocusFixture(settable: true))
        guard case .captured(let editableText) = editable else { return XCTFail("\(editable)") }
        XCTAssertTrue(editableText.isReplaceable)
        XCTAssertEqual(editableText.selectedRange, CapturedTextRange(location: 0, length: 5))
        XCTAssertEqual(editableText.sourceIdentity, ProcessIdentity(pid: 42420, startedAt: 0))

        let (readOnly, _) = await capture(CaptureFocusFixture(role: "AXStaticText", settable: false))
        guard case .captured(let readOnlyText) = readOnly else { return XCTFail("\(readOnly)") }
        XCTAssertFalse(readOnlyText.isReplaceable)

        let (marker, _) = await capture(CaptureFocusFixture(
            targetApp: "com.google.Chrome", role: "AXWebArea",
            selectionStatus: .noValue, rangeLength: 0, markerText: "web selection",
            settable: true
        ))
        guard case .captured(let markerText) = marker else { return XCTFail("\(marker)") }
        XCTAssertEqual(markerText.text, "web selection")
        XCTAssertNil(markerText.selectedRange)
        XCTAssertFalse(markerText.isReplaceable)

        let (forcedOutcome, forced) = await capture(CaptureFocusFixture(focusStatus: .notImplemented))
        guard case .captured(let forcedText) = forcedOutcome else { return XCTFail("\(forcedOutcome)") }
        XCTAssertEqual(forced.calls, 1)
        XCTAssertTrue(forcedText.isReplaceable)
    }

    func testSelectionReadPerformsTwoFocusQueriesAndRejectsPostReadFocusOrSubroleChange() async throws {
        let pid: pid_t = 42420
        let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid, startedAt: 0),
                                          targetApp: "fixture", primaryTopY: nil)

        let normalProbe = SelectionReadProbe(pid: pid)
        let normalExecutor = AXCaptureExecutor(
            isTrusted: { true },
            secureInput: { false },
            attributeRead: { normalProbe.read($0, $1) }
        )
        let normalRaw = await normalExecutor.perform(.read, source: source, kind: .verification)
        let normalResult = try XCTUnwrap(normalRaw)
        XCTAssertEqual(normalResult.eligibility, .eligible)
        XCTAssertEqual(normalResult.selection?.text, "selected")
        XCTAssertEqual(normalProbe.focusQueries, 2)
        XCTAssertEqual(normalProbe.subroleQueries, 2)
        XCTAssertEqual(normalProbe.traceOrder, ["focus", "subrole", "selection", "focus", "subrole"])

        let focusChangedProbe = SelectionReadProbe(pid: pid, changeFocusAfterFirstQuery: true)
        let focusChangedExecutor = AXCaptureExecutor(
            focusOverride: { focusChangedProbe.nextFocusOverride() },
            isTrusted: { true },
            secureInput: { false },
            attributeRead: { focusChangedProbe.read($0, $1) }
        )
        let focusChangedRaw = await focusChangedExecutor.perform(.read, source: source, kind: .verification)
        let focusChangedResult = try XCTUnwrap(focusChangedRaw)
        XCTAssertEqual(focusChangedResult.eligibility, .denied(.unavailable))
        XCTAssertNil(focusChangedResult.selection)

        let postPasswordProbe = SelectionReadProbe(pid: pid, changeSubroleToPasswordOnSecondQuery: true)
        let postPasswordExecutor = AXCaptureExecutor(
            isTrusted: { true },
            secureInput: { false },
            attributeRead: { postPasswordProbe.read($0, $1) }
        )
        let postPasswordRaw = await postPasswordExecutor.perform(.read, source: source, kind: .verification)
        let postPasswordResult = try XCTUnwrap(postPasswordRaw)
        XCTAssertEqual(postPasswordResult.eligibility, .denied(.passwordField))
        XCTAssertNil(postPasswordResult.selection)
    }

    func testSelectionTimeoutAbortsImmediatelyWithoutCascadingAXCalls() async throws {
        let pid: pid_t = 42420
        let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: pid, startedAt: 0),
                                          targetApp: "fixture", primaryTopY: nil)
        let focusElement = CapturedAXElement(AXUIElementCreateApplication(pid))
        let calledAttributes = OSAllocatedUnfairLock(initialState: [String]())
        let executor = AXCaptureExecutor(
            focusOverride: { focusElement },
            isTrusted: { true },
            secureInput: { false },
            attributeRead: { _, name in
                let key = name as String
                calledAttributes.withLock { $0.append(key) }
                switch key {
                case kAXSubroleAttribute: return (.noValue, nil)
                case kAXRoleAttribute: return (.success, "AXTextArea" as CFString)
                case kAXSelectedTextRangeAttribute: return (.cannotComplete, nil)
                default: return (.success, "unexpected" as CFString)
                }
            }
        )
        let raw = await executor.perform(.read, source: source, kind: .verification)
        let result = try XCTUnwrap(raw)
        XCTAssertEqual(result.eligibility, .denied(.unavailable))
        XCTAssertNil(result.selection)
        let calls = calledAttributes.withLock { $0 }
        XCTAssertEqual(calls, [kAXSubroleAttribute, kAXRoleAttribute, kAXSelectedTextRangeAttribute])
    }

    private func capture(_ fixture: CaptureFocusFixture) async -> (CaptureOutcome, CompatibilityForcedPort) {
        let source = AXCaptureEnvironment(identity: ProcessIdentity(pid: fixture.pid, startedAt: 0),
                                          targetApp: fixture.targetApp, primaryTopY: nil)
        let executor: AXCaptureExecutor
        if fixture.settable != nil {
            executor = AXCaptureExecutor(
                isTrusted: { true },
                secureInput: { false },
                attributeRead: { fixture.read($0, $1) },
                attributeSettable: { fixture.isSettable($0, $1) },
                parameterizedAttributeRead: { fixture.readParameterized($0, $1, $2) }
            )
        } else {
            executor = AXCaptureExecutor(
                isTrusted: { true },
                secureInput: { false },
                attributeRead: { fixture.read($0, $1) },
                parameterizedAttributeRead: { fixture.readParameterized($0, $1, $2) }
            )
        }
        let port = AccessibilityCapturer(executor: executor, environment: { source }, isTrusted: { _ in true })
        let forced = CompatibilityForcedPort()
        return (await CaptureCoordinator(accessibility: port, forced: forced, present: { _, _ in }).runCapture(), forced)
    }
}

private final class CaptureFocusFixture: @unchecked Sendable {
    let pid: pid_t = 42420
    let targetApp: String
    let role: String
    let systemAppStatus: AXError
    let focusStatus: AXError
    let subroleStatus: AXError
    let subrole: String?
    let selectionStatus: AXError
    let rangeLength: Int?
    let markerText: String?
    let settable: Bool?
    let focusPID: pid_t

    init(targetApp: String = "fixture", role: String = "AXTextArea",
         systemAppStatus: AXError = .success, focusStatus: AXError = .success,
         subroleStatus: AXError = .success, subrole: String? = nil,
         selectionStatus: AXError = .success, rangeLength: Int? = nil,
         markerText: String? = nil, settable: Bool? = nil, focusPID: pid_t = 42420) {
        self.targetApp = targetApp
        self.role = role
        self.systemAppStatus = systemAppStatus
        self.focusStatus = focusStatus
        self.subroleStatus = subroleStatus
        self.subrole = subrole
        self.selectionStatus = selectionStatus
        self.rangeLength = rangeLength
        self.markerText = markerText
        self.settable = settable
        self.focusPID = focusPID
    }

    func read(_ element: AXUIElement, _ name: CFString) -> AccessibilitySelectionReader.AttributeRead {
        switch name as String {
        case kAXFocusedApplicationAttribute:
            return (systemAppStatus, systemAppStatus == .success ? AXUIElementCreateApplication(pid) : nil)
        case kAXFocusedUIElementAttribute:
            return (focusStatus, focusStatus == .success ? AXUIElementCreateApplication(focusPID) : nil)
        case kAXRoleAttribute: return (.success, role as CFString)
        case kAXSubroleAttribute: return (subroleStatus, subrole.map { $0 as CFString })
        case kAXSelectedTextAttribute: return (selectionStatus, selectionStatus == .success ? "hello" as CFString : nil)
        case kAXSelectedTextRangeAttribute:
            var range = CFRange(location: 0, length: rangeLength ?? (selectionStatus == .success ? 5 : 0))
            return (.success, AXValueCreate(.cfRange, &range))
        case "AXSelectedTextMarkerRange":
            guard markerText != nil else { return (.attributeUnsupported, nil) }
            return (.success, "marker" as CFString)
        default: return (.attributeUnsupported, nil)
        }
    }

    func readParameterized(_ element: AXUIElement, _ name: CFString, _ parameter: CFTypeRef) -> AccessibilitySelectionReader.AttributeRead {
        if name as String == "AXStringForTextMarkerRange", let markerText {
            return (.success, markerText as CFString)
        }
        return (.parameterizedAttributeUnsupported, nil)
    }

    func isSettable(_ element: AXUIElement, _ name: CFString) -> (status: AXError, settable: Bool) {
        (.success, settable ?? true)
    }
}

@MainActor
private final class CompatibilityForcedPort: ForcedCapturePort {
    var calls = 0
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome { calls += 1; return ForcedCaptureOutcome(conclusion: .text("copied")) }
}

private final class SelectionReadProbe: @unchecked Sendable {
    let pid: pid_t
    let changeFocusAfterFirstQuery: Bool
    let changeSubroleToPasswordOnSecondQuery: Bool
    private let lock = NSLock()
    private(set) var focusQueries = 0
    private(set) var subroleQueries = 0
    private(set) var traceOrder: [String] = []
    private var focusOverrideQueries = 0

    init(
        pid: pid_t,
        changeFocusAfterFirstQuery: Bool = false,
        changeSubroleToPasswordOnSecondQuery: Bool = false
    ) {
        self.pid = pid
        self.changeFocusAfterFirstQuery = changeFocusAfterFirstQuery
        self.changeSubroleToPasswordOnSecondQuery = changeSubroleToPasswordOnSecondQuery
    }

    func nextFocusOverride() -> CapturedAXElement? {
        let index = lock.withLock {
            focusOverrideQueries += 1
            return focusOverrideQueries
        }
        let element = (changeFocusAfterFirstQuery && index > 1)
            ? AXUIElementCreateSystemWide()
            : AXUIElementCreateApplication(pid)
        return CapturedAXElement(element)
    }

    func read(_ element: AXUIElement, _ name: CFString) -> AccessibilitySelectionReader.AttributeRead {
        switch name as String {
        case kAXFocusedUIElementAttribute:
            lock.withLock {
                focusQueries += 1
                traceOrder.append("focus")
            }
            return (.success, AXUIElementCreateApplication(pid))
        case kAXSubroleAttribute:
            let step = lock.withLock {
                subroleQueries += 1
                traceOrder.append("subrole")
                return subroleQueries
            }
            let subrole = (changeSubroleToPasswordOnSecondQuery && step > 1)
                ? "AXSecureTextField"
                : "AXStandardWindow"
            return (.success, subrole as CFString)
        case kAXRoleAttribute:
            return (.success, "AXTextArea" as CFString)
        case kAXSelectedTextAttribute:
            lock.withLock { traceOrder.append("selection") }
            return (.success, "selected" as CFString)
        case kAXSelectedTextRangeAttribute:
            var range = CFRange(location: 0, length: 8)
            return (.success, AXValueCreate(.cfRange, &range))
        default:
            return (.attributeUnsupported, nil)
        }
    }
}
