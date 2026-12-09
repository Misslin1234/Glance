import AppKit
import XCTest
@testable import Glance

/// 用独立命名的剪贴板验证快照与借用记账本逻辑，不污染系统剪贴板。
@MainActor
final class ClipboardVaultTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var vault: ClipboardVault!

    override func setUp() async throws {
        try await super.setUp()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.lin.Glance.tests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        vault = ClipboardVault(pasteboard: pasteboard)
    }

    /// 多格式恢复：强制取词后原内容（含自定义类型）完整还原（验收标准）。
    func testRestorePreservesMultipleTypesAcrossItems() throws {
        let rtfData = try XCTUnwrap("rich".data(using: .utf8))
        let customType = NSPasteboard.PasteboardType("dev.lin.Glance.tests.custom")
        let first = NSPasteboardItem()
        first.setString("first item", forType: .string)
        first.setData(rtfData, forType: .rtf)
        let second = NSPasteboardItem()
        second.setData(Data([0x01, 0x02]), forType: customType)
        pasteboard.writeObjects([first, second])

        let snapshot = vault.save()
        pasteboard.clearContents()
        pasteboard.setString("forced capture result", forType: .string)
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)

        vault.restore(snapshot)

        let items = try XCTUnwrap(pasteboard.pasteboardItems)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].string(forType: .string), "first item")
        XCTAssertEqual(try XCTUnwrap(items[0].data(forType: .rtf)), rtfData)
        XCTAssertEqual(try XCTUnwrap(items[1].data(forType: customType)), Data([0x01, 0x02]))
    }

    /// 取词前剪贴板为空：恢复后仍为空（不能把 ⌘C 的产物留在剪贴板）。
    func testRestoreOfEmptySnapshotClearsPasteboard() {
        let snapshot = vault.save()
        XCTAssertEqual(snapshot.items.count, 0)

        pasteboard.setString("forced capture result", forType: .string)
        vault.restore(snapshot)
        XCTAssertNil(pasteboard.pasteboardItems?.first?.string(forType: .string))
    }

    // MARK: - 借用记账本（剪贴板借用事务）

    /// 未声明保留较新内容：默认出口恢复原内容（defer 兜底同此路径）。
    func testLoanRestoreReturnsOriginalContents() {
        pasteboard.setString("original content", forType: .string)
        var loan = ClipboardLoan(pasteboard: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("borrowed", forType: .string)

        loan.restoreUnlessKept()

        XCTAssertEqual(pasteboard.string(forType: .string), "original content")
    }

    /// 声明保留较新内容：不恢复——较新的复制留在剪贴板（工单 #46 冲突出口）。
    func testLoanDeclaredKeptLeavesBorrowedContents() {
        pasteboard.setString("original content", forType: .string)
        var loan = ClipboardLoan(pasteboard: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("user's newer copy", forType: .string)

        loan.keepBorrowedContents()
        loan.restoreUnlessKept()

        XCTAssertEqual(pasteboard.string(forType: .string), "user's newer copy")
    }

    /// 借用前剪贴板为空：恢复即清空，不留借用产物。
    func testLoanOfEmptyPasteboardClearsOnRestore() {
        var loan = ClipboardLoan(pasteboard: pasteboard)
        pasteboard.setString("borrowed", forType: .string)

        loan.restore()

        XCTAssertNil(pasteboard.pasteboardItems?.first?.string(forType: .string))
    }

    /// 借用记账本幂等收尾（工单 #94）：显式恢复或声明保留较新内容后，再次调用恢复为空操作，不重复写入或跳动 changeCount。
    func testLoanSettlesIdempotentlyAcrossRepeatedRestores() {
        pasteboard.setString("original content", forType: .string)
        var restoredLoan = ClipboardLoan(pasteboard: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("temporary translation", forType: .string)

        restoredLoan.restore()
        XCTAssertEqual(pasteboard.string(forType: .string), "original content")
        let countAfterFirstRestore = pasteboard.changeCount

        restoredLoan.restoreUnlessKept()
        restoredLoan.restore()
        XCTAssertEqual(
            pasteboard.changeCount, countAfterFirstRestore,
            "已收尾的记账本再次调用恢复不得重复写剪贴板"
        )

        var keptLoan = ClipboardLoan(pasteboard: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("user's newer copy", forType: .string)
        let countAfterNewerCopy = pasteboard.changeCount

        keptLoan.keepBorrowedContents()
        keptLoan.restoreUnlessKept()
        keptLoan.restore()
        XCTAssertEqual(pasteboard.string(forType: .string), "user's newer copy")
        XCTAssertEqual(
            pasteboard.changeCount, countAfterNewerCopy,
            "声明保留较新内容后，再次调用恢复也必须为空操作"
        )
    }

    func testLoanRestoreSkipsRewriteWhenPasteboardUntouched() {
        pasteboard.setString("untouched original", forType: .string)
        let baseline = pasteboard.changeCount
        var loan = ClipboardLoan(pasteboard: pasteboard)
        loan.restoreUnlessKept()
        XCTAssertEqual(pasteboard.changeCount, baseline, "借用期间未改动剪贴板时不触发重放写入")
        XCTAssertEqual(pasteboard.string(forType: .string), "untouched original")
    }

    func testCapturedTextNormalizesSelectionWhitespaceAndMatchesLiveSelection() {
        XCTAssertNil(CapturedText(normalizing: CapturedSelection(text: " \n\t "), method: .accessibility))
        let captured = CapturedText(normalizing: CapturedSelection(text: "  hello world \n"), method: .forced)
        XCTAssertEqual(captured?.text, "hello world")
        XCTAssertTrue(CapturedText.selectionTextMatches(live: "\n hello world  ", captured: "hello world"))
        XCTAssertFalse(CapturedText.selectionTextMatches(live: "different", captured: "hello world"))
    }

    func testRestorePreservesZeroByteConcealedMarkerAndTagsTransientRestore() throws {
        let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let secret = NSPasteboardItem()
        secret.setString("s3cr3t-password", forType: .string)
        secret.setData(Data(), forType: concealedType)
        pasteboard.writeObjects([secret])
        XCTAssertTrue(vault.hasConcealedContent())

        let snapshot = vault.save()
        XCTAssertTrue(snapshot.isComplete)
        pasteboard.clearContents()
        pasteboard.setString("temporary", forType: .string)

        vault.restore(snapshot)

        let restored = try XCTUnwrap(pasteboard.pasteboardItems?.first)
        XCTAssertEqual(restored.string(forType: .string), "s3cr3t-password")
        XCTAssertNotNil(restored.data(forType: concealedType), "0 字节 ConcealedType 隐私标记恢复后必须保留")
        XCTAssertNotNil(restored.data(forType: PasteboardMarkers.transientType), "恢复写入须标记 TransientType")
        XCTAssertNotNil(restored.data(forType: PasteboardMarkers.autoGeneratedType), "恢复写入须标记 AutoGeneratedType")
    }

    func testSaveMarksOversizedAndPromisedFilePasteboardIncompleteWithoutWipingOnRestore() {
        let promised = NSPasteboardItem()
        promised.setData(Data([0x01]), forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"))
        promised.setString("file.png", forType: .string)
        pasteboard.writeObjects([promised])

        let promisedSnapshot = vault.save()
        XCTAssertFalse(promisedSnapshot.isComplete, "包含文件承诺的剪贴板不可安全字节快照")
        vault.restore(promisedSnapshot)
        XCTAssertEqual(pasteboard.string(forType: .string), "file.png", "不完整快照恢复不得清空原剪贴板")

        pasteboard.clearContents()
        pasteboard.setString(String(repeating: "A", count: 512), forType: .string)
        let oversized = vault.save(maxBytes: 128)
        XCTAssertFalse(oversized.isComplete, "超出字节上限的剪贴板不可安全快照")
    }

    func testForcedCapturerSkipsConcealedProtectedAndExcludedTargetsSafely() async {
        let target = ForcedCapturer.TargetProcess(
            pid: 777,
            identity: ProcessIdentity(pid: 777, startedAt: 10),
            bundleID: "com.1password.1password"
        )
        var copyCalls = 0
        let excludedCapturer = ForcedCapturer(
            config: .init(pollInterval: 0.001, maxPollCount: 5),
            pasteboard: pasteboard,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { target },
            sleep: { _ in await Task.yield() },
            copySelection: { _ in copyCalls += 1; return true }
        )
        let excludedOutcome = await excludedCapturer.captureSelectedText(expectedSource: target.identity)
        XCTAssertEqual(excludedOutcome.conclusion, .excludedApp)
        XCTAssertEqual(copyCalls, 0)

        let normalTarget = ForcedCapturer.TargetProcess(
            pid: 778,
            identity: ProcessIdentity(pid: 778, startedAt: 11),
            bundleID: "com.example.editor"
        )
        let promised = NSPasteboardItem()
        promised.setData(Data([0x01]), forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"))
        promised.setString("keep-me", forType: .string)
        pasteboard.writeObjects([promised])
        let protectedCapturer = ForcedCapturer(
            config: .init(pollInterval: 0.001, maxPollCount: 5),
            pasteboard: pasteboard,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { normalTarget },
            sleep: { _ in await Task.yield() },
            copySelection: { _ in copyCalls += 1; return true }
        )
        let protectedOutcome = await protectedCapturer.captureSelectedText(expectedSource: normalTarget.identity)
        XCTAssertEqual(protectedOutcome.conclusion, .clipboardProtected)
        XCTAssertEqual(copyCalls, 0)
        XCTAssertEqual(pasteboard.string(forType: .string), "keep-me")

        pasteboard.clearContents()
        pasteboard.setString("before-secret", forType: .string)
        let concealedCapturer = ForcedCapturer(
            config: .init(pollInterval: 0.001, maxPollCount: 5),
            pasteboard: pasteboard,
            loanAccess: ClipboardLoanAccess(),
            frontmostProcess: { normalTarget },
            sleep: { _ in await Task.yield() },
            copySelection: { [pasteboard] _ in
                pasteboard?.clearContents()
                let item = NSPasteboardItem()
                item.setString("revealed-password", forType: .string)
                item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                pasteboard?.writeObjects([item])
                return true
            }
        )
        let concealedOutcome = await concealedCapturer.captureSelectedText(expectedSource: normalTarget.identity)
        XCTAssertEqual(concealedOutcome.conclusion, .concealed)
        XCTAssertEqual(pasteboard.string(forType: .string), "before-secret", "跳过敏感内容后必须恢复用户原剪贴板")
    }
}

@MainActor
final class ClipboardPollerTests: XCTestCase {
    /// changeCount 变化后读到字符串即返回。
    func testReturnsStringAfterChangeCountBump() async {
        let script = PollScript(baseline: 7)
        script.bumpAt = 2
        let poller = ClipboardPoller(
            baseline: 7,
            interval: 0.001,
            maxPollCount: 20,
            changeCount: { script.nextChangeCount() },
            readString: { script.stringIfReady() }
        )
        let conclusion = await poller.poll()
        XCTAssertEqual(conclusion, .text("captured"))
        XCTAssertGreaterThanOrEqual(script.calls, 2, "至少等到 changeCount 变化那一拍")
    }

    /// 一直不变化：超时按未取到收场。
    func testTimesOutWhenChangeCountNeverBumps() async {
        let script = PollScript(baseline: 3)
        script.bumpAt = .max
        let poller = ClipboardPoller(
            baseline: 3,
            interval: 0.001,
            maxPollCount: 5,
            changeCount: { script.nextChangeCount() },
            readString: { script.stringIfReady() }
        )
        let conclusion = await poller.poll()
        XCTAssertEqual(conclusion, .noText)
        XCTAssertEqual(script.calls, 5, "轮询到用尽次数为止")
    }

    /// changeCount 已变但字符串迟一拍才就绪：继续轮询直到拿到。
    func testKeepsPollingUntilStringIsReady() async {
        let script = PollScript(baseline: 0)
        script.bumpAt = 1
        script.stringReadyAt = 3
        script.text = "late text"
        let poller = ClipboardPoller(
            baseline: 0,
            interval: 0.001,
            maxPollCount: 20,
            changeCount: { script.nextChangeCount() },
            readString: { script.stringIfReady() }
        )
        let conclusion = await poller.poll()
        XCTAssertEqual(conclusion, .text("late text"))
        XCTAssertGreaterThanOrEqual(script.calls, 3)
    }

    /// 部分 App 分多次写完多格式（工单 #46 验收）：changeCount 再跳一拍不能提前返回，
    /// 字符串不变的再次写入也不是用户的另一次复制——等稳定后照常交出本次结果。
    func testSameStringAfterAnotherBumpIsPhaseWriteNotConflict() async {
        let script = PollScript(baseline: 0)
        script.bumpAt = 1
        script.rebumpAt = 4
        let poller = ClipboardPoller(
            baseline: 0,
            interval: 0.001,
            maxPollCount: 30,
            changeCount: { script.nextChangeCount() },
            readString: { script.stringIfReady() }
        )
        let conclusion = await poller.poll()
        XCTAssertEqual(conclusion, .text("captured"), "字符串相同的再次写入是分阶段补写，不误报冲突")
        XCTAssertGreaterThanOrEqual(script.calls, 4 + 3, "第二次写入后还要等满稳定窗口")
    }

    /// 已取到本次复制的结果后，出现内容不同的非空字符串（工单 #46 验收）：
    /// 判定为用户的较新复制，立即以冲突收场，不把新内容当本次取词交出去。
    func testNewerDifferentContentDuringPollReturnsConflict() async {
        let script = PollScript(baseline: 0)
        script.bumpAt = 1
        script.stringReadyAt = 2
        script.rebumpAt = 4
        script.secondText = "user's newer copy"
        script.secondTextReadyAt = 4
        let poller = ClipboardPoller(
            baseline: 0,
            interval: 0.001,
            maxPollCount: 30,
            changeCount: { script.nextChangeCount() },
            readString: { script.stringIfReady() }
        )
        let conclusion = await poller.poll()
        XCTAssertEqual(conclusion, .clipboardConflict)
        XCTAssertEqual(script.calls, 4, "识别出冲突即收场，不等稳定窗口")
    }

    func testNewerNonStringCopyDuringSettleWindowReturnsConflict() async {
        var polls = 0
        let poller = ClipboardPoller(
            baseline: 0,
            interval: 0.001,
            maxPollCount: 10,
            changeCount: {
                polls += 1
                return polls >= 3 ? 2 : 1
            },
            readString: {
                polls >= 3 ? nil : "captured"
            },
            sleep: { _ in await Task.yield() }
        )
        let conclusion = await poller.poll()
        XCTAssertEqual(conclusion, .clipboardConflict)
        XCTAssertEqual(polls, 3, "较新非文本复制覆盖剪贴板时应立即判冲突以保留用户内容")
    }

    func testAdaptivePollingUsesFastEarlyTicksThenStandardIntervalAndPreservesBudget() async {
        var sleptIntervals: [TimeInterval] = []
        let script = PollScript(baseline: 0)
        script.bumpAt = .max
        let poller = ClipboardPoller(
            baseline: 0,
            interval: ClipboardBudget.pollInterval,
            maxPollCount: 15,
            changeCount: { script.nextChangeCount() },
            readString: { script.stringIfReady() },
            sleep: { interval in sleptIntervals.append(interval) }
        )
        let conclusion = await poller.poll()
        XCTAssertEqual(conclusion, .noText)
        XCTAssertEqual(sleptIntervals.count, 15)
        XCTAssertEqual(
            Array(sleptIntervals.prefix(ClipboardBudget.fastPollCount)),
            Array(repeating: ClipboardBudget.fastPollInterval, count: ClipboardBudget.fastPollCount)
        )
        XCTAssertEqual(
            Array(sleptIntervals.dropFirst(ClipboardBudget.fastPollCount)),
            Array(repeating: ClipboardBudget.pollInterval, count: 5)
        )

        let captureBudget = (0..<ClipboardBudget.capturePollCount).reduce(0.0) { $0 + poller.interval(forTick: $1) }
        let captureOneLess = (0..<(ClipboardBudget.capturePollCount - 1)).reduce(0.0) { $0 + poller.interval(forTick: $1) }
        let replacerBudget = (0..<ClipboardBudget.replacerCheckPollCount).reduce(0.0) { $0 + poller.interval(forTick: $1) }
        let replacerOneLess = (0..<(ClipboardBudget.replacerCheckPollCount - 1)).reduce(0.0) { $0 + poller.interval(forTick: $1) }
        XCTAssertEqual(ClipboardBudget.capturePollCount, ClipboardBudget.pollCount(forBudget: ClipboardBudget.captureTimeBudget))
        XCTAssertEqual(ClipboardBudget.replacerCheckPollCount, ClipboardBudget.pollCount(forBudget: ClipboardBudget.replacerCheckTimeBudget))
        XCTAssertGreaterThanOrEqual(captureBudget, ClipboardBudget.captureTimeBudget)
        XCTAssertLessThan(captureOneLess, ClipboardBudget.captureTimeBudget)
        XCTAssertGreaterThanOrEqual(replacerBudget, ClipboardBudget.replacerCheckTimeBudget)
        XCTAssertLessThan(replacerOneLess, ClipboardBudget.replacerCheckTimeBudget)
        XCTAssertEqual(ClipboardBudget.pollCount(forBudget: 0.025), 5)
        XCTAssertEqual(ClipboardBudget.pollCount(forBudget: 0.65), 40)
        XCTAssertEqual(ClipboardBudget.pollCount(forBudget: 0.4, fastPollCount: 0), 20)

        var clampedIntervals: [TimeInterval] = []
        let tinyPoller = ClipboardPoller(
            baseline: 0,
            interval: 0.001,
            maxPollCount: 4,
            changeCount: { 0 },
            readString: { nil },
            sleep: { clampedIntervals.append($0) }
        )
        _ = await tinyPoller.poll()
        XCTAssertEqual(clampedIntervals, Array(repeating: 0.001, count: 4))
    }

    func testAdaptiveEarlyPollStillWaitsForThreeStableSettlePolls() async {
        var sleptIntervals: [TimeInterval] = []
        let script = PollScript(baseline: 0)
        script.bumpAt = 1
        let poller = ClipboardPoller(
            baseline: 0,
            interval: ClipboardBudget.pollInterval,
            maxPollCount: ClipboardBudget.capturePollCount,
            changeCount: { script.nextChangeCount() },
            readString: { script.stringIfReady() },
            sleep: { sleptIntervals.append($0) }
        )
        let conclusion = await poller.poll()
        XCTAssertEqual(conclusion, .text("captured"))
        XCTAssertEqual(script.calls, 4, "首拍变化 + 连续 3 拍稳定")
        XCTAssertEqual(sleptIntervals, Array(repeating: ClipboardBudget.fastPollInterval, count: 4))
    }

    func testNonTextChangeWithoutCapturedStringReturnsConflictToPreserveUserClipboard() async {
        var polls = 0
        let poller = ClipboardPoller(
            baseline: 0,
            interval: 0.001,
            maxPollCount: 4,
            changeCount: { polls += 1; return 1 },
            readString: { nil },
            sleep: { _ in await Task.yield() }
        )
        let conclusion = await poller.poll()
        XCTAssertEqual(conclusion, .clipboardConflict, "changeCount 变化但无文本（如图片/文件复制）不得覆盖用户新剪贴板")
        XCTAssertEqual(polls, 4)
    }
}

/// 轮询脚本替身：按调用次数编排 changeCount 何时变化、字符串何时就绪。
private final class PollScript {
    private let baseline: Int
    /// changeCount 在第几次调用起翻转。
    var bumpAt = 1
    /// 第二次写入发生在第几次调用起（模拟多格式分批写入）；nil 表示只写一次。
    var rebumpAt: Int?
    /// 字符串在第几次调用起可读。
    var stringReadyAt = 1
    var text = "captured"
    /// 较新复制的内容与其可读时机（工单 #46）；nil 表示不发生。
    var secondText: String?
    var secondTextReadyAt: Int?
    private(set) var calls = 0

    init(baseline: Int) {
        self.baseline = baseline
    }

    func nextChangeCount() -> Int {
        calls += 1
        if let rebumpAt, calls >= rebumpAt { return baseline + 2 }
        if calls >= bumpAt { return baseline + 1 }
        return baseline
    }

    func stringIfReady() -> String? {
        if let secondTextReadyAt, let secondText, calls >= secondTextReadyAt {
            return secondText
        }
        return calls >= stringReadyAt ? text : nil
    }
}

extension ForcedCapturer {
    convenience init(
        config: Config = .standard,
        pasteboard: NSPasteboard = .general,
        loanAccess: ClipboardLoanAccess = .shared,
        frontmostProcess: @escaping () -> TargetProcess? = { TargetProcess.current() },
        sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        copySelection: @escaping () -> Bool
    ) {
        self.init(
            config: config,
            pasteboard: pasteboard,
            loanAccess: loanAccess,
            frontmostProcess: frontmostProcess,
            sleep: sleep,
            copySelection: { _ in copySelection() }
        )
    }
}
