import XCTest
@testable import Glance

/// 读取资格门禁（工单 #49）：检查顺序、短路、全部结果与 promptIfNeeded 透传——
/// 自动验证与取词管线共用的唯一守卫判定。
@MainActor
final class ReadEligibilityTests: XCTestCase {
    private var port: CountingAccessibilityPort!

    override func setUp() async throws {
        try await super.setUp()
        port = CountingAccessibilityPort()
    }

    /// 全项通过：eligible，且三项检查都执行。
    func testEligibleWhenAllChecksPass() async {
        let result = await port.readEligibility(promptIfNeeded: false)
        XCTAssertEqual(result, .eligible)
        XCTAssertEqual(port.secureInputCallCount, 1)
        XCTAssertEqual(port.focusedFieldCallCount, 1)
    }

    /// 未授权：即短路，后两项检查不再执行。
    func testUntrustedDeniesAndShortCircuits() async {
        port.trusted = false
        let result = await port.readEligibility(promptIfNeeded: true)
        XCTAssertEqual(result, .denied(.untrusted))
        XCTAssertEqual(port.secureInputCallCount, 0, "未授权即短路，不再查安全输入")
        XCTAssertEqual(port.focusedFieldCallCount, 0, "也不再查密码框")
    }

    /// 安全输入：先于密码框检查，即短路。
    func testSecureInputDeniesBeforePasswordFieldCheck() async {
        port.secureInput = true
        let result = await port.readEligibility(promptIfNeeded: false)
        XCTAssertEqual(result, .denied(.secureInput))
        XCTAssertEqual(port.focusedFieldCallCount, 0, "安全输入即短路，不再查密码框")
    }

    /// 密码框：最后一项否决。
    func testPasswordFieldDenies() async {
        port.focusedIsSecure = true
        let result = await port.readEligibility(promptIfNeeded: false)
        XCTAssertEqual(result, .denied(.passwordField))
    }

    /// promptIfNeeded 原样透传：授权提示与否是调用方唯一的自选差异。
    func testPromptIfNeededIsPassedThrough() async {
        _ = await port.readEligibility(promptIfNeeded: true)
        XCTAssertEqual(port.promptFlags, [true])
        _ = await port.readEligibility(promptIfNeeded: false)
        XCTAssertEqual(port.promptFlags, [true, false])
    }
}

/// 计数替身：记录三项检查的调用次数与 promptIfNeeded 透传。
@MainActor
private final class CountingAccessibilityPort: TestAccessibilityCaptureAdapter {
    var trusted = true
    var secureInput = false
    var focusedIsSecure = false
    var promptFlags: [Bool] = []
    var secureInputCallCount = 0
    var focusedFieldCallCount = 0

    func isProcessTrusted(promptIfNeeded: Bool) -> Bool {
        promptFlags.append(promptIfNeeded)
        return trusted
    }

    func isSecureInputEnabled() -> Bool {
        secureInputCallCount += 1
        return secureInput
    }

    func focusedFieldIsSecure() -> Bool {
        focusedFieldCallCount += 1
        return focusedIsSecure
    }

    func readSelectedText() async -> CapturedSelection? { nil }
}

/// 内存 adapter 也必须先固定来源，再创建与生产相同的请求；不能自行跳过失效检查。
@MainActor
protocol TestAccessibilityCaptureAdapter: AccessibilityCapturePort {
    var sourceIdentity: ProcessIdentity? { get }
    func isProcessTrusted(promptIfNeeded: Bool) -> Bool
    func isSecureInputEnabled() -> Bool
    func focusedFieldIsSecure() async -> Bool
    func readEligibility(promptIfNeeded: Bool) async -> ReadEligibility
    func readSelectedText() async -> CapturedSelection?
    func readSelectedText(attempt: Int) async -> CapturedSelection?
    func readSelection(attempt: Int) async -> AccessibilityCaptureRequest.SelectionResult
}

extension TestAccessibilityCaptureAdapter {
    var sourceIdentity: ProcessIdentity? { ProcessIdentity(pid: 0, startedAt: 0) }

    func readEligibility(promptIfNeeded: Bool) async -> ReadEligibility {
        guard isProcessTrusted(promptIfNeeded: promptIfNeeded) else { return .denied(.untrusted) }
        guard !isSecureInputEnabled() else { return .denied(.secureInput) }
        guard await !focusedFieldIsSecure() else { return .denied(.passwordField) }
        return .eligible
    }

    func readSelectedText(attempt: Int) async -> CapturedSelection? {
        await readSelectedText()
    }

    func readSelection(attempt: Int) async -> AccessibilityCaptureRequest.SelectionResult {
        guard let selection = await readSelectedText(attempt: attempt) else {
            return .missing(eligibilityVerified: false)
        }
        return .selected(selection)
    }

