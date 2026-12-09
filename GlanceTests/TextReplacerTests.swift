import AppKit
import XCTest
@testable import Glance

/// 替换原文（CONTEXT.md，ADR-0003 的受限例外）：失败关闭、恢复源输入后再验证、
/// 定向粘贴确认、幽灵换行容忍。剪贴板纪律（快照恢复）由 ClipboardVaultTests 盖住。
@MainActor
final class TextReplacerTests: XCTestCase {
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        try await super.setUp()
        // 独立命名的剪贴板，不污染系统剪贴板；用完全局释放。
        pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
        pasteboard = nil
        try await super.tearDown()
    }

    func testReplacementFailsClosedWithoutSourceTarget() async {
        let replacer = TextReplacer(pasteboard: pasteboard)
        let result = await replacer.replace(
            CapturedText(text: "original", method: .forced), with: "translation"
        )
        guard case .failure(let error) = result else { return XCTFail("无目标时必须拒绝替换") }
        XCTAssertEqual(error, .targetUnavailable)
    }

    func testAccessibilityReplacementFailsClosedWithoutSavedElement() async {
        let replacer = TextReplacer(pasteboard: pasteboard)
        let result = await replacer.replace(
            CapturedText(
                text: "original", method: .accessibility,
                sourcePID: ProcessInfo.processInfo.processIdentifier,
                selectedRange: CapturedTextRange(location: 0, length: 8)
            ),
            with: "translation"
        )
        guard case .failure(let error) = result else { return XCTFail("缺少原元素时必须拒绝替换") }
        XCTAssertEqual(error, .targetUnavailable)
    }

    func testAccessibilityCaptureNeverFallsBackToBlindClipboardPath() async {
        var commandCCalls = 0
        var commandVCalls = 0
        let replacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            postCommandC: { _ in commandCCalls += 1; return true },
            postCommandV: { _ in commandVCalls += 1; return true },
            validateAccessibility: { _, _, _, _ in nil },
            prepareAccessibilityTarget: { _, _, _ in true },
            verifyAccessibilityReplacement: { _, _, _ in true }
        )
        let element = CapturedAXElement(AXUIElementCreateSystemWide())
        let invalidCases: [CapturedText] = [
            CapturedText(
                text: "original", method: .accessibility, sourcePID: 42,
                sourceElement: element,
                selectedRange: CapturedTextRange(location: 0, length: 8),
                isReplaceable: false
            ),
            CapturedText(
                text: "original", method: .accessibility, sourcePID: 42,
                sourceElement: element,
                selectedRange: nil,
                isReplaceable: true
            ),
            CapturedText(
                text: "original", method: .accessibility, sourcePID: 42,
                sourceElement: element,
                selectedRange: CapturedTextRange(location: 0, length: 0),
                isReplaceable: true
            ),
            CapturedText(
                text: "original", method: .accessibility, sourcePID: 42,
                sourceElement: nil,
                selectedRange: CapturedTextRange(location: 0, length: 8),
                isReplaceable: true
            ),
        ]
        for captured in invalidCases {
            let result = await replacer.replace(captured, with: "translation")
            guard case .failure(let error) = result else {
                return XCTFail("不可替换或缺范围的无障碍取词必须失败关闭")
            }
            XCTAssertEqual(error, .targetUnavailable)
        }
        XCTAssertEqual(commandCCalls, 0, "无障碍取词缺范围或不可写时绝不退化走 ⌘C 盲区路径")
        XCTAssertEqual(commandVCalls, 0, "无障碍取词缺范围或不可写时绝不发送 ⌘V")
    }

    /// AX 路径也必须按 ADR-0002/0003 向源 PID 定向投递 ⌘V；
    /// 只信 AXSelectedText 的成功返回会在某些输入框中出现“显示已替换，实际未写入”。
    func testAccessibilityReplacementDeliversTranslationThroughDirectedPaste() async {
        var pastedText: String?
        let replacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            postCommandC: { _ in XCTFail("AX 路径已验证选区，不应再复制"); return false },
            postCommandV: { [pasteboard] _ in
                pastedText = pasteboard?.string(forType: .string)
                return true
            },
            validateAccessibility: { _, _, _, _ in nil },
            prepareAccessibilityTarget: { _, _, _ in true },
            verifyAccessibilityReplacement: { _, _, text in pastedText == text }
        )
        pasteboard.setString("clipboard before replacement", forType: .string)
        let result = await replacer.replace(
            CapturedText(
                text: "你好", method: .accessibility, sourcePID: 42,
                sourceElement: CapturedAXElement(AXUIElementCreateSystemWide()),
                selectedRange: CapturedTextRange(location: 0, length: 2)
            ),
            with: "Hello"
        )

        guard case .success = result else { return XCTFail("已验证的 AX 选区应完成定向粘贴") }
        XCTAssertEqual(pastedText, "Hello", "成功状态必须来自真实定向粘贴")
        XCTAssertEqual(
            pasteboard.string(forType: .string), "clipboard before replacement",
            "替换后恢复用户原剪贴板"
        )
    }

    /// 用户点击非激活译文面板后，面板会成为 key window。此时仅向源 PID 投递 ⌘V
    /// 可能得到“事件投递成功”，但源输入框并没有真正接收粘贴。成功状态必须以目标
    /// 内容确实改变为准，不能只看 CGEvent.postToPid 已执行。
    func testAccessibilityReplacementRestoresSourceInputBeforePaste() async {
        var sourceInputIsReady = false
        var sourceInputValue = "你好"
        let replacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { [pasteboard] _ in
                if sourceInputIsReady {
                    sourceInputValue = pasteboard?.string(forType: .string) ?? sourceInputValue
                }
                return true
            },
            validateAccessibility: { _, _, _, _ in nil },
            prepareAccessibilityTarget: { _, _, _ in
                sourceInputIsReady = true
                return true
            },
            verifyAccessibilityReplacement: { _, _, text in sourceInputValue == text }
        )
        let result = await replacer.replace(
            CapturedText(
                text: "你好", method: .accessibility, sourcePID: 42,
                sourceElement: CapturedAXElement(AXUIElementCreateSystemWide()),
                selectedRange: CapturedTextRange(location: 0, length: 2)
            ),
            with: "Hello"
        )

        guard case .success = result else {
            return XCTFail("恢复源输入框后应完成替换")
        }
        XCTAssertEqual(sourceInputValue, "Hello")
    }

    func testAccessibilityReplacementDoesNotReportSuccessWhenPasteIsIgnored() async {
        let replacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in true },
            validateAccessibility: { _, _, _, _ in nil },
            prepareAccessibilityTarget: { _, _, _ in true },
            verifyAccessibilityReplacement: { _, _, _ in false }
        )
        let result = await replacer.replace(
            CapturedText(
                text: "你好", method: .accessibility, sourcePID: 42,
                sourceElement: CapturedAXElement(AXUIElementCreateSystemWide()),
                selectedRange: CapturedTextRange(location: 0, length: 2)
            ),
            with: "Hello"
        )

        guard case .failure(let error) = result else {
            return XCTFail("源输入框忽略粘贴时不能显示已替换")
        }
        XCTAssertEqual(error, .deliveryUnconfirmed)
    }

    /// 回归（替换原文误报）：点击译文面板后源 App 失焦，许多 App 失焦即不再上报
    /// AX 焦点元素（浏览器保留焦点是唯一例外）——恢复（prepare）之前的提前验证
    /// 必然误杀；必须先恢复再验证，恢复后的验证是唯一闸门（仍失败关闭）。
    func testAccessibilityReplacementRecoversFocusBeforeValidating() async {
        var events: [String] = []
        let replacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            postCommandC: { _ in XCTFail("AX 路径已验证选区，不应再复制"); return false },
            postCommandV: { _ in true },
            validateAccessibility: { _, _, _, _ in
                events.append("validate")
                // 恢复前模拟「面板已成 key、源 App 失焦」：焦点元素缺失
                return events.contains("prepare") ? nil : .targetUnavailable
            },
            prepareAccessibilityTarget: { _, _, _ in events.append("prepare"); return true },
            verifyAccessibilityReplacement: { _, _, _ in true }
        )
        let result = await replacer.replace(
            CapturedText(
                text: "你好", method: .accessibility, sourcePID: 42,
                sourceElement: CapturedAXElement(AXUIElementCreateSystemWide()),
                selectedRange: CapturedTextRange(location: 0, length: 2)
            ),
            with: "Hello"
        )

        guard case .success = result else {
            return XCTFail("恢复后验证通过即应替换成功，不能死在恢复前的提前验证")
        }
        XCTAssertEqual(events.first, "prepare", "必须先恢复焦点再验证")
    }

    /// 回归（替换原文误报「已变化」）：取词快照在管线入口已 trim 首尾空白/换行，
    /// 而活选区文本（Electron contenteditable 常见幽灵换行）是原文——同一选区
    /// 不应误判为「已变化」。剪贴板路径的核对同样要对齐修剪规则。
    func testClipboardReplacementToleratesPhantomTrailingNewline() async {
        let replacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            postCommandC: { [pasteboard] _ in
                // 模拟源 App 把带尾随换行的活选区写进剪贴板
                pasteboard?.clearContents()
                pasteboard?.setString("你好\n", forType: .string)
                return true
            },
            postCommandV: { _ in true }
        )
        pasteboard.setString("clipboard before replacement", forType: .string)
        let result = await replacer.replace(
            CapturedText(text: "你好", method: .forced, sourcePID: 42),
            with: "Hello"
        )

        guard case .success = result else {
            return XCTFail("活选区仅多幽灵换行时不应误报已变化")
        }
        XCTAssertEqual(
            pasteboard.string(forType: .string), "clipboard before replacement",
            "替换后恢复用户原剪贴板"
        )
    }

    func testAccessibilityReplacementPollsUntilFocusReturnsAndSkipsSleepWhenReadyImmediately() async {
        var immediateValidateCalls = 0
        let immediateReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in true },
            focusPollInterval: .milliseconds(250),
            validateAccessibility: { _, _, _, _ in
                immediateValidateCalls += 1
                return nil
            },
            prepareAccessibilityTarget: { _, _, _ in true },
            verifyAccessibilityReplacement: { _, _, _ in true }
        )
        let target = CapturedText(
            text: "你好", method: .accessibility, sourcePID: 42,
            sourceElement: CapturedAXElement(AXUIElementCreateSystemWide()),
            selectedRange: CapturedTextRange(location: 0, length: 2)
        )
        let start = ContinuousClock.now
        let immediateResult = await immediateReplacer.replace(target, with: "Hello")
        let elapsed = ContinuousClock.now - start
        guard case .success = immediateResult else {
            return XCTFail("首拍就绪时应完成替换")
        }
        XCTAssertEqual(immediateValidateCalls, 1)
        XCTAssertLessThan(
            elapsed, .milliseconds(100),
            "首拍焦点与选区已就绪时不应额外睡眠等待"
        )

        var delayedValidateCalls = 0
        let delayedReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in true },
            focusPollCount: 8,
            focusPollInterval: .milliseconds(5),
            validateAccessibility: { _, _, _, _ in
                delayedValidateCalls += 1
                return delayedValidateCalls < 4 ? .targetUnavailable : nil
            },
            prepareAccessibilityTarget: { _, _, _ in true },
            verifyAccessibilityReplacement: { _, _, _ in true }
        )
        let delayedResult = await delayedReplacer.replace(target, with: "Hello")
        guard case .success = delayedResult else {
            return XCTFail("前几拍尚未恢复焦点、后续拍恢复时应完成替换")
        }
        XCTAssertEqual(delayedValidateCalls, 4)
    }

    func testAccessibilityReplacementStopsPollingImmediatelyWhenFocusedElementBecomesUnwritableOrSelectionChanges() async {
        let pid = ProcessInfo.processInfo.processIdentifier
        let targetElement = AXUIElementCreateApplication(pid)
        let otherElement = AXUIElementCreateSystemWide()
        let captured = CapturedText(
            text: "你好", method: .accessibility, sourcePID: pid,
            sourceElement: CapturedAXElement(targetElement),
            selectedRange: CapturedTextRange(location: 2, length: 2)
        )

        let unwritableFixture = ReplacerAXFixture(
            focusedElement: targetElement,
            selectedText: "你好",
            selectedRange: CFRange(location: 2, length: 2),
            isWritable: false
        )
        let unwritableReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in XCTFail("不可写元素绝不能发送 ⌘V"); return false },
            focusPollCount: 8,
            focusPollInterval: .milliseconds(5),
            attributeRead: { unwritableFixture.read($0, $1) },
            attributeSettable: { unwritableFixture.isSettable($0, $1) }
        )
        let unwritableResult = await unwritableReplacer.replace(captured, with: "Hello")
        guard case .failure(let unwritableError) = unwritableResult else {
            return XCTFail("焦点已回到原元素但不可写时必须拒绝替换")
        }
        XCTAssertEqual(unwritableError, .targetUnavailable)
        XCTAssertEqual(
            unwritableFixture.focusQueries, 1,
            "焦点已回到原元素但控件不可写时应立即失败，不再继续后续轮询"
        )

        let changedTextFixture = ReplacerAXFixture(
            focusedElement: targetElement,
            selectedText: "别的内容",
            selectedRange: CFRange(location: 2, length: 2),
            isWritable: true
        )
        let changedTextReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in XCTFail("选区变化绝不能发送 ⌘V"); return false },
            focusPollCount: 8,
            focusPollInterval: .milliseconds(5),
            attributeRead: { changedTextFixture.read($0, $1) },
            attributeSettable: { changedTextFixture.isSettable($0, $1) }
        )
        let changedTextResult = await changedTextReplacer.replace(captured, with: "Hello")
        guard case .failure(let changedTextError) = changedTextResult else {
            return XCTFail("选区文字变化时必须拒绝替换")
        }
        XCTAssertEqual(changedTextError, .selectionChanged)
        XCTAssertEqual(
            changedTextFixture.focusQueries, 1,
            "选区文字变化时应立即返回 .selectionChanged，不再继续后续轮询"
        )

        let changedRangeFixture = ReplacerAXFixture(
            focusedElement: targetElement,
            selectedText: "你好",
            selectedRange: CFRange(location: 5, length: 2),
            isWritable: true
        )
        let changedRangeReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in XCTFail("选区范围变化绝不能发送 ⌘V"); return false },
            focusPollCount: 8,
            focusPollInterval: .milliseconds(5),
            attributeRead: { changedRangeFixture.read($0, $1) },
            attributeSettable: { changedRangeFixture.isSettable($0, $1) }
        )
        let changedRangeResult = await changedRangeReplacer.replace(captured, with: "Hello")
        guard case .failure(let changedRangeError) = changedRangeResult else {
            return XCTFail("选区范围变化时必须拒绝替换")
        }
        XCTAssertEqual(changedRangeError, .selectionChanged)
        XCTAssertEqual(
            changedRangeFixture.focusQueries, 1,
            "选区范围变化时应立即返回 .selectionChanged，不再继续后续轮询"
        )

        let unreadyFixture = ReplacerAXFixture(
            focusedElement: otherElement,
            selectedText: "你好",
            selectedRange: CFRange(location: 2, length: 2),
            isWritable: true
        )
        let unreadyReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in false },
            focusPollCount: 8,
            focusPollInterval: .milliseconds(2),
            attributeRead: { unreadyFixture.read($0, $1) },
            attributeSettable: { unreadyFixture.isSettable($0, $1) }
        )
        let unreadyResult = await unreadyReplacer.replace(captured, with: "Hello")
        guard case .failure(let unreadyError) = unreadyResult else {
            return XCTFail("8 拍仍未恢复焦点时必须返回目标不可用")
        }
        XCTAssertEqual(unreadyError, .targetUnavailable)
        XCTAssertEqual(unreadyFixture.focusQueries, 8, "焦点尚未回到原元素时应轮询满 8 次")

        let focusTimeoutFixture = ReplacerAXFixture(
            focusedElement: targetElement,
            selectedText: "你好",
            selectedRange: CFRange(location: 2, length: 2),
            isWritable: true,
            focusStatus: .cannotComplete
        )
        let focusTimeoutReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in XCTFail("AX 焦点查询超时时绝不能发送 ⌘V"); return false },
            focusPollCount: 8,
            focusPollInterval: .milliseconds(2),
            attributeRead: { focusTimeoutFixture.read($0, $1) },
            attributeSettable: { focusTimeoutFixture.isSettable($0, $1) }
        )
        let focusTimeoutResult = await focusTimeoutReplacer.replace(captured, with: "Hello")
        guard case .failure(let focusTimeoutError) = focusTimeoutResult else {
            return XCTFail("AX 焦点查询返回 .cannotComplete 时必须立即失败关闭")
        }
        XCTAssertEqual(focusTimeoutError, .targetUnavailable)
        XCTAssertEqual(
            focusTimeoutFixture.focusQueries, 1,
            "AX 焦点查询超时/报错时必须首拍即终止，不能重复轮询 8 次"
        )
    }

    func testAccessibilityReplacementVerifiesRangeStringBeforeFullValueAndFallsBackWhenUnsupported() async {
        let pid = ProcessInfo.processInfo.processIdentifier
        let targetElement = AXUIElementCreateApplication(pid)
        let captured = CapturedText(
            text: "你好", method: .accessibility, sourcePID: pid,
            sourceElement: CapturedAXElement(targetElement),
            selectedRange: CapturedTextRange(location: 3, length: 2)
        )

        let rangedFixture = ReplacerAXFixture(
            focusedElement: targetElement,
            selectedText: "你好",
            selectedRange: CFRange(location: 3, length: 2),
            isWritable: true,
            rangedStringStatus: .success,
            rangedStringValue: "Hello",
            fullValueText: "前缀Hello后缀"
        )
        let rangedReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in true },
            attributeRead: { rangedFixture.read($0, $1) },
            attributeSettable: { rangedFixture.isSettable($0, $1) },
            parameterizedAttributeRead: { rangedFixture.readParameterized($0, $1, $2) }
        )
        let rangedResult = await rangedReplacer.replace(captured, with: "Hello")
        guard case .success = rangedResult else {
            return XCTFail("范围属性返回匹配译文时应确认替换成功")
        }
        XCTAssertEqual(rangedFixture.parameterizedReads, 1)
        XCTAssertEqual(
            rangedFixture.lastQueriedRange,
            CapturedTextRange(location: 3, length: 5),
            "应仅读取原选区起点与译文 UTF-16 长度对应的范围"
        )
        XCTAssertEqual(
            rangedFixture.valueReads, 0,
            "范围读取参数化属性成功时不应回退拉取控件完整值"
        )

        let fallbackFixture = ReplacerAXFixture(
            focusedElement: targetElement,
            selectedText: "你好",
            selectedRange: CFRange(location: 3, length: 2),
            isWritable: true,
            rangedStringStatus: .parameterizedAttributeUnsupported,
            rangedStringValue: nil,
            fullValueText: "前abHello后缀"
        )
        let fallbackReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in true },
            attributeRead: { fallbackFixture.read($0, $1) },
            attributeSettable: { fallbackFixture.isSettable($0, $1) },
            parameterizedAttributeRead: { fallbackFixture.readParameterized($0, $1, $2) }
        )
        let fallbackResult = await fallbackReplacer.replace(captured, with: "Hello")
        guard case .success = fallbackResult else {
            return XCTFail("范围属性不支持时应回退读取控件完整文本完成确认")
        }
        XCTAssertEqual(fallbackFixture.parameterizedReads, 1)
        XCTAssertEqual(fallbackFixture.valueReads, 1)
    }

    func testSlowAccessibilityResponseRunsOffMainThreadAndTimeoutRestoresClipboard() async {
        let pid = ProcessInfo.processInfo.processIdentifier
        let targetElement = AXUIElementCreateApplication(pid)
        let captured = CapturedText(
            text: "你好", method: .accessibility, sourcePID: pid,
            sourceElement: CapturedAXElement(targetElement),
            selectedRange: CapturedTextRange(location: 0, length: 2)
        )

        let slowFixture = ReplacerAXFixture(
            focusedElement: targetElement,
            selectedText: "你好",
            selectedRange: CFRange(location: 0, length: 2),
            isWritable: true,
            rangedStringStatus: .success,
            rangedStringValue: "Hello",
            readDelaySeconds: 0.3
        )
        let slowReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in true },
            attributeRead: { slowFixture.read($0, $1) },
            attributeSettable: { slowFixture.isSettable($0, $1) },
            parameterizedAttributeRead: { slowFixture.readParameterized($0, $1, $2) }
        )

        var mainLoopTicks = 0
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated { mainLoopTicks += 1 }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }

        let slowResult = await slowReplacer.replace(captured, with: "Hello")
        guard case .success = slowResult else {
            return XCTFail("300ms 慢 AX 应答在超时内仍应完成替换")
        }
        XCTAssertFalse(slowFixture.observedOnMainThread, "跨进程 AX 调用必须在后台队列执行")
        XCTAssertGreaterThan(
            mainLoopTicks, 3,
            "后台等待 300ms 同步 AX 应答期间主运行循环不应被阻塞"
        )

        pasteboard.setString("clipboard before timeout", forType: .string)
        let timeoutFixture = ReplacerAXFixture(
            focusedElement: targetElement,
            selectedText: "你好",
            selectedRange: CFRange(location: 0, length: 2),
            isWritable: true,
            rangedStringStatus: .cannotComplete,
            rangedStringValue: nil,
            valueStatus: .cannotComplete
        )
        let timeoutReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in true },
            axTimeout: 0.05,
            attributeRead: { timeoutFixture.read($0, $1) },
            attributeSettable: { timeoutFixture.isSettable($0, $1) },
            parameterizedAttributeRead: { timeoutFixture.readParameterized($0, $1, $2) }
        )
        let timeoutResult = await timeoutReplacer.replace(captured, with: "Hello")
        guard case .failure(let timeoutError) = timeoutResult else {
            return XCTFail("核对阶段 AX 超时时必须失败关闭")
        }
        XCTAssertEqual(timeoutError, .deliveryUnconfirmed)
        XCTAssertEqual(
            pasteboard.string(forType: .string), "clipboard before timeout",
            "超时失败后必须完整恢复用户原剪贴板"
        )
    }
}

