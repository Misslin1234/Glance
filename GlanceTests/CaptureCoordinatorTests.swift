import AppKit
import XCTest
@testable import Glance

@MainActor
final class CaptureCoordinatorTests: XCTestCase {
    private static let deterministicTarget = ForcedCapturer.TargetProcess(
        pid: 4242,
        identity: ProcessIdentity(pid: 4242, startedAt: 1)
    )

    func testInvalidatedDuringAXWaitNeverStartsClipboardFallback() async {
        for disable in [false, true] {
            let ax = PausedCaptureAX()
            let forced = ImmediateCountingForced()
            var enabled = true
            let capture = CaptureCoordinator(accessibility: ax, forced: forced, isEnabled: { enabled }) { _, _ in }
            capture.capture()
            await waitUntil { ax.isReading }
            if disable {
                enabled = false
            } else {
                capture.presentVerified(CapturedText(text: "new intent", method: .accessibility))
            }
            ax.finish()
            await capture.awaitSettled()
            XCTAssertEqual(forced.calls, 0, "AX 等待中作废后，不能再开始借用剪贴板")
            XCTAssertFalse(capture.isCapturing)
        }
    }

    func testRepeatedHotkeysAreIgnoredUntilCaptureFinishes() async {
        let ax = CaptureAXStub()
        let forced = SuspendedForcedCapture()
        var results: [CaptureOutcome] = []
        let capture = CaptureCoordinator(accessibility: ax, forced: forced) { outcome, _ in
            results.append(outcome)
        }
        let hotkey = HotkeyCoordinator(capture: capture)
        hotkey.handleTrigger()
        hotkey.handleTrigger() // 尚未进入异步任务也算忙
        await waitUntil { forced.calls == 1 }
        hotkey.handleTrigger()
        XCTAssertEqual(ax.reads, 1)
        XCTAssertTrue(capture.isCapturing)
        forced.finish("first")
        await waitUntil { !capture.isCapturing }
        XCTAssertEqual(results, [.captured(CapturedText(text: "first", method: .forced))])
        XCTAssertEqual(forced.calls, 1, "忙时热键不排队、不作废当前结果")

        hotkey.handleTrigger()
        await waitUntil { forced.calls == 2 }
        forced.finish("second")
        await waitUntil { results.count == 2 }
        XCTAssertEqual(results.last, .captured(CapturedText(text: "second", method: .forced)))
    }

    func testBothEntrypointsShareBusyStateAndVerifiedTextSupersedesOldOutcome() async {
        // 旧取词无论成功或无选区，都不能覆盖较新的提示条结果。
        for oldText: String? in ["old", nil] {
            let ax = CaptureAXStub()
            let forced = SuspendedForcedCapture()
            let bar = CaptureHintStub()
            var results: [CaptureOutcome] = []
            var actions: [HintAction] = []
            let arbiter = IntentArbiter()
            let capture = CaptureCoordinator(accessibility: ax, forced: forced, arbiter: arbiter) { outcome, action in
                results.append(outcome)
                actions.append(action)
            }
            let hotkey = HotkeyCoordinator(capture: capture)
            let hint = HintBarCoordinator(accessibility: ax, capture: capture, hintBar: bar,
                                          arbiter: arbiter, preWarm: CapturePreWarmStub())
            // 热键先占用，提示条无已验证文本时不触发取词。
            hint.perform(.translate)
            XCTAssertFalse(capture.isCapturing)
            hotkey.handleTrigger()
            await waitUntil { forced.calls == 1 }
            ax.selection = CapturedSelection(text: "new selection", frame: nil)
            hint.globalMouseDown(at: CGPoint(x: 20, y: 20), clickCount: 1, shiftModified: true)
            hint.globalMouseUp(at: CGPoint(x: 21, y: 20))
            await hint.awaitSettled()
            XCTAssertTrue(bar.isShown)
            hint.perform(.explain)
            XCTAssertEqual(results, [.captured(CapturedText(text: "new selection", method: .accessibility))])
            XCTAssertEqual(actions, [.explain])
            XCTAssertTrue(capture.isCapturing, "旧事务恢复前不能解除占用")
            hotkey.handleTrigger()
            XCTAssertEqual(forced.calls, 1)
            forced.finish(oldText)
            await waitUntil { !capture.isCapturing }
            XCTAssertFalse(forced.wasCancelled, "新结果不应中断旧剪贴板恢复")
            XCTAssertEqual(results.count, 1, "旧成功或无选区结果都不得弹出")
        }
    }

