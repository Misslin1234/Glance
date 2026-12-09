import ApplicationServices
import os
import XCTest
@testable import Glance

@MainActor
final class CapturePipelineTests: XCTestCase {
    private var accessibility: MockAccessibilityPort!
    private var forced: MockForcedPort!

    override func setUp() async throws {
        try await super.setUp()
        accessibility = MockAccessibilityPort()
        forced = MockForcedPort()
    }

    /// 中途窗（工单 #50）：首查允许，AX 读取期间安全输入开启（如用户开始输
    /// 密码）、读取落空——复查门禁否决，强制取词绝不被调用。
    func testSecureInputDuringReadBlocksForcedCapture() async {
        accessibility.selection = nil
        accessibility.readSideEffect = { [weak accessibility] in
            accessibility?.secureInput = true
        }
        let outcome = await runCapture()
        XCTAssertEqual(outcome, .skipped(.secureInput))
        XCTAssertEqual(forced.captureCallCount, 0, "复查否决即收场，绝不模拟 ⌘C")
    }

    /// 门禁否决 → 取词结论的完整映射（工单 #49）：三种否决都不读、不碰剪贴板。
    /// 检查顺序与短路已由 ReadEligibilityTests 盖住，这里只钉管线一侧行为。
    func testDenialMapsToOutcome() async {
        let cases: [(trusted: Bool, secureInput: Bool, focusedIsSecure: Bool, expected: CaptureOutcome)] = [
            (false, false, false, .failed(.accessibilityPermission)),
            (true, true, false, .skipped(.secureInput)),
            (true, false, true, .skipped(.passwordField)),
        ]
        for c in cases {
            accessibility.trusted = c.trusted
            accessibility.secureInput = c.secureInput
            accessibility.focusedIsSecure = c.focusedIsSecure
            let outcome = await runCapture()
            XCTAssertEqual(outcome, c.expected)
            XCTAssertEqual(accessibility.readSelectedTextCallCount, 0)
            XCTAssertEqual(forced.captureCallCount, 0)
        }
    }

    /// 无障碍路径读到选区：成功，且不触碰剪贴板（强制取词不被调用）。
    func testAccessibilityHitSkipsForcedCapture() async {
        accessibility.selection = CapturedSelection(text: "  hello  ", frame: nil)
        let outcome = await runCapture()
        XCTAssertEqual(outcome, .captured(CapturedText(text: "hello", method: .accessibility)))
        XCTAssertEqual(forced.captureCallCount, 0)
    }

    /// 选区屏幕矩形随文本一起透传（译文面板贴选区弹出的依据）。
    func testSelectionFrameIsPassedThrough() async {
        accessibility.selection = CapturedSelection(text: "hello", frame: NSRect(x: 40, y: 60, width: 80, height: 16))
        let outcome = await runCapture()
        XCTAssertEqual(
            outcome,
            .captured(CapturedText(text: "hello", method: .accessibility, frame: NSRect(x: 40, y: 60, width: 80, height: 16)))
        )
    }

    func testReplacementTargetMetadataIsPassedThrough() async {
        let element = CapturedAXElement(AXUIElementCreateApplication(42))
        let identity = ProcessIdentity(pid: 42, startedAt: 1_700_000_000)
        accessibility.selection = CapturedSelection(
            text: "hello", frame: nil, sourcePID: 42, sourceIdentity: identity,
            sourceElement: element,
            selectedRange: CapturedTextRange(location: 3, length: 5),
            isReplaceable: false
        )
        let outcome = await runCapture()
        XCTAssertEqual(
            outcome,
            .captured(CapturedText(
                text: "hello", method: .accessibility, sourcePID: 42,
                sourceIdentity: identity,
                sourceElement: element,
                selectedRange: CapturedTextRange(location: 3, length: 5),
                isReplaceable: false
            ))
        )
    }

    /// 全空白选区即使带坐标也按无选区处理。
    func testWhitespaceOnlySelectionWithFrameIsNoSelection() async {
        accessibility.selection = CapturedSelection(text: " \n ", frame: NSRect(x: 40, y: 60, width: 80, height: 16))
        let outcome = await runCapture()
        XCTAssertEqual(outcome, .skipped(.noSelection))
    }

    func testAccessibilityMissFallsBackToForced() async {
        let identity = ProcessIdentity(pid: 77, startedAt: 1_700_000_123)
        accessibility.sourceIdentity = identity
        accessibility.selection = nil
        forced.outcome = ForcedCaptureOutcome(
            conclusion: .text("  world\n"),
            sourcePID: 77,
            sourceIdentity: identity
        )
        let outcome = await runCapture()
        XCTAssertEqual(
            outcome,
            .captured(CapturedText(
                text: "world", method: .forced, sourcePID: 77, sourceIdentity: identity
            ))
        )
        XCTAssertEqual(forced.captureCallCount, 1)
        XCTAssertEqual(forced.lastExpectedSource, identity)
    }

