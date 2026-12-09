import AppKit
import os
import XCTest
@testable import Glance

/// 无障碍盲区替换、进程身份校验、安全输入/密码框守卫与剪贴板冲突结算验证。
@MainActor
final class TextReplacerBlindAndGuardTests: XCTestCase {
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        try await super.setUp()
        pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
        pasteboard = nil
        try await super.tearDown()
    }

    func testBlindReplacementActivatesSourceAppBeforeCopyAndFailsWithoutTouchingClipboardWhenActivationFails() async {
        pasteboard.setString("clipboard before replacement", forType: .string)
        var events: [String] = []
        var sourceAppIsActive = false
        var pastedValue: String?
        let replacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { pid in
                XCTAssertEqual(pid, 42)
                events.append("activate")
                sourceAppIsActive = true
                return true
            },
            postCommandC: { [pasteboard] _ in
                events.append("copy")
                guard sourceAppIsActive else { return true }
                pasteboard?.clearContents()
                pasteboard?.setString("你好", forType: .string)
                return true
            },
            postCommandV: { [pasteboard] _ in
                events.append("paste")
                guard sourceAppIsActive else { return true }
                pastedValue = pasteboard?.string(forType: .string)
                return true
            }
        )
        let captured = CapturedText(text: "你好", method: .forced, sourcePID: 42)
        let result = await replacer.replace(captured, with: "Hello")
        guard case .success = result else {
            return XCTFail("盲区替换先激活源应用后应能正常复制核对并粘贴")
        }
        XCTAssertEqual(events, ["activate", "copy", "paste"], "盲区替换必须在合成 ⌘C 前先激活源应用")
        XCTAssertEqual(pastedValue, "Hello")
        XCTAssertEqual(pasteboard.string(forType: .string), "clipboard before replacement")

        let baselineChangeCount = pasteboard.changeCount
        var failedEvents: [String] = []
        let failingActivationReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in
                failedEvents.append("activate")
                return false
            },
            postCommandC: { _ in failedEvents.append("copy"); return true },
            postCommandV: { _ in failedEvents.append("paste"); return true }
        )
        let failedResult = await failingActivationReplacer.replace(captured, with: "Hello")
        guard case .failure(let error) = failedResult else {
            return XCTFail("盲区替换激活源应用失败时必须返回目标不可用")
        }
        XCTAssertEqual(error, .targetUnavailable)
        XCTAssertEqual(failedEvents, ["activate"], "激活失败时不得发送 ⌘C 或 ⌘V")
        XCTAssertEqual(
            pasteboard.changeCount, baselineChangeCount,
            "激活失败时不得借用或写剪贴板"
        )
    }

    func testReplacementRejectsMismatchedProcessIdentityBeforeCopyAndBeforePaste() async {
        let originalIdentity = ProcessIdentity(pid: 42, startedAt: 1_700_000_000)
        let restartedIdentity = ProcessIdentity(pid: 42, startedAt: 1_700_000_999)
        var commandCCalls = 0
        var commandVCalls = 0

        let mismatchedReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            processIdentity: { _ in restartedIdentity },
            activateApplication: { _ in true },
            postCommandC: { _ in commandCCalls += 1; return true },
            postCommandV: { _ in commandVCalls += 1; return true },
            validateAccessibility: { _, _, _, _ in nil },
            prepareAccessibilityTarget: { _, _, _ in true },
            verifyAccessibilityReplacement: { _, _, _ in true }
        )
        let axCaptured = CapturedText(
            text: "你好", method: .accessibility, sourcePID: 42,
            sourceIdentity: originalIdentity,
            sourceElement: CapturedAXElement(AXUIElementCreateSystemWide()),
            selectedRange: CapturedTextRange(location: 0, length: 2)
        )
        let forcedCaptured = CapturedText(
            text: "你好", method: .forced, sourcePID: 42,
            sourceIdentity: originalIdentity
        )

        let axResult = await mismatchedReplacer.replace(axCaptured, with: "Hello")
        guard case .failure(let axError) = axResult else {
            return XCTFail("源进程已重启时无障碍替换必须失败关闭")
        }
        XCTAssertEqual(axError, .targetUnavailable)

        let forcedResult = await mismatchedReplacer.replace(forcedCaptured, with: "Hello")
        guard case .failure(let forcedError) = forcedResult else {
            return XCTFail("源进程已重启时盲区替换必须失败关闭")
        }
        XCTAssertEqual(forcedError, .targetUnavailable)
        XCTAssertEqual(commandCCalls, 0)
        XCTAssertEqual(commandVCalls, 0)

        // 复制核对期间源进程重启（PID 被复用）：粘贴前复查必须拦截 ⌘V 并恢复剪贴板
        pasteboard.setString("clipboard before restart", forType: .string)
        var currentIdentity = originalIdentity
        let midFlightReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            processIdentity: { _ in currentIdentity },
            activateApplication: { _ in true },
            postCommandC: { [pasteboard] _ in
                commandCCalls += 1
                pasteboard?.clearContents()
                pasteboard?.setString("你好", forType: .string)
                currentIdentity = restartedIdentity
                return true
            },
            postCommandV: { _ in commandVCalls += 1; return true }
        )
        let midFlightResult = await midFlightReplacer.replace(forcedCaptured, with: "Hello")
        guard case .failure(let midFlightError) = midFlightResult else {
            return XCTFail("复制后、粘贴前源进程身份变化时必须拒绝粘贴")
        }
        XCTAssertEqual(midFlightError, .targetUnavailable)
        XCTAssertEqual(commandCCalls, 1)
        XCTAssertEqual(commandVCalls, 0, "进程身份变化后绝不能投递 ⌘V")
        XCTAssertEqual(
            pasteboard.string(forType: .string), "clipboard before restart",
            "中途拦截后必须通过 defer 自动恢复原剪贴板"
        )
    }

    func testAccessibilityAndBlindReplacementsEnforceSecureInputAndPasswordFocusGuards() async {
        let pid = ProcessInfo.processInfo.processIdentifier
        let targetElement = AXUIElementCreateApplication(pid)
        let axCaptured = CapturedText(
            text: "你好", method: .accessibility, sourcePID: pid,
            sourceElement: CapturedAXElement(targetElement),
            selectedRange: CapturedTextRange(location: 0, length: 2)
        )
        let blindCaptured = CapturedText(text: "你好", method: .forced, sourcePID: pid)

        // 1. AX 路径：焦点切入密码框或安全输入开启时立即失败，零合成按键
        let axPasswordFixture = ReplacerAXFixture(
            focusedElement: targetElement,
            selectedText: "你好",
            selectedRange: CFRange(location: 0, length: 2),
            isWritable: true,
            subrole: "AXSecureTextField"
        )
        var axCommandVCalls = 0
        let axPasswordReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { _ in false },
            postCommandV: { _ in axCommandVCalls += 1; return true },
            focusPollCount: 8,
            focusPollInterval: .milliseconds(5),
            attributeRead: { axPasswordFixture.read($0, $1) },
            attributeSettable: { axPasswordFixture.isSettable($0, $1) }
        )
        let axPasswordResult = await axPasswordReplacer.replace(axCaptured, with: "Hello")
        guard case .failure(let axPasswordError) = axPasswordResult else {
            return XCTFail("AX 焦点为密码框时必须拒绝替换")
        }
        XCTAssertEqual(axPasswordError, .targetUnavailable)
        XCTAssertEqual(axPasswordFixture.focusQueries, 1, "密码框焦点应立即终止，不继续轮询")
        XCTAssertEqual(axCommandVCalls, 0)

        // 2. 盲区路径：发送 ⌘C 前遇到安全输入、密码框或 AX 超时均拒绝且不碰剪贴板
        let baselineCount = pasteboard.changeCount
        var blindCommandCCalls = 0
        var blindCommandVCalls = 0

        let secureInputReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            secureInput: { true },
            activateApplication: { _ in true },
            postCommandC: { _ in blindCommandCCalls += 1; return true },
            postCommandV: { _ in blindCommandVCalls += 1; return true }
        )
        let secureInputResult = await secureInputReplacer.replace(blindCaptured, with: "Hello")
        guard case .failure(let secureInputError) = secureInputResult else {
            return XCTFail("安全输入开启时必须拒绝替换")
        }
        XCTAssertEqual(secureInputError, .targetUnavailable)
        XCTAssertEqual(blindCommandCCalls, 0)
        XCTAssertEqual(blindCommandVCalls, 0)
        XCTAssertEqual(pasteboard.changeCount, baselineCount)

        for disallowedFixture in [
            ReplacerAXFixture(
                focusedElement: targetElement, selectedText: "你好",
                selectedRange: CFRange(location: 0, length: 2), isWritable: true,
                subrole: "AXSecureTextField"
            ),
            ReplacerAXFixture(
                focusedElement: targetElement, selectedText: "你好",
                selectedRange: CFRange(location: 0, length: 2), isWritable: true,
                focusStatus: .cannotComplete
            ),
            ReplacerAXFixture(
                focusedElement: targetElement, selectedText: "你好",
                selectedRange: CFRange(location: 0, length: 2), isWritable: true,
                subroleStatus: .cannotComplete
            ),
        ] {
            let replacer = TextReplacer(
                pasteboard: pasteboard,
                processIsRunning: { _ in true },
                activateApplication: { _ in true },
                postCommandC: { _ in blindCommandCCalls += 1; return true },
                postCommandV: { _ in blindCommandVCalls += 1; return true },
                attributeRead: { disallowedFixture.read($0, $1) }
            )
            let result = await replacer.replace(blindCaptured, with: "Hello")
            guard case .failure(let disallowedError) = result else {
                return XCTFail("密码框或查询错误时必须拒绝替换")
            }
            XCTAssertEqual(disallowedError, .targetUnavailable)
            XCTAssertEqual(blindCommandCCalls, 0)
            XCTAssertEqual(blindCommandVCalls, 0)
            XCTAssertEqual(pasteboard.changeCount, baselineCount)
        }

        // 3. 盲区路径：无焦点或不支持无障碍（.noValue / .notImplemented）放行，但粘贴前切入密码框则拦截 ⌘V 并恢复剪贴板
        pasteboard.setString("clipboard before blind check", forType: .string)
        let blindSwitchFixture = ReplacerAXFixture(
            focusedElement: nil,
            selectedText: "你好",
            selectedRange: CFRange(location: 0, length: 2),
            isWritable: true,
            focusStatus: .notImplemented
        )
        let blindSwitchReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { [pasteboard] _ in
                blindCommandCCalls += 1
                pasteboard?.clearContents()
                pasteboard?.setString("你好", forType: .string)
                // 模拟复制期间焦点切入密码框
                blindSwitchFixture.setFocus(element: targetElement, status: .success, subrole: "AXSecureTextField")
                return true
            },
            postCommandV: { _ in blindCommandVCalls += 1; return true },
            attributeRead: { blindSwitchFixture.read($0, $1) }
        )
        let blindSwitchResult = await blindSwitchReplacer.replace(blindCaptured, with: "Hello")
        guard case .failure(let blindSwitchError) = blindSwitchResult else {
            return XCTFail("粘贴前复查发现密码框焦点必须失败关闭")
        }
        XCTAssertEqual(blindSwitchError, .targetUnavailable)
        XCTAssertEqual(blindCommandCCalls, 1, "复制前无 AX 焦点允许发送 ⌘C")
        XCTAssertEqual(blindCommandVCalls, 0, "粘贴前复查发现密码框焦点必须阻断 ⌘V")
        XCTAssertEqual(
            pasteboard.string(forType: .string), "clipboard before blind check",
            "粘贴前阻断后必须恢复原剪贴板"
        )
    }

    func testClipboardSettlementInReplacerDoesNotDuplicateWritesAndPreservesConflictCopy() async {
        pasteboard.setString("original clipboard", forType: .string)
        var copyAttempt = 0
        let conflictReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            postCommandC: { [pasteboard] _ in
                copyAttempt += 1
                pasteboard?.clearContents()
                pasteboard?.setString("你好", forType: .string)
                return true
            },
            postCommandV: { [pasteboard] _ in
                // 模拟粘贴确认期间用户进行了较新复制
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(5))
                    pasteboard?.clearContents()
                    pasteboard?.setString("user's newer copy", forType: .string)
                }
                return true
            }
        )
        let captured = CapturedText(text: "你好", method: .forced, sourcePID: 42)
        let conflictResult = await conflictReplacer.replace(captured, with: "Hello")
        guard case .failure(let conflictError) = conflictResult else {
            return XCTFail("粘贴确认期间剪贴板冲突必须失败关闭")
        }
        XCTAssertEqual(conflictError, .clipboardConflict)
        XCTAssertEqual(copyAttempt, 1)
        XCTAssertEqual(
            pasteboard.string(forType: .string), "user's newer copy",
            "冲突出口声明保留后，defer 不得覆盖较新复制"
        )
    }

    func testVerifyReplacementAbortsImmediatelyOnAXTimeoutWithoutFallingBackToValue() async {
        let pid = ProcessInfo.processInfo.processIdentifier
        let element = AXUIElementCreateApplication(pid)
        let fixture = ReplacerAXFixture(
            focusedElement: element,
            selectedText: "hello",
            selectedRange: CFRange(location: 0, length: 5),
            isWritable: true,
            rangedStringStatus: .cannotComplete,
            valueStatus: .success,
            fullValueText: "你好"
        )
        let replacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            secureInput: { false },
            activateApplication: { _ in true },
            postCommandV: { _ in true },
            attributeRead: { fixture.read($0, $1) },
            attributeSettable: { fixture.isSettable($0, $1) },
            parameterizedAttributeRead: { fixture.readParameterized($0, $1, $2) }
        )
        let captured = CapturedText(
            text: "hello", method: .accessibility,
            sourcePID: pid,
            sourceElement: CapturedAXElement(element),
            selectedRange: CapturedTextRange(location: 0, length: 5),
            isReplaceable: true
        )

        let result = await replacer.replace(captured, with: "你好")
        if case .failure(let failure) = result {
            XCTAssertEqual(failure, .deliveryUnconfirmed)
        } else {
            XCTFail("期望返回 deliveryUnconfirmed，实际成功")
        }
        XCTAssertEqual(fixture.parameterizedReads, 1, "首次 AX 超时应立即中止验证轮询，避免倍增卡顿")
        XCTAssertEqual(fixture.valueReads, 0, "rangedRead 遇到 AX 超时错误时不得继续回退读取 kAXValueAttribute")
    }

    func testBlindReplacementReturnsSentOutcomeRejectsReadOnlyStaticRoleAndRequiresFrontmostApp() async {
        let pid = ProcessInfo.processInfo.processIdentifier
        let element = AXUIElementCreateApplication(pid)
        let blindCaptured = CapturedText(text: "你好", method: .forced, sourcePID: pid)

        // 1. 盲区替换成功返回 .sent（区分于 AX 验证的 .verified）且临时写入带 TransientType
        var sawTransient = false
        let sentReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            isFrontmostApplication: { _ in true },
            postCommandC: { [pasteboard] _ in
                pasteboard?.clearContents()
                pasteboard?.setString("你好", forType: .string)
                return true
            },
            postCommandV: { [pasteboard] _ in
                sawTransient = pasteboard?.pasteboardItems?.first?.data(forType: PasteboardMarkers.transientType) != nil
                return true
            }
        )
        let sentResult = await sentReplacer.replace(blindCaptured, with: "Hello")
        XCTAssertEqual(sentResult, .success(.sent))
        XCTAssertTrue(sawTransient, "替换临时写入剪贴板须附带 TransientType 标记")

        // 2. 明确只读静态控件（AXStaticText 且不可写）拒绝盲区替换
        let readOnlyFixture = ReplacerAXFixture(
            focusedElement: element, selectedText: "你好",
            selectedRange: CFRange(location: 0, length: 2),
            isWritable: false
        )
        var copyCount = 0
        let readOnlyReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            isFrontmostApplication: { _ in true },
            postCommandC: { _ in copyCount += 1; return true },
            postCommandV: { _ in true },
            attributeRead: { el, attr in
                if attr == kAXRoleAttribute as CFString { return (.success, "AXStaticText" as CFTypeRef) }
                return readOnlyFixture.read(el, attr)
            },
            attributeSettable: { readOnlyFixture.isSettable($0, $1) }
        )
        let readOnlyResult = await readOnlyReplacer.replace(blindCaptured, with: "Hello")
        XCTAssertEqual(readOnlyResult, .failure(.targetUnavailable))
        XCTAssertEqual(copyCount, 0)

        // 3. 目标应用始终未切到前台时，盲区替换失败关闭且不发快捷键
        let unfocusedReplacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            activateApplication: { _ in true },
            isFrontmostApplication: { _ in false },
            postCommandC: { _ in copyCount += 1; return true },
            postCommandV: { _ in true },
            focusPollCount: 2,
            focusPollInterval: .milliseconds(2)
        )
        let unfocusedResult = await unfocusedReplacer.replace(blindCaptured, with: "Hello")
        XCTAssertEqual(unfocusedResult, .failure(.targetUnavailable))
        XCTAssertEqual(copyCount, 0)
    }

    func testVerifyReplacementRecoversFromInitialOutOfBoundsIllegalArgumentWhenTranslationIsLonger() async {
        let pid = ProcessInfo.processInfo.processIdentifier
        let element = AXUIElementCreateApplication(pid)
        let fixture = ReplacerAXFixture(
            focusedElement: element,
            selectedText: "hi",
            selectedRange: CFRange(location: 0, length: 2),
            isWritable: true,
            rangedStringStatus: .illegalArgument,
            valueStatus: .success,
            fullValueText: "hi"
        )
        let paramCalls = OSAllocatedUnfairLock(initialState: 0)
        let replacer = TextReplacer(
            pasteboard: pasteboard,
            processIsRunning: { _ in true },
            secureInput: { false },
            activateApplication: { _ in true },
            isFrontmostApplication: { _ in true },
            postCommandV: { _ in true },
            attributeRead: { fixture.read($0, $1) },
            attributeSettable: { fixture.isSettable($0, $1) },
            parameterizedAttributeRead: { _, _, _ in
                let call = paramCalls.withLock { state -> Int in
                    state += 1
                    return state
                }
                if call == 1 { return (.illegalArgument, nil) }
                return (.success, "much longer translation" as CFTypeRef)
            }
        )
        let captured = CapturedText(
            text: "hi", method: .accessibility, sourcePID: pid,
            sourceElement: CapturedAXElement(element),
            selectedRange: CapturedTextRange(location: 0, length: 2),
            isReplaceable: true
        )
        let result = await replacer.replace(captured, with: "much longer translation")
        XCTAssertEqual(result, .success(.verified), "首轮因译文更长导致范围越界（illegalArgument）应继续等待直至粘贴落地")
        XCTAssertEqual(paramCalls.withLock { $0 }, 2)
    }
}