    func makeRequest(kind: AXWorkKind, isCurrent: @escaping @MainActor () -> Bool) -> AccessibilityCaptureRequest {
        let context = AccessibilityCaptureRequest.Context(
            source: sourceIdentity,
            currentSource: { self.sourceIdentity },
            intentIsCurrent: isCurrent
        )
        return AccessibilityCaptureRequest(
            context: context,
            isTrusted: { self.isProcessTrusted(promptIfNeeded: $0) },
            isSecureInput: { self.isSecureInputEnabled() },
            checkEligibility: { await self.readEligibility(promptIfNeeded: $0) },
            fetchSelection: { await self.readSelection(attempt: $0) }
        )
    }

    func prepareAccessibilityTree() {}
}


/// 生产和替身穿过相同请求 interface，核对失效、验证预热与降级启动纪律。
@MainActor
final class AccessibilityCaptureRequestTests: XCTestCase {
    func testFixedSourceRejectsAnotherProcessPIDReuseAndMissingSource() async {
        for replacement: ProcessIdentity? in [ProcessIdentity(pid: 2, startedAt: 1),
                                               ProcessIdentity(pid: 1, startedAt: 2), nil] {
            let adapter = RequestAXAdapter()
            let request = adapter.makeRequest(kind: .hotkey, isCurrent: { true })
            adapter.sourceIdentity = replacement
            let forced = RequestForcedAdapter()
            let result = await CaptureCoordinator(accessibility: adapter, forced: forced, present: { _, _ in }).runCapture(request: request)
            XCTAssertEqual(result, .skipped(.captureUnavailable))
            XCTAssertFalse(request.isCurrent)
            XCTAssertEqual(adapter.reads, 0)
            XCTAssertEqual(forced.calls, 0)
        }
        let adapter = RequestAXAdapter()
        adapter.sourceIdentity = nil
        let request = adapter.makeRequest(kind: .hotkey, isCurrent: { true })
        XCTAssertFalse(request.isCurrent, "无法固定来源时不能创建有效请求")
    }

    func testIntentInvalidatedDuringEligibilityDoesNotReadOrPrewarm() async {
        @MainActor final class ValidityFlag { var value = true }
        let adapter = RequestAXAdapter()
        let valid = ValidityFlag()
        var pending: CheckedContinuation<Void, Never>?
        adapter.beforeEligibility = { await withCheckedContinuation { pending = $0 } }
        let request = adapter.makeRequest(kind: .verification, isCurrent: { valid.value })
        let preWarm = RequestPreWarm()
        let task = Task { await request.verify(preWarm: preWarm) }
        await waitUntil { pending != nil }
        valid.value = false
        pending?.resume()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(adapter.reads, 0)
        XCTAssertEqual(preWarm.calls, 0)
    }

    func testSourceChangesDuringReadCannotStartFallback() async {
        for replacement in [ProcessIdentity(pid: 2, startedAt: 1), ProcessIdentity(pid: 1, startedAt: 2)] {
            let adapter = RequestAXAdapter()
            var pending: CheckedContinuation<Void, Never>?
            adapter.beforeRead = { await withCheckedContinuation { pending = $0 } }
            let request = adapter.makeRequest(kind: .hotkey, isCurrent: { true })
            let forced = RequestForcedAdapter()
            let coordinator = CaptureCoordinator(accessibility: adapter, forced: forced, present: { _, _ in })
            let task = Task { await coordinator.runCapture(request: request) }
            await waitUntil { pending != nil }
            adapter.sourceIdentity = replacement
            pending?.resume()
            let result = await task.value
            XCTAssertEqual(result, .skipped(.captureUnavailable))
            XCTAssertEqual(forced.calls, 0)
        }
    }

    func testVerificationDefersPrewarmUntilSelectionConfirmedAndRejectsSourceChangedByRead() async {
        let adapter = RequestAXAdapter()
        var events: [String] = []
        adapter.beforeEligibility = { events.append("eligibility") }
        adapter.beforeRead = { [weak adapter] in
            events.append("read")
            adapter?.sourceIdentity = ProcessIdentity(pid: 2, startedAt: 1)
        }
        let preWarm = RequestPreWarm(onPreWarm: { events.append("prewarm") })
        let request = adapter.makeRequest(kind: .verification, isCurrent: { true })
        let result = await request.verify(preWarm: preWarm)
        XCTAssertNil(result)
        XCTAssertEqual(events, ["eligibility", "read"])
        XCTAssertEqual(adapter.reads, 1)
        XCTAssertEqual(preWarm.calls, 0, "未确认到有效选区前不应预热网络")
        XCTAssertTrue(adapter.promptFlags.allSatisfy { !$0 }, "验证不能主动拉起权限引导")
    }