    func testDisabledSkipsNewRequestsAndLatePresentation() async {
        let ax = CaptureAXStub()
        let forced = SuspendedForcedCapture()
        var enabled = false
        var results: [CaptureOutcome] = []
        let capture = CaptureCoordinator(accessibility: ax, forced: forced, isEnabled: { enabled }) { outcome, _ in
            results.append(outcome)
        }
        capture.capture()
        capture.presentVerified(CapturedText(text: "cached", method: .accessibility))
        XCTAssertFalse(capture.isCapturing)
        XCTAssertTrue(results.isEmpty)
        enabled = true
        capture.capture()
        await waitUntil { forced.calls == 1 }
        enabled = false
        forced.finish("late")
        await waitUntil { !capture.isCapturing }
        XCTAssertTrue(results.isEmpty)
        XCTAssertFalse(forced.wasCancelled)
    }

    func testPermissionFailureReleasesBusyStateForRetry() async {
        let ax = CaptureAXStub()
        ax.trusted = false
        let forced = SuspendedForcedCapture()
        var results: [CaptureOutcome] = []
        let capture = CaptureCoordinator(accessibility: ax, forced: forced) { outcome, _ in results.append(outcome) }
        capture.capture()
        await waitUntil { results.count == 1 }
        XCTAssertEqual(results, [.failed(.accessibilityPermission)])
        XCTAssertFalse(capture.isCapturing)
        XCTAssertEqual(forced.calls, 0)
        ax.trusted = true
        ax.selection = CapturedSelection(text: "retry", frame: nil)
        capture.capture()
        await waitUntil { results.count == 2 }
        XCTAssertEqual(results.last, .captured(CapturedText(text: "retry", method: .accessibility)))
    }