final class ReplacerAXFixture: @unchecked Sendable {
    private let lock = NSLock()
    var focusedElement: AXUIElement?
    var focusStatus: AXError
    var subroleStatus: AXError
    var subrole: String?
    var selectedText: String
    var selectedRange: CFRange
    var isWritable: Bool
    var rangedStringStatus: AXError
    var rangedStringValue: String?
    var valueStatus: AXError
    var fullValueText: String?
    let readDelaySeconds: TimeInterval
    private(set) var focusQueries = 0
    private(set) var valueReads = 0
    private(set) var parameterizedReads = 0
    private(set) var lastQueriedRange: CapturedTextRange?
    private(set) var observedOnMainThread = false

    init(
        focusedElement: AXUIElement?,
        selectedText: String,
        selectedRange: CFRange,
        isWritable: Bool,
        focusStatus: AXError = .success,
        subroleStatus: AXError = .success,
        subrole: String? = nil,
        rangedStringStatus: AXError = .parameterizedAttributeUnsupported,
        rangedStringValue: String? = nil,
        valueStatus: AXError = .success,
        fullValueText: String? = nil,
        readDelaySeconds: TimeInterval = 0
    ) {
        self.focusedElement = focusedElement
        self.focusStatus = focusStatus
        self.subroleStatus = subroleStatus
        self.subrole = subrole
        self.selectedText = selectedText
        self.selectedRange = selectedRange
        self.isWritable = isWritable
        self.rangedStringStatus = rangedStringStatus
        self.rangedStringValue = rangedStringValue
        self.valueStatus = valueStatus
        self.fullValueText = fullValueText
        self.readDelaySeconds = readDelaySeconds
    }