    func testForcedCaptureAbortsWithoutClipboardTouchOrSyntheticCopyWhenTargetDrifts() async {
        let expected = ProcessIdentity(pid: 77, startedAt: 1_700_000_123)
        let drifted = ProcessIdentity(pid: 88, startedAt: 1_700_000_456)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("secret", forType: .string)
        let baselineCount = board.changeCount
        var copyPIDs: [pid_t] = []
        let realForced = ForcedCapturer(
            config: .init(pollInterval: 0.001, maxPollCount: 5),
            pasteboard: board,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { ForcedCapturer.TargetProcess(pid: drifted.pid, identity: drifted) },
            copySelection: { pid in
                copyPIDs.append(pid)
                return true
            }
        )
        accessibility.sourceIdentity = expected
        accessibility.selection = nil
        let outcome = await CaptureCoordinator(accessibility: accessibility, forced: realForced, present: { _, _ in }).runCapture()
        XCTAssertEqual(outcome, .skipped(.captureUnavailable))
        XCTAssertTrue(copyPIDs.isEmpty, "焦点已漂移到其他进程时绝不发送合成 ⌘C")
        XCTAssertEqual(board.changeCount, baselineCount, "漂移发生在借用前时不触碰剪贴板")
        XCTAssertEqual(board.string(forType: .string), "secret")
    }

    /// 两级都拿不到内容：按「无选区」跳过，不算错误。
    func testNothingSelectedReportsNoSelection() async {
        accessibility.selection = nil
        forced.conclusion = .noText
        let outcome = await runCapture()
        XCTAssertEqual(outcome, .skipped(.noSelection))
    }

    /// 可识别的剪贴板冲突（工单 #46）：按冲突原因跳过，交给 #45 的热键重试提示。
    func testClipboardConflictSkipsWithConflictReason() async {
        accessibility.selection = nil
        forced.conclusion = .clipboardConflict
        let outcome = await runCapture()
        XCTAssertEqual(outcome, .skipped(.clipboardConflict))
    }

    /// 取到的全是空白：视为无选区。AX 路径已成功（非 nil），不必再动剪贴板。
    func testWhitespaceOnlySelectionIsNoSelection() async {
        accessibility.selection = CapturedSelection(text: " \n ", frame: nil)
        let outcome = await runCapture()
        XCTAssertEqual(outcome, .skipped(.noSelection))
        XCTAssertEqual(forced.captureCallCount, 0)
    }

    private func runCapture() async -> CaptureOutcome {
        await CaptureCoordinator(accessibility: accessibility, forced: forced, present: { _, _ in }).runCapture()
    }

    func testBusyClipboardLoanIsReportedAsRetryableSkip() async {
        accessibility.selection = nil
        forced.conclusion = .clipboardBusy
        let outcome = await runCapture()
        XCTAssertEqual(outcome, .skipped(.clipboardBusy))
        XCTAssertEqual(outcome.retryHintMessage, "正在完成剪贴板操作，请稍后按取词快捷键重试")
    }

    func testHotkeyFallbackAfterVerifiedAXReadSkipsThirdEligibilityIPC() async {
        let pid: pid_t = 42421
        let source = AXCaptureEnvironment(
            identity: ProcessIdentity(pid: pid, startedAt: 1_700_000_000),
            targetApp: "dev.lin.Glance.test",
            primaryTopY: nil
        )
        let focus = CapturedAXElement(AXUIElementCreateApplication(pid))
        let subroleCalls = OSAllocatedUnfairLock(initialState: 0)
        let executor = AXCaptureExecutor(
            focusOverride: { focus },
            isTrusted: { true },
            secureInput: { false },
            attributeRead: { _, name in
                switch name as String {
                case kAXSubroleAttribute:
                    subroleCalls.withLock { $0 += 1 }
                    return (.noValue, nil)
                case kAXRoleAttribute:
                    return (.success, "AXTextArea" as CFString)
                default:
                    return (.noValue, nil)
                }
            }
        )
        let port = AccessibilityCapturer(
            executor: executor,
            environment: { source },
            isTrusted: { _ in true }
        )
        forced.outcome = ForcedCaptureOutcome(
            conclusion: .text("fallback text"),
            sourcePID: pid,
            sourceIdentity: source.identity
        )
        let outcome = await CaptureCoordinator(accessibility: port, forced: forced, present: { _, _ in }).runCapture()
        XCTAssertEqual(
            outcome,
            .captured(CapturedText(
                text: "fallback text", method: .forced, sourcePID: pid, sourceIdentity: source.identity
            ))
        )
        XCTAssertEqual(forced.captureCallCount, 1)
        XCTAssertEqual(subroleCalls.withLock { $0 }, 3, "只应执行初次资格 + 读前/读后复核，不再发第三次跨进程资格 IPC")
    }