    func testRealForcedTransactionRestoresBeforePresentAndAllowsNextCapture() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let original = NSPasteboardItem()
        original.setString("original", forType: .string)
        original.setData(Data([1, 2, 3]), forType: .rtf)
        let extraType = NSPasteboard.PasteboardType("dev.lin.Glance.test.extra")
        let extra = NSPasteboardItem()
        extra.setData(Data([4, 5]), forType: extraType)
        board.writeObjects([original, extra])
        let ax = CaptureAXStub()
        var copies = 0
        let expectedTarget = Self.deterministicTarget
        let forced = ForcedCapturer(
            config: .init(pollInterval: 0.001, maxPollCount: 20),
            pasteboard: board,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { expectedTarget },
            sleep: { _ in await Task.yield() }
        ) {
            copies += 1
            XCTAssertEqual(board.string(forType: .string), "original", "每次保存前上次已恢复")
            board.clearContents()
            board.setString("captured \(copies)", forType: .string)
            return true
        }
        var results: [CaptureOutcome] = []
        var capture: CaptureCoordinator!
        capture = CaptureCoordinator(accessibility: ax, forced: forced) { outcome, _ in
            XCTAssertEqual(board.pasteboardItems?.count, 2)
            XCTAssertEqual(board.string(forType: .string), "original")
            XCTAssertEqual(board.pasteboardItems?.first?.data(forType: .rtf), Data([1, 2, 3]))
            XCTAssertEqual(board.pasteboardItems?.last?.data(forType: extraType), Data([4, 5]))
            XCTAssertFalse(capture.isCapturing)
            results.append(outcome)
            if results.count == 1 { capture.capture() } // 呈现回调可立即重入
        }
        capture.capture()
        capture.capture()
        await waitUntil { results.count == 2 }
        XCTAssertEqual(copies, 2)
        XCTAssertEqual(
            results,
            [1, 2].map {
                .captured(CapturedText(
                    text: "captured \($0)", method: .forced,
                    sourcePID: expectedTarget.pid,
                    sourceIdentity: expectedTarget.identity
                ))
            }
        )
        capture = nil
    }

    func testSupersededRealTransactionStillRestoresClipboardBeforeUnlocking() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        var copies = 0
        let expectedTarget = Self.deterministicTarget
        var releasePoll: CheckedContinuation<Void, Never>?
        let forced = ForcedCapturer(
            config: .init(pollInterval: 0.01, maxPollCount: 100),
            pasteboard: board,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { expectedTarget },
            sleep: { _ in
                if releasePoll == nil {
                    await withCheckedContinuation { continuation in
                        releasePoll = continuation
                    }
                } else {
                    await Task.yield()
                }
            }
        ) {
            copies += 1
            board.clearContents()
            board.setString("old copy", forType: .string)
            return true
        }
        var results: [CaptureOutcome] = []
        let capture = CaptureCoordinator(accessibility: CaptureAXStub(), forced: forced) { outcome, _ in
            results.append(outcome)
        }
        capture.capture()
        await waitUntil { copies == 1 && releasePoll != nil }
        let newer = CapturedText(text: "new verified text", method: .accessibility)
        capture.presentVerified(newer, action: .explain)
        capture.capture()
        XCTAssertTrue(capture.isCapturing)
        releasePoll?.resume()
        await waitUntil { !capture.isCapturing }
        XCTAssertEqual(copies, 1)
        XCTAssertEqual(board.string(forType: .string), "original")
        XCTAssertEqual(results, [.captured(newer)])
    }

    func testSupersededOrDisabledBeforeTaskStartsDoesNotCopy() async {
        for disable in [false, true] {
            let ax = CaptureAXStub()
            let forced = SuspendedForcedCapture()
            var enabled = true
            var results: [CaptureOutcome] = []
            let capture = CaptureCoordinator(accessibility: ax, forced: forced, isEnabled: { enabled }) { outcome, _ in
                results.append(outcome)
            }
            capture.capture()
            if disable {
                enabled = false
            } else {
                capture.presentVerified(CapturedText(text: "ready", method: .accessibility))
            }
            await waitUntil { !capture.isCapturing }
            XCTAssertEqual(forced.calls, 0)
            XCTAssertEqual(ax.reads, 0)
            XCTAssertEqual(results.count, disable ? 0 : 1)
        }
    }

    func testRealForcedTransactionRestoresOnCopyFailureAndTimeout() async {
        for copySucceeded in [false, true] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("original", forType: .string)
            let forced = ForcedCapturer(
                config: .init(pollInterval: 0.001, maxPollCount: 3),
                pasteboard: board,
                loanAccess: ClipboardLoanAccess(),
                frontmostProcess: { Self.deterministicTarget },
                sleep: { _ in await Task.yield() }
            ) {
                if !copySucceeded {
                    board.clearContents()
                    board.setString("partial copy", forType: .string)
                }
                return copySucceeded // 成功但不写入：模拟超时
            }
            var result: CaptureOutcome?
            let capture = CaptureCoordinator(accessibility: CaptureAXStub(), forced: forced) { outcome, _ in
                XCTAssertEqual(board.string(forType: .string), "original")
                result = outcome
            }
            capture.capture()
            await waitUntil { result != nil }
            XCTAssertEqual(result, .skipped(.noSelection))
            XCTAssertFalse(capture.isCapturing)
        }
    }

    // MARK: - 可识别的较新剪贴板内容（工单 #46）

    /// 合成 ⌘C 发送失败（验收）：按既有纪律恢复原内容，按未取到收场。
    func testCopySelectionFailureRestoresOriginal() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        var boardDuringPresent: String?
        let forced = ForcedCapturer(
            config: .standard,
            pasteboard: board,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { Self.deterministicTarget }
        ) { false }  // ⌘C 发送失败
        var results: [CaptureOutcome] = []
        let capture = CaptureCoordinator(accessibility: CaptureAXStub(), forced: forced) { outcome, _ in
            boardDuringPresent = board.string(forType: .string)
            results.append(outcome)
        }
        capture.capture()
        await waitUntil { !results.isEmpty }

        XCTAssertEqual(results, [.skipped(.noSelection)])
        XCTAssertEqual(boardDuringPresent, "original", "⌘C 失败仍恢复借用前内容，不留空剪贴板")
    }

    /// 取词进行中用户又复制了别的内容（验收）：识别为冲突——放弃本次取词，
    /// 最终剪贴板保留较新内容而不是旧快照，结论走 #45 的热键重试提示。
    func testRecognizableNewerCopyKeepsClipboardAndAbandonsCapture() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let ax = CaptureAXStub()  // 无障碍盲区：走强制取词
        var polls = 0
        let forced = ForcedCapturer(
            config: .init(pollInterval: 0.01, maxPollCount: 200),
            pasteboard: board,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { Self.deterministicTarget },
            sleep: { _ in
                polls += 1
                if polls == 2 {
                    board.clearContents()
                    board.setString("user's newer copy", forType: .string)
                }
                await Task.yield()
            }
        ) {
            board.clearContents()
            board.setString("captured text", forType: .string)
            return true
        }
        var results: [CaptureOutcome] = []
        let capture = CaptureCoordinator(accessibility: ax, forced: forced) { outcome, _ in
            results.append(outcome)
        }
        capture.capture()
        await waitUntil { !results.isEmpty }

        XCTAssertEqual(results, [.skipped(.clipboardConflict)], "可识别的较新复制：放弃本次取词")
        XCTAssertEqual(board.string(forType: .string), "user's newer copy", "最终剪贴板保留较新内容")
        XCTAssertFalse(capture.isCapturing)
    }

    func testIndistinguishableSameContentChangeStillRestoresOriginal() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let expectedTarget = Self.deterministicTarget
        var polls = 0
        let forced = ForcedCapturer(
            config: .init(pollInterval: 0.01, maxPollCount: 200),
            pasteboard: board,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { expectedTarget },
            sleep: { _ in
                polls += 1
                if polls == 2 {
                    board.clearContents()
                    board.setString("captured text", forType: .string)  // 与本次复制相同：无法辨别
                }
                await Task.yield()
            }
        ) {
            board.clearContents()
            board.setString("captured text", forType: .string)
            return true
        }
        var results: [CaptureOutcome] = []
        let capture = CaptureCoordinator(accessibility: CaptureAXStub(), forced: forced) { outcome, _ in
            results.append(outcome)
        }
        capture.capture()
        await waitUntil { !results.isEmpty }

        XCTAssertEqual(
            results,
            [.captured(CapturedText(
                text: "captured text", method: .forced,
                sourcePID: expectedTarget.pid,
                sourceIdentity: expectedTarget.identity
            ))]
        )
        XCTAssertEqual(board.string(forType: .string), "original", "无法辨别来源仍恢复借用前内容")
    }

    /// 同一复制分阶段补写格式（验收）：字符串不变的再次写入不误判为冲突，原内容照常恢复。
    func testPhaseWrittenExtraFormatIsNotConflictAndRestoresOriginal() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let expectedTarget = Self.deterministicTarget
        let rtfData = try XCTUnwrap("rich".data(using: .utf8))
        var polls = 0
        let forced = ForcedCapturer(
            config: .init(pollInterval: 0.01, maxPollCount: 200),
            pasteboard: board,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { expectedTarget },
            sleep: { _ in
                polls += 1
                if polls == 2 {
                    let item = NSPasteboardItem()  // 不清空：同一次复制分阶段补写格式
                    item.setData(rtfData, forType: .rtf)
                    board.writeObjects([item])
                }
                await Task.yield()
            }
        ) {
            board.clearContents()
            board.setString("captured text", forType: .string)
            return true
        }
        var results: [CaptureOutcome] = []
        let capture = CaptureCoordinator(accessibility: CaptureAXStub(), forced: forced) { outcome, _ in
            results.append(outcome)
        }
        capture.capture()
        await waitUntil { !results.isEmpty }

        XCTAssertEqual(
            results,
            [.captured(CapturedText(
                text: "captured text", method: .forced,
                sourcePID: expectedTarget.pid,
                sourceIdentity: expectedTarget.identity
            ))],
            "补写格式不误判冲突"
        )
        XCTAssertEqual(board.string(forType: .string), "original")
        XCTAssertEqual(board.pasteboardItems?.count, 1, "恢复后不残留分阶段写入的格式")
    }

    func testSourceChangeBeforeCopySelectionDoesNotRewriteUntouchedClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let baselineChangeCount = board.changeCount
        let expected = Self.deterministicTarget
        let switched = ForcedCapturer.TargetProcess(pid: 9999, identity: ProcessIdentity(pid: 9999, startedAt: 2))
        var frontmostReads = 0
        let forced = ForcedCapturer(
            config: .standard,
            pasteboard: board,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: {
                frontmostReads += 1
                return frontmostReads == 1 ? expected : switched
            }
        ) {
            XCTFail("来源切换后不得发送合成复制")
            return false
        }
        let outcome = await forced.captureSelectedText(expectedSource: expected.identity)
        XCTAssertEqual(outcome.conclusion, .sourceChanged)
        XCTAssertEqual(board.changeCount, baselineChangeCount, "未触碰剪贴板即中止时不得清空重写")
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    func testCaptureTriggersPreWarmOnlyWhenEnabledAndNotBusy() async {
        let ax = CaptureAXStub()
        let forced = SuspendedForcedCapture()
        let preWarm = CapturePreWarmStub()
        var enabled = false
        let capture = CaptureCoordinator(
            accessibility: ax,
            forced: forced,
            preWarm: preWarm,
            isEnabled: { enabled }
        ) { _, _ in }

        capture.capture()
        XCTAssertEqual(preWarm.calls, 0, "总开关关闭时不预热")

        enabled = true
        capture.capture()
        XCTAssertEqual(preWarm.calls, 1, "受理热键取词时立即触发预热")
        await waitUntil { forced.calls == 1 }

        capture.capture()
        XCTAssertEqual(preWarm.calls, 1, "热键忙被丢弃时不重复触发预热")
        forced.finish("done")
        await capture.awaitSettled()
    }
}

