import AppKit
import XCTest
@testable import Glance

@MainActor
final class PanelReplacementModuleTests: XCTestCase {
    private func phase() -> TranslationSession.Phase {
        .init(original: "original", action: .translate, targetLanguage: .english,
              content: .done, translation: "translation")
    }

    private func state(_ module: PanelReplacementModule) -> PanelReplacementState {
        module.makeState(entry: .text(
            CapturedText(text: "original", method: .forced, sourcePID: 42), action: .translate
        ))
    }

    func testOldSuccessAndFailureCannotWriteNewPanelAndOccupationSurvivesDismissal() async {
        for succeeds in [true, false] {
            let access = ClipboardLoanAccess()
            let adapter = DeferredReplacement()
            let module = PanelReplacementModule(access: access, execute: adapter.execute)
            let old = state(module)
            XCTAssertTrue(module.replace(phase: phase(), state: old))
            await waitUntil { adapter.calls.count == 1 }
            module.dismiss(old)
            let next = state(module)
            XCTAssertTrue(access.isOccupied)
            XCTAssertFalse(module.replace(phase: phase(), state: next), "不排队、不穿入旧借用")
            XCTAssertEqual(next.busyMessage, "正在完成上次替换，请稍后重试")
            adapter.complete(succeeds ? .success(.verified) : .failure(.selectionChanged))
            await waitUntil { !access.isOccupied }
            XCTAssertFalse(next.isReplaced)
            XCTAssertFalse(next.isWorking)
            XCTAssertNil(next.busyMessage, "收尾后忙提示自动消失")
            XCTAssertNil(next.errorMessage, "占用拒绝不留下过期错误")
            XCTAssertNotEqual(next.errorMessage, ReplacementFailure.selectionChanged.message)
            XCTAssertFalse(old.isReplaced, "关闭后不再交付旧成功反馈")
            XCTAssertNil(old.errorMessage, "关闭后不再交付旧失败反馈")
            XCTAssertFalse(module.replace(phase: phase(), state: old), "旧视图回调已失效")
            XCTAssertTrue(module.replace(phase: phase(), state: next))
            await waitUntil { adapter.calls.count == 2 }
            XCTAssertNil(next.errorMessage)
            adapter.complete(.success(.verified))
            await waitUntil { next.isReplaced }
        }
    }

    func testDoubleClickIsIgnoredFailureCanRetryAndSuccessSurvivesResend() async {
        let access = ClipboardLoanAccess()
        let adapter = DeferredReplacement()
        let module = PanelReplacementModule(access: access, execute: adapter.execute)
        let state = state(module)
        XCTAssertTrue(module.replace(phase: phase(), state: state))
        XCTAssertFalse(module.replace(phase: phase(), state: state))
        await waitUntil { adapter.calls.count == 1 }
        adapter.complete(.failure(.selectionChanged))
        await waitUntil { !state.isWorking }
        XCTAssertEqual(state.errorMessage, ReplacementFailure.selectionChanged.message)
        XCTAssertFalse(state.isReplaced)
        XCTAssertTrue(module.replace(phase: phase(), state: state))
        XCTAssertNil(state.errorMessage)
        await waitUntil { adapter.calls.count == 2 }
        adapter.complete(.success(.verified))
        await waitUntil { state.isReplaced }
        var resent = phase()
        resent.resultID = UUID()
        resent.targetLanguage = .japanese
        resent.translation = "new translation"
        XCTAssertFalse(module.replace(phase: resent, state: state))
        XCTAssertEqual(adapter.calls.count, 2)
        XCTAssertFalse(access.isOccupied)
    }

    func testDismissBeforeTaskStartsStillCompletesAcceptedReplacement() async {
        let access = ClipboardLoanAccess()
        let adapter = DeferredReplacement()
        let module = PanelReplacementModule(access: access, execute: adapter.execute)
        let state = state(module)
        XCTAssertTrue(module.replace(phase: phase(), state: state))
        module.dismiss(state)
        await waitUntil { adapter.calls.count == 1 }
        XCTAssertTrue(access.isOccupied)
        adapter.complete(.success(.verified))
        await waitUntil { !access.isOccupied }
        XCTAssertFalse(state.isReplaced)
    }

    func testModuleRejectsIneligibleResultsWithoutStartingAdapterOrBorrowing() async {
        let access = ClipboardLoanAccess()
        let adapter = DeferredReplacement()
        let module = PanelReplacementModule(access: access, execute: adapter.execute)
        var invalid: [TranslationSession.Phase] = []
        for content in [TranslationSession.Phase.Content.streaming, .cancelled, .failed("failure"), .tooLong, .languageUnrecognized] {
            var p = phase(); p.content = content; invalid.append(p)
        }
        var p = phase(); p.action = .explain; invalid.append(p)
        p = phase(); p.action = .custom(.init(name: "test", prompt: "test")); invalid.append(p)
        p = phase(); p.origin = .input; invalid.append(p)
        p = phase(); p.origin = .screenshot; invalid.append(p)
        p = phase(); p.translation = ""; invalid.append(p)
        p = phase(); p.translation = " \n "; invalid.append(p)
        p = phase(); p.original = "other source"; invalid.append(p)
        p = phase()
        p.dictionaryEntry = LocalDictionary.Entry(
            headword: "original",
            phonetic: "əˈrɪdʒ.ən.əl",
            tags: [],
            chineseDefinitions: ["adj. 原始的"],
            englishDefinitions: [],
            inflection: nil
        )
        invalid.append(p)
        for p in invalid {
            if module.replace(phase: p, state: state(module)) {
                XCTFail("不符合条件的阶段不应通过替换准入：\(p)")
                await waitUntil { !adapter.calls.isEmpty }
                adapter.complete(.failure(.selectionChanged))
                await waitUntil { !access.isOccupied }
            }
        }
        let readOnly = module.makeState(entry: .text(
            CapturedText(text: "original", method: .accessibility, sourcePID: 42, isReplaceable: false),
            action: .translate
        ))
        XCTAssertFalse(readOnly.canReplaceOriginal)
        XCTAssertFalse(module.replace(phase: phase(), state: readOnly))
        let screenshot = module.makeState(
            entry: .image(CapturedImage(pngData: Data([0x89]), pixelSize: CGSize(width: 1, height: 1)), selectionFrame: nil)
        )
        XCTAssertFalse(screenshot.canReplaceOriginal)
        XCTAssertFalse(module.replace(phase: phase(), state: screenshot))
        XCTAssertFalse(access.isOccupied)
        XCTAssertTrue(adapter.calls.isEmpty)
    }