    func testVerificationRechecksEligibilityOnRetryAttemptsAndPrewarmsOnlyOnHit() async {
        let adapter = RequestAXAdapter()
        var events: [String] = []
        adapter.beforeEligibility = { events.append("eligibility") }
        adapter.beforeRead = { [weak adapter] in
            events.append("read")
            if adapter?.reads == 2 {
                adapter?.selection = CapturedSelection(text: "retry hit", frame: nil)
            }
        }
        let preWarm = RequestPreWarm(onPreWarm: { events.append("prewarm") })
        let request = adapter.makeRequest(kind: .verification, isCurrent: { true })
        let result = await request.verify(preWarm: preWarm)
        XCTAssertEqual(result?.text, "retry hit")
        XCTAssertEqual(events, ["eligibility", "read", "eligibility", "read", "prewarm"])
        XCTAssertEqual(adapter.reads, 2)
        XCTAssertEqual(preWarm.calls, 1)
        XCTAssertEqual(adapter.promptFlags, [false, false])
    }

    func testFallbackRechecksPasswordFieldAfterSelectionMiss() async {
        let adapter = RequestAXAdapter()
        adapter.beforeRead = { [weak adapter] in adapter?.eligibility = .denied(.passwordField) }
        let forced = RequestForcedAdapter()
        let result = await CaptureCoordinator(accessibility: adapter, forced: forced, present: { _, _ in }).runCapture()
        XCTAssertEqual(result, .skipped(.passwordField))
        XCTAssertEqual(forced.calls, 0)
    }

    func testInvalidationDuringFinalEligibilityCheckCannotStartCopy() async {
        @MainActor final class ValidityFlag { var value = true }
        let adapter = RequestAXAdapter()
        let valid = ValidityFlag()
        var checks = 0
        var pending: CheckedContinuation<Void, Never>?
        adapter.beforeEligibility = {
            checks += 1
            if checks == 2 { await withCheckedContinuation { pending = $0 } }
        }
        let request = adapter.makeRequest(kind: .hotkey, isCurrent: { valid.value })
        let forced = RequestForcedAdapter()
        let coordinator = CaptureCoordinator(accessibility: adapter, forced: forced, present: { _, _ in })
        let task = Task { await coordinator.runCapture(request: request) }
        await waitUntil { pending != nil }
        valid.value = false
        pending?.resume()
        let result = await task.value
        XCTAssertEqual(result, .skipped(.captureUnavailable))
        XCTAssertEqual(forced.calls, 0)
    }

    func testStartedFallbackFinishesEvenAfterIntentInvalidation() async {
        @MainActor final class ValidityFlag { var value = true }
        let adapter = RequestAXAdapter()
        let valid = ValidityFlag()
        let request = adapter.makeRequest(kind: .hotkey, isCurrent: { valid.value })
        var pending: CheckedContinuation<Void, Never>?
        let task = Task {
            await request.performIfEligible {
                await withCheckedContinuation { pending = $0 }
                return 42
            }
        }
        await waitUntil { pending != nil }
        valid.value = false
        pending?.resume()
        let result = await task.value
        guard case .performed(42) = result else { return XCTFail("已启动的事务必须保留收尾结果") }
        XCTAssertFalse(request.isCurrent, "事务完成不代表旧结果还能呈现")
    }

    func testCancelledVerificationDiscardsPendingSelectionAndDoesNotRetry() async {
        let adapter = RequestAXAdapter()
        adapter.selection = CapturedSelection(text: "late text", frame: nil)
        var pending: CheckedContinuation<Void, Never>?
        adapter.beforeRead = { await withCheckedContinuation { pending = $0 } }
        let request = adapter.makeRequest(kind: .verification, isCurrent: { true })
        let task = Task { await request.verify(preWarm: RequestPreWarm()) }
        await waitUntil { pending != nil }
        task.cancel()
        pending?.resume()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(adapter.reads, 1)
    }
}

@MainActor
private final class RequestAXAdapter: TestAccessibilityCaptureAdapter {
    var sourceIdentity: ProcessIdentity? = ProcessIdentity(pid: 1, startedAt: 1)
    var eligibility: ReadEligibility = .eligible
    var selection: CapturedSelection?
    var beforeEligibility: (() async -> Void)?
    var beforeRead: (() async -> Void)?
    var reads = 0
    var promptFlags: [Bool] = []

    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { true }
    func isSecureInputEnabled() -> Bool { false }
    func focusedFieldIsSecure() -> Bool { false }
    func readEligibility(promptIfNeeded: Bool) async -> ReadEligibility {
        promptFlags.append(promptIfNeeded)
        await beforeEligibility?()
        return eligibility
    }
    func readSelectedText() async -> CapturedSelection? {
        reads += 1
        await beforeRead?()
        return selection
    }
}

@MainActor
private final class RequestForcedAdapter: ForcedCapturePort {
    var calls = 0
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome { calls += 1; return ForcedCaptureOutcome(conclusion: .noText) }
}

@MainActor
private final class RequestPreWarm: ConnectionPreWarmPort {
    var calls = 0
    private let onPreWarm: () -> Void
    init(onPreWarm: @escaping () -> Void = {}) { self.onPreWarm = onPreWarm }
    func preWarm() { calls += 1; onPreWarm() }
}