@MainActor
private final class PausedCaptureAX: TestAccessibilityCaptureAdapter {
    var isReading = false
    private var continuation: CheckedContinuation<CapturedSelection?, Never>?
    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { true }
    func isSecureInputEnabled() -> Bool { false }
    func focusedFieldIsSecure() -> Bool { false }
    func readSelectedText() async -> CapturedSelection? {
        isReading = true
        return await withCheckedContinuation { continuation = $0 }
    }
    func finish() { continuation?.resume(returning: nil); continuation = nil }
}

@MainActor
private final class ImmediateCountingForced: ForcedCapturePort {
    var calls = 0
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome { calls += 1; return ForcedCaptureOutcome(conclusion: .noText) }
}

@MainActor
private final class CaptureAXStub: TestAccessibilityCaptureAdapter {
    var sourceIdentity: ProcessIdentity? = ProcessIdentity(pid: 4242, startedAt: 1)
    var trusted = true
    var selection: CapturedSelection?
    var reads = 0
    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { trusted }
    func isSecureInputEnabled() -> Bool { false }
    func focusedFieldIsSecure() -> Bool { false }
    func readSelectedText() async -> CapturedSelection? {
        reads += 1
        return selection
    }
}

@MainActor
private final class SuspendedForcedCapture: ForcedCapturePort {
    var calls = 0
    var wasCancelled = false
    private var continuation: CheckedContinuation<ForcedCaptureConclusion, Never>?
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome {
        calls += 1
        let result = await withCheckedContinuation { continuation = $0 }
        wasCancelled = Task.isCancelled
        return ForcedCaptureOutcome(conclusion: result)
    }
    func finish(_ text: String?) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: text.map(ForcedCaptureConclusion.text) ?? .noText)
    }
}

@MainActor
private final class CapturePreWarmStub: ConnectionPreWarmPort {
    var calls = 0
    func preWarm() { calls += 1 }
}

@MainActor
private final class CaptureHintStub: HintBarPresenting {
    var isShown = false
    var barFrame: CGRect? { nil }
    var currentHotZone: CGRect? { nil }
    func show(selectionFrame: CGRect?, mouse: NSPoint, customActions: [CustomActionConfig], onAction: @escaping (HintAction) -> Void) {
        isShown = true
    }
    func dismiss() { isShown = false }
}

extension CaptureCoordinator {
    convenience init(
        accessibility: any AccessibilityCapturePort,
        forced: any ForcedCapturePort,
        arbiter: IntentArbiter = IntentArbiter(),
        preWarm: (any ConnectionPreWarmPort)? = nil,
        isEnabled: @escaping () -> Bool = { true },
        present: @escaping (CaptureOutcome, HintAction) -> Void
    ) {
        self.init(
            accessibility: accessibility,
            forced: forced,
            arbiter: arbiter,
            preWarm: preWarm,
            isEnabled: isEnabled,
            present: { outcome, action, _ in present(outcome, action) }
        )
    }

    func awaitSettled() async {
        await captureTask?.value
    }
}