    func testReplacementReservesBeforeTaskStartsAndRejectedCaptureTouchesNothing() async {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("before", forType: .string)
        let access = ClipboardLoanAccess()
        let adapter = DeferredReplacement()
        let module = PanelReplacementModule(access: access, execute: adapter.execute)
        var copies = 0
        let forced = ForcedCapturer(pasteboard: pasteboard, loanAccess: access, copySelection: {
            copies += 1; return true
        })
        XCTAssertTrue(module.replace(phase: phase(), state: state(module)))
        let count = pasteboard.changeCount
        let result = await forced.captureSelectedText(expectedSource: nil).conclusion
        XCTAssertEqual(result, .clipboardBusy)
        XCTAssertEqual(copies, 0)
        XCTAssertEqual(pasteboard.changeCount, count)
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
        await waitUntil { adapter.calls.count == 1 }
        adapter.complete(.success(.verified))
        await waitUntil { !access.isOccupied }
    }

    func testForcedCaptureKeepsOccupationUntilRestoreThenReplacementCanStart() async {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("before", forType: .string)
        let access = ClipboardLoanAccess()
        let forced = ForcedCapturer(
            config: .init(pollInterval: 0.01, maxPollCount: 50),
            pasteboard: pasteboard, loanAccess: access,
            copySelection: {
                pasteboard.clearContents()
                pasteboard.setString("selected", forType: .string)
                return true
            }
        )
        let task = Task { await forced.captureSelectedText(expectedSource: nil).conclusion }
        await waitUntil { access.isOccupied }
        let adapter = DeferredReplacement()
        let module = PanelReplacementModule(access: access, execute: adapter.execute)
        let state = state(module)
        XCTAssertFalse(module.replace(phase: phase(), state: state))
        XCTAssertEqual(state.busyMessage, "正在完成取词，请稍后重试")
        XCTAssertTrue(adapter.calls.isEmpty)
        let result = await task.value
        XCTAssertEqual(result, .text("selected"))
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
        XCTAssertFalse(access.isOccupied)
        XCTAssertTrue(module.replace(phase: phase(), state: state))
        await waitUntil { adapter.calls.count == 1 }
        adapter.complete(.success(.verified))
        await waitUntil { state.isReplaced }
    }

    func testRealReplacementRestoresBeforeOccupationIsReleased() async {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("before", forType: .string)
        let access = ClipboardLoanAccess()
        var pasted: String?
        let replacer = TextReplacer(
            pasteboard: pasteboard, processIsRunning: { _ in true },
            postCommandC: { _ in
                pasteboard.clearContents(); pasteboard.setString("original", forType: .string); return true
            },
            postCommandV: { _ in
                XCTAssertTrue(access.isOccupied)
                pasted = pasteboard.string(forType: .string)
                return true
            }
        )
        let module = PanelReplacementModule(access: access) { captured, translation in
            await replacer.replace(captured, with: translation)
        }
        let state = state(module)
        XCTAssertTrue(module.replace(phase: phase(), state: state))
        await waitUntil { state.isReplaced }
        XCTAssertEqual(pasted, "translation")
        XCTAssertFalse(access.isOccupied)
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
    }

    func testWorkingFreezesResendAndDirectionButOtherPanelsOnlyBlockReplacement() {
        let p = phase()
        let working = PanelPresentation(input: .init(phase: p, replacement: .working, canReplaceOriginal: true))
        XCTAssertTrue(working.resendingBlocked)
        XCTAssertFalse(working.directionArea?.canChangeDirection ?? true)
        let other = PanelPresentation(input: .init(
            phase: p, replacementBusyMessage: "正在完成上次替换，请稍后重试", canReplaceOriginal: true
        ))
        XCTAssertFalse(other.resendingBlocked)
        XCTAssertTrue(other.directionArea?.canChangeDirection ?? false)
        XCTAssertEqual(other.resultActions.replace?.isDisabled, true)
        XCTAssertEqual(other.resultActions.replace?.accessibilityLabel, "正在完成上次替换，请稍后重试")
    }
}

@MainActor
private final class DeferredReplacement {
    private(set) var calls: [(CapturedText, String)] = []
    private var pending: [CheckedContinuation<Result<ReplacementOutcome, ReplacementFailure>, Never>] = []

    func execute(_ captured: CapturedText, _ translation: String) async -> Result<ReplacementOutcome, ReplacementFailure> {
        calls.append((captured, translation))
        return await withCheckedContinuation { pending.append($0) }
    }

    func complete(_ result: Result<ReplacementOutcome, ReplacementFailure>) {
        guard !pending.isEmpty else { XCTFail("没有等待中的替换"); return }
        pending.removeFirst().resume(returning: result)
    }
}