    func setFocus(element: AXUIElement?, status: AXError, subrole: String?) {
        lock.withLock {
            self.focusedElement = element
            self.focusStatus = status
            self.subrole = subrole
        }
    }

    func read(_ element: AXUIElement, _ name: CFString) -> AccessibilitySelectionReader.AttributeRead {
        let isMain = Thread.isMainThread
        let delay = readDelaySeconds
        if delay > 0 && name as String == kAXFocusedUIElementAttribute {
            Thread.sleep(forTimeInterval: delay)
        }
        return lock.withLock {
            if isMain { observedOnMainThread = true }
            switch name as String {
            case kAXFocusedUIElementAttribute:
                focusQueries += 1
                guard focusStatus == .success else { return (focusStatus, nil) }
                guard let focusedElement else { return (.noValue, nil) }
                return (.success, focusedElement)
            case kAXSubroleAttribute:
                guard subroleStatus == .success else { return (subroleStatus, nil) }
                return (.success, subrole.map { $0 as CFString })
            case kAXSelectedTextAttribute:
                return (.success, selectedText as CFString)
            case kAXSelectedTextRangeAttribute:
                var range = selectedRange
                return (.success, AXValueCreate(.cfRange, &range))
            case kAXValueAttribute:
                valueReads += 1
                guard valueStatus == .success, let fullValueText else { return (valueStatus, nil) }
                return (.success, fullValueText as CFString)
            case kAXWindowAttribute:
                return (.noValue, nil)
            default:
                return (.attributeUnsupported, nil)
            }
        }
    }

    func readParameterized(
        _ element: AXUIElement, _ name: CFString, _ parameter: CFTypeRef
    ) -> AccessibilitySelectionReader.AttributeRead {
        let isMain = Thread.isMainThread
        return lock.withLock {
            if isMain { observedOnMainThread = true }
            guard name as String == kAXStringForRangeParameterizedAttribute else {
                return (.parameterizedAttributeUnsupported, nil)
            }
            parameterizedReads += 1
            if CFGetTypeID(parameter) == AXValueGetTypeID() {
                var range = CFRange()
                if AXValueGetValue(unsafeDowncast(parameter, to: AXValue.self), .cfRange, &range) {
                    lastQueriedRange = CapturedTextRange(location: range.location, length: range.length)
                }
            }
            return (rangedStringStatus, rangedStringValue.map { $0 as CFString })
        }
    }

    func isSettable(_ element: AXUIElement, _ name: CFString) -> (status: AXError, settable: Bool) {
        let isMain = Thread.isMainThread
        return lock.withLock {
            if isMain { observedOnMainThread = true }
            return (.success, isWritable)
        }
    }
}