    func testPerformIfEligibleWithVerifiedMissingReadSkipsExtraEligibilityAndEnforcesSyncDenials() async {
        @MainActor final class ValidityFlag { var value = true }
        let reader = VerifiedReadAXPort()
        let request = reader.makeRequest(kind: .hotkey, isCurrent: { true })
        let readResult = await request.read()
        guard case .missing(let eligibilityVerified) = readResult else { return XCTFail("expected .missing") }
        XCTAssertTrue(eligibilityVerified)
        XCTAssertEqual(reader.eligibilityCalls, 1)

        let performed = await request.performIfEligible(eligibilityAlreadyVerified: eligibilityVerified) { "copied" }
        guard case .performed("copied") = performed else { return XCTFail("expected .performed") }
        XCTAssertEqual(reader.eligibilityCalls, 1, "已验证读落空后不再重跑异步资格检查")

        let rechecked = await request.performIfEligible(eligibilityAlreadyVerified: false) { "rechecked" }
        guard case .performed("rechecked") = rechecked else { return XCTFail("expected .performed") }
        XCTAssertEqual(reader.eligibilityCalls, 2, "未验证读落空时须补做异步资格检查")

        let denials: [(mutate: (VerifiedReadAXPort, ValidityFlag) -> Void, expected: ReadEligibility.Denial)] = [
            ({ port, _ in port.secureInput = true }, .secureInput),
            ({ port, _ in port.trusted = false }, .untrusted),
            ({ _, valid in valid.value = false }, .unavailable),
        ]
        for item in denials {
            let port = VerifiedReadAXPort()
            let valid = ValidityFlag()
            let req = port.makeRequest(kind: .hotkey, isCurrent: { valid.value })
            guard case .missing(let verified) = await req.read() else { return XCTFail("expected .missing") }
            XCTAssertTrue(verified)
            item.mutate(port, valid)
            var called = false
            let result = await req.performIfEligible(eligibilityAlreadyVerified: verified) {
                called = true
                return "never"
            }
            XCTAssertFalse(called)
            guard case .denied(let denial) = result else { return XCTFail("expected .denied") }
            XCTAssertEqual(denial, item.expected)
            XCTAssertEqual(port.eligibilityCalls, 1)
        }
    }
}

@MainActor
private final class VerifiedReadAXPort: TestAccessibilityCaptureAdapter {
    var sourceIdentity: ProcessIdentity? = ProcessIdentity(pid: 91, startedAt: 1)
    var trusted = true
    var secureInput = false
    var eligibilityCalls = 0

    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { trusted }
    func isSecureInputEnabled() -> Bool { secureInput }
    func focusedFieldIsSecure() async -> Bool { false }
    func readEligibility(promptIfNeeded: Bool) async -> ReadEligibility {
        eligibilityCalls += 1
        return .eligible
    }
    func readSelectedText() async -> CapturedSelection? { nil }
    func readSelection(attempt: Int) async -> AccessibilityCaptureRequest.SelectionResult {
        .missing(eligibilityVerified: true)
    }
}

/// 无障碍端口替身：记录调用，返回预设值。
@MainActor
private final class MockAccessibilityPort: TestAccessibilityCaptureAdapter {
    var sourceIdentity: ProcessIdentity? = ProcessIdentity(pid: 0, startedAt: 0)
    var trusted = true
    var secureInput = false
    var focusedIsSecure = false
    var selection: CapturedSelection?
    var readSelectedTextCallCount = 0
    /// 读取开始时执行（工单 #50 测试）：模拟读取期间安全状态翻转。
    var readSideEffect: (() -> Void)?

    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { trusted }
    func isSecureInputEnabled() -> Bool { secureInput }
    func focusedFieldIsSecure() -> Bool { focusedIsSecure }
    func readSelectedText() async -> CapturedSelection? {
        readSideEffect?()
        readSelectedTextCallCount += 1
        return selection
    }
}

/// 强制取词端口替身。
@MainActor
private final class MockForcedPort: ForcedCapturePort {
    var conclusion: ForcedCaptureConclusion = .noText
    var outcome: ForcedCaptureOutcome?
    var lastExpectedSource: ProcessIdentity?
    var captureCallCount = 0

    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome {
        captureCallCount += 1
        lastExpectedSource = expectedSource
        return outcome ?? ForcedCaptureOutcome(conclusion: conclusion)
    }
}
