import Foundation
import os
import XCTest
@testable import Glance

/// #62 的可控流与时序验证：不等待真实 25 秒，不依赖真实网络。
@MainActor
final class FollowUpInterruptionTests: XCTestCase {
    func testCopyPreservesRawMarkdownAndAllVisibleTurnsWithoutConnectionCredentials() async throws {
        let port = ControlledFollowUpPort()
        let seed = FollowUpSeed.fixture(originalText: "```swift\nreturn 1\n```", initialExplanation: "**初始**\n\n`return` 返回值。")
        var savedKey = "private-key"
        let session = FollowUpSession(seed: seed, port: port, settingsForProvider: { _ in
            .ready(LLMSettings(baseURL: "https://private.unit.test", model: "private-model", apiKey: savedKey))
        }, deltaFlushInterval: 0)
        defer { session.close() }
        session.draft = "完整问题"
        session.submit()
        await waitUntil { port.calls.count == 1 }
        let completeID = try XCTUnwrap(session.turns.last?.id)
        XCTAssertNil(session.answerForCopy(turnID: completeID))
        port.finish(0, text: "# 回答\n\n```swift\nprint(1)\n```\n")
        await waitUntil { !session.isStreaming }
        XCTAssertEqual(session.answerForCopy(turnID: completeID), "# 回答\n\n```swift\nprint(1)\n```\n")
        session.draft = "停止问题"
        session.submit()
        await waitUntil { port.calls.count == 2 }
        port.yield(1, "**有用残留**")
        await waitUntil { session.turns.last?.answer == "**有用残留**" }
        XCTAssertTrue(session.transcriptForCopy?.contains("未完成：回答生成中") == true)
        session.stop()
        let stoppedID = try XCTUnwrap(session.turns.last?.id)
        XCTAssertEqual(session.answerForCopy(turnID: stoppedID), "**有用残留**")
        session.draft = "失败问题"
        session.submit()
        await waitUntil { port.calls.count == 3 }
        savedKey = "replacement-key"
        port.finish(2, text: "`半截`", error: LLMError(.http(status: 401, message: "Invalid API key: private-key")))
        await waitUntil { !session.isStreaming }
        XCTAssertTrue(session.turns.last?.incompleteMessage?.contains("Invalid API key: [已隐藏凭证]") == true)
        XCTAssertEqual(session.answerForCopy(turnID: try XCTUnwrap(session.turns.last?.id)), "`半截`")
        session.draft = "空回答问题"
        session.submit()
        await waitUntil { port.calls.count == 4 }
        port.finish(3)
        await waitUntil { !session.isStreaming }
        XCTAssertNil(session.answerForCopy(turnID: try XCTUnwrap(session.turns.last?.id)))
        XCTAssertNil(session.answerForCopy(turnID: UUID()))
        session.draft = "不复制未发送草稿"
        let transcript = try XCTUnwrap(session.transcriptForCopy)
        XCTAssertTrue(transcript.hasPrefix("## 原文\n\n```swift\nreturn 1\n```\n\n## 初始解释\n\n**初始**\n\n`return` 返回值。"))
        XCTAssertTrue(transcript.contains("## 问题 1\n\n完整问题\n\n## 回答 1\n\n# 回答\n\n```swift\nprint(1)\n```\n"))
        XCTAssertTrue(transcript.contains("## 问题 2\n\n停止问题\n\n## 回答 2\n\n**有用残留**\n\n未完成：已停止生成"))
        XCTAssertTrue(transcript.contains("## 问题 3\n\n失败问题\n\n## 回答 3\n\n`半截`\n\n未完成："))
        XCTAssertTrue(transcript.contains("空回答问题"))
        XCTAssertTrue(transcript.contains("服务没有返回任何回答"))
        for secret in ["private-key", "replacement-key", "private-model", "private.unit.test", "不复制未发送草稿"] {
            XCTAssertFalse(transcript.contains(secret))
        }
        XCTAssertEqual(port.calls.count, 4, "复制只读取内容，不请求")
        XCTAssertEqual(session.seed, seed)
        session.restart()
        XCTAssertEqual(session.transcriptForCopy, "## 原文\n\n```swift\nreturn 1\n```\n\n## 初始解释\n\n**初始**\n\n`return` 返回值。")
        XCTAssertNil(session.answerForCopy(turnID: stoppedID))
        session.close()
        XCTAssertNil(session.transcriptForCopy)
    }

    func testLongAnswerCompletesAndEntersSuccessfulHistoryWithoutClipping() async {
        let port = ControlledFollowUpPort()
        let session = makeSession(port: port)
        defer { session.close() }
        session.draft = "问题"
        session.submit()
        await waitUntil { port.calls.count == 1 }
        let answer = String(repeating: "👨‍👩‍👧‍👦", count: 30_001)
        port.finish(0, text: answer)
        await waitUntil { !session.isStreaming }
        XCTAssertEqual(session.turns.last?.answer, answer)
        XCTAssertTrue(session.turns.last?.isDone == true)
        XCTAssertNil(session.turns.last?.incompleteMessage)
        session.draft = "继续"
        session.submit()
        await waitUntil { port.calls.count == 2 }
        XCTAssertEqual(session.draft, "")
        XCTAssertNil(session.statusMessage)
        XCTAssertEqual(port.calls.last?.history, [FollowUpExchange(question: "问题", answer: answer)])
        port.finish(1, text: "后续回答")
        await waitUntil { session.turns.last?.isDone == true }
    }

    func testRestartBeforeStreamStartsDoesNotRequestOrReopenClosedSession() async {
        let port = ControlledFollowUpPort()
        let session = makeSession(port: port)
        session.draft = "尚未发出的请求"
        session.submit()
        session.restart()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertTrue(port.calls.isEmpty)
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertEqual(session.draft, "")
        session.close()
        session.restart()
        session.draft = "关窗后的问题"
        session.submit()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertTrue(port.calls.isEmpty)
        XCTAssertFalse(session.canSend)
    }

    func testLongSeedCanSendAgainAfterExplicitRestart() async {
        let port = ControlledFollowUpPort()
        let seed = FollowUpSeed.fixture(originalText: String(repeating: "文", count: 30_000), initialExplanation: String(repeating: "释", count: 30_000))
        let session = FollowUpSession(seed: seed, port: port, settingsForProvider: { _ in .ready(LLMSettings(apiKey: "k")) })
        defer { session.close() }
        for index in 0..<2 {
            session.draft = "问题"
            session.submit()
            await waitUntil { port.calls.count == index + 1 }
            XCTAssertEqual(session.draft, "")
            XCTAssertNil(session.statusMessage)
            XCTAssertEqual(port.calls.last?.history, [])
            port.finish(index, text: "完整回答")
            await waitUntil { session.turns.last?.isDone == true }
            session.restart()
            XCTAssertEqual(session.seed, seed)
            XCTAssertTrue(session.turns.isEmpty)
            XCTAssertNil(session.statusMessage)
        }
        XCTAssertEqual(port.calls.count, 2)
    }

    func testRestartClearsAllLaterTurnsAndDraftButPreservesSeedAndOtherWindow() async throws {
        for lateError in [false, true] {
            let port = ControlledFollowUpPort()
            let session = makeSession(port: port, deltaFlushInterval: 3600)
            let otherPort = ControlledFollowUpPort()
            let other = makeSession(port: otherPort)
            defer { session.close(); other.close() }
            let seed = session.seed
            session.draft = "成功问题"
            session.submit()
            await waitUntil { port.calls.count == 1 }
            port.finish(0, text: "完整回答")
            await waitUntil { session.turns.last?.isDone == true }
            session.draft = "失败问题"
            session.submit()
            await waitUntil { port.calls.count == 2 }
            port.finish(1, text: "失败残留", error: LLMError(.network("失败")))
            await waitUntil { !session.isStreaming }
            session.draft = "生成中问题"
            session.submit()
            await waitUntil { port.calls.count == 3 }
            port.yield(2, "缓冲里的旧内容")
            session.draft = "下一条草稿"
            other.draft = "另一窗口的问题"
            other.submit()
            await waitUntil { otherPort.calls.count == 1 }

            session.restart()
            XCTAssertEqual(session.seed, seed)
            XCTAssertEqual(session.turns, [])
            XCTAssertEqual(session.draft, "")
            XCTAssertNil(session.statusMessage)
            XCTAssertFalse(session.isStreaming)
            XCTAssertFalse(session.canSend)
            XCTAssertTrue(other.isStreaming)
            await waitUntil { port.wasCancelled(2) }
            XCTAssertEqual(port.calls.count, 3, "重置不自动请求")
            session.draft = "重置后的第一问"
            session.submit()
            await waitUntil { port.calls.count == 4 }
            XCTAssertEqual(port.calls.last?.history, [])
            port.finish(2, text: "迟到旧增量", error: lateError ? LLMError(.network("迟到错误")) : nil)
            port.finish(3, text: "新的完整回答")
            await waitUntil { session.turns.last?.isDone == true }
            XCTAssertEqual(session.turns.count, 1)
            XCTAssertEqual(session.turns.last?.answer, "新的完整回答")
            XCTAssertEqual(session.seed, seed, "不改写初始解释与收藏起点")
            XCTAssertTrue(other.isStreaming)
        }
    }

    func testLongUnicodeAnswerKeepsStreamingUntilExplicitStopAndStaysOutOfHistory() async throws {
        for flushInterval in [0.0, 3600.0] {
            let port = ControlledFollowUpPort()
            let time = ManualFollowUpTime()
            let session = makeSession(port: port, time: time, deltaFlushInterval: flushInterval)
            defer { session.close(); time.releaseAll() }
            session.draft = "原问题"
            session.submit()
            await waitUntil { port.calls.count == 1 && time.waiters.count == 1 }
            let prefix = String(repeating: "文", count: 30_000)
            let readsBeforeFirst = time.reads
            port.yield(0, prefix + "e")
            await waitUntil { time.reads > readsBeforeFirst }
            let readsBeforeSecond = time.reads
            port.yield(0, "\u{301}👨‍👩‍👧‍👦🇨🇳继续生成的尾巴")
            await waitUntil { time.reads > readsBeforeSecond }
            XCTAssertTrue(session.isStreaming, "跨过旧回答上限不应由本机停止")
            XCTAssertFalse(port.wasCancelled(0))
            session.stop()
            let turn = try XCTUnwrap(session.turns.last)
            XCTAssertEqual(turn.answer, prefix + "e\u{301}👨‍👩‍👧‍👦🇨🇳继续生成的尾巴")
            XCTAssertEqual(turn.status, .stopped)
            XCTAssertTrue(turn.canCopyAnswer)
            XCTAssertEqual(session.answerForCopy(turnID: turn.id), turn.answer)
            XCTAssertTrue(session.transcriptForCopy?.contains("未完成：已停止生成") == true)
            await waitUntil { port.wasCancelled(0) }
            session.draft = "新的问题"
            session.submit()
            await waitUntil { port.calls.count == 2 }
            XCTAssertEqual(port.calls.last?.history, [])
            port.finish(0, text: "迟到增量", error: LLMError(.network("迟到错误")))
            port.finish(1, text: "新回答")
            await waitUntil { session.turns.last?.isDone == true }
            XCTAssertEqual(session.turns.first?.answer, turn.answer)
            XCTAssertEqual(session.turns.last?.answer, "新回答")
        }
    }

    func testLongAnswerPreservesUnicodeAcrossIncrementBoundaries() async {
        for flushInterval in [0.0, 3600.0] {
            let port = ControlledFollowUpPort()
            let time = ManualFollowUpTime()
            let session = makeSession(port: port, time: time, deltaFlushInterval: flushInterval)
            defer { session.close(); time.releaseAll() }
            session.draft = "问题"
            session.submit()
            await waitUntil { port.calls.count == 1 && time.waiters.count == 1 }
            // 组合字符、CRLF 与国旗跨增量到达；长回答正常结束时全文保持原样。
            let prefix = String(repeating: "文", count: 30_000)
            let readsBeforeFirst = time.reads
            port.yield(0, prefix + "e")
            await waitUntil { time.reads > readsBeforeFirst }
            let readsBeforeSecond = time.reads
            port.yield(0, "\u{301}\r")
            await waitUntil { time.reads > readsBeforeSecond }
            let readsBeforeThird = time.reads
            port.yield(0, "\n\u{1F1E8}")
            await waitUntil { time.reads > readsBeforeThird }
            port.finish(0, text: "\u{1F1F3}")
            await waitUntil { !session.isStreaming }
            XCTAssertTrue(session.turns.last?.isDone == true)
            XCTAssertEqual(session.turns.last?.answer, prefix + "e\u{301}\r\n🇨🇳")
            XCTAssertEqual(session.turns.last?.answer.count, 30_003)
        }
    }

    func testImmediateStopRetryAndCloseBeforeRequestStarts() async throws {
        let port = ControlledFollowUpPort()
        let session = makeSession(port: port)
        session.draft = "尚未开始的问题"
        session.submit()
        let id = try XCTUnwrap(session.turns.last?.id)
        session.stop()
        XCTAssertEqual(session.turns.last?.status, .stopped)
        XCTAssertFalse(session.turns.last?.canCopyAnswer == true)
        session.retry(turnID: id)
        await waitUntil { port.calls.count == 1 }
        XCTAssertEqual(port.calls.first?.question, "尚未开始的问题", "已取消任务不能发出请求")
        port.finish(0, text: "重试成功")
        await waitUntil { session.turns.last?.isDone == true }
        session.draft = "关窗前提交"
        session.submit()
        session.close()
        session.draft = "关闭后迟到的提交"
        session.submit()
        session.retry(turnID: id)
        session.stop()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(port.calls.count, 1)
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertFalse(session.canSend, "已关闭会话不能复活")
    }

    func testLateDeltasErrorsAndEndCannotOverwriteRetryOrNewQuestion() async throws {
        for retry in [true, false] {
            for lateError in [true, false] {
                let port = ControlledFollowUpPort()
                let session = makeSession(port: port)
                defer { session.close() }
                session.draft = "旧问题"
                session.submit()
                await waitUntil { port.calls.count == 1 }
                port.yield(0, "旧残留")
                await waitUntil { session.turns.last?.answer == "旧残留" }
                let oldID = try XCTUnwrap(session.turns.last?.id)
                session.stop()
                await waitUntil { port.wasCancelled(0) }
                if retry { session.retry(turnID: oldID) }
                else { session.draft = "新问题"; session.submit() }
                await waitUntil { port.calls.count == 2 }
                XCTAssertFalse(session.turns.last?.canCopyAnswer == true, "生成中不提供复制就绪")
                port.yield(0, "迟到文字")
                port.finish(0, error: lateError ? LLMError(.network("迟到错误")) : nil)
                port.yield(1, "新回答")
                await waitUntil { session.turns.last?.answer == "新回答" }
                XCTAssertTrue(session.isStreaming)
                XCTAssertNil(session.turns.last?.incompleteMessage)
                XCTAssertEqual(port.calls.last?.history, [])
                if !retry {
                    XCTAssertFalse(session.canRetry(turnID: oldID))
                    session.retry(turnID: oldID)
                    XCTAssertEqual(session.turns.first?.answer, "旧残留")
                }
                session.close()
                port.finish(1, text: "关窗后的回答", error: LLMError(.network("关窗后错误")))
                for _ in 0..<10 { await Task.yield() }
                XCTAssertTrue(session.turns.isEmpty)
            }
        }
    }

    func testRetryRefusalPreservesResidualAndDraftThenRepairWorks() async throws {
        let port = ControlledFollowUpPort()
        var settings: StrictProviderSettings = .ready(LLMSettings(apiKey: "old"))
        let session = FollowUpSession(seed: .fixture(), port: port, settingsForProvider: { _ in settings }, deltaFlushInterval: 0)
        defer { session.close() }
        session.draft = "重试同一问题"
        session.submit()
        await waitUntil { port.calls.count == 1 }
        port.finish(0, text: "有用残留", error: LLMError(.network("网络失败")))
        await waitUntil { !session.isStreaming }
        let id = try XCTUnwrap(session.turns.last?.id)
        let original = session.turns
        session.draft = "待发送草稿"
        for unavailable in [StrictProviderSettings.serviceUnavailable, .connectionIncomplete] {
            settings = unavailable
            session.retry(turnID: id)
            XCTAssertEqual(session.turns, original)
            XCTAssertEqual(session.draft, "待发送草稿")
            XCTAssertNotNil(session.statusMessage)
            XCTAssertTrue(session.canRetry(turnID: id))
            XCTAssertEqual(port.calls.count, 1)
        }
        settings = .ready(LLMSettings(apiKey: "fixed"))
        session.retry(turnID: id)
        await waitUntil { port.calls.count == 2 }
        XCTAssertEqual(session.turns.last?.answer, "")
        XCTAssertEqual(port.calls.last?.settings.apiKey, "fixed")
        port.finish(1, text: "完整新回答")
        await waitUntil { session.turns.last?.isDone == true }
        XCTAssertNil(session.statusMessage)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(session.turns.last?.answer, "完整新回答")
        XCTAssertEqual(session.draft, "待发送草稿")
    }

    func testCopyReadinessAndRetryForEveryIncompleteOutcome() async throws {
        for text in ["", " \n ", "有用回答"] {
            for error in [nil, LLMError(.incompleteTranslation), LLMError(.network("失败"))] {
                let port = ControlledFollowUpPort()
                let session = makeSession(port: port)
                defer { session.close() }
                session.draft = "同一问题"
                session.submit()
                await waitUntil { port.calls.count == 1 }
                port.finish(0, text: text, error: error)
                await waitUntil { !session.isStreaming }
                let turn = try XCTUnwrap(session.turns.last)
                let success = error == nil && text == "有用回答"
                XCTAssertEqual(turn.isDone, success)
                XCTAssertEqual(turn.isIncomplete, !success)
                XCTAssertEqual(turn.canCopyAnswer, text == "有用回答")
                XCTAssertEqual(session.answerForCopy(turnID: turn.id), text == "有用回答" ? text : nil)
                XCTAssertEqual(session.canRetry(turnID: turn.id), !success)
                if !success {
                    XCTAssertTrue(turn.incompleteMessage?.contains("未完成") == true)
                    session.retry(turnID: turn.id)
                    await waitUntil { port.calls.count == 2 }
                    port.finish(1, text: "完整重试")
                    await waitUntil { session.turns.last?.isDone == true }
                    XCTAssertEqual(session.turns.count, 1)
                    XCTAssertEqual(port.calls.last?.history, [])
                    XCTAssertEqual(session.turns.last?.answer, "完整重试")
                }
            }
        }
    }

    func testStopFlushesReceivedBufferedDelta() async throws {
        let port = ControlledFollowUpPort()
        let time = ManualFollowUpTime()
        let session = makeSession(port: port, time: time, deltaFlushInterval: 3600)
        defer { session.close(); time.releaseAll() }
        session.draft = "停止前的问题"
        session.submit()
        await waitUntil { time.waiters.count == 1 }
        let reads = time.reads
        port.yield(0, "已经接收但尚未显示")
        await waitUntil { time.reads > reads }
        XCTAssertEqual(session.turns.last?.answer, "")
        session.draft = "下一条草稿"
        session.stop()
        XCTAssertEqual(session.turns.last?.answer, "已经接收但尚未显示")
        XCTAssertEqual(session.turns.last?.status, .stopped)
        XCTAssertTrue(session.turns.last?.canCopyAnswer == true)
        XCTAssertEqual(session.draft, "下一条草稿")
        await waitUntil { port.wasCancelled(0) }
    }

    func testStallFailureKeepsCopyableResidualOutOfSuccessfulHistory() async throws {
        let port = ControlledFollowUpPort()
        let time = ManualFollowUpTime()
        let session = makeSession(port: port, time: time, deltaFlushInterval: 3600)
        defer { session.close(); time.releaseAll() }
        session.draft = "停滞问题"
        session.submit()
        await waitUntil { time.waiters.count == 1 }
        let reads = time.reads
        port.yield(0, "缓存里的回答")
        await waitUntil { time.reads > reads }
        time.advance(by: .seconds(25))
        time.wake()
        await waitUntil { !session.isStreaming }
        XCTAssertEqual(session.turns.last?.answer, "缓存里的回答")
        XCTAssertTrue(session.turns.last?.incompleteMessage?.contains("25 秒") == true)
        XCTAssertEqual(session.answerForCopy(turnID: try XCTUnwrap(session.turns.last?.id)), "缓存里的回答")
        XCTAssertTrue(session.transcriptForCopy?.contains("未完成：追问服务未响应（25 秒无新内容）") == true)
        XCTAssertTrue(session.turns.last?.canCopyAnswer == true)
        await waitUntil { port.wasCancelled(0) }
        session.draft = "换一个问题"
        session.submit()
        await waitUntil { port.calls.count == 2 }
        XCTAssertEqual(port.calls.last?.history, [])
        port.finish(1, text: "新回答")
        await waitUntil { session.turns.last?.isDone == true }
        XCTAssertFalse(session.canRetry(turnID: session.turns[0].id))
    }

    func testFinishReasonErrorsUseAnswerWordingInsteadOfTranslationWording() async throws {
        let port = ControlledFollowUpPort()
        let session = makeSession(port: port)
        defer { session.close() }

        let errors: [LLMError] = [
            LLMError(.truncated(.maxTokens)),
            LLMError(.truncated(.contextWindowExceeded)),
            LLMError(.contentFiltered),
            LLMError(.refused()),
            LLMError(.thinkingOnly),
            LLMError(.unsupportedStopReason("pause_turn")),
        ]
        for (index, error) in errors.enumerated() {
            session.draft = "问题 \(index)"
            session.submit()
            await waitUntil { port.calls.count == index + 1 }
            port.finish(index, error: error)
            await waitUntil { !session.isStreaming }
            let message = try XCTUnwrap(session.turns.last?.failureMessage)
            XCTAssertTrue(message.contains("回答"), "错误文案应使用「回答」：\(message)")
            XCTAssertFalse(message.contains("译文"), "追问错误文案不应混入「译文」：\(message)")
        }
    }

    private func makeSession(port: ControlledFollowUpPort, time: ManualFollowUpTime? = nil, deltaFlushInterval: TimeInterval = 0) -> FollowUpSession {
        FollowUpSession(seed: .fixture(), port: port, settingsForProvider: { _ in .ready(LLMSettings(apiKey: "k")) }, deltaFlushInterval: deltaFlushInterval,
                        now: { time?.now() ?? ContinuousClock.now },
                        waitForStallCheck: {
                            if let time { await time.wait() }
                            else { try await Task.sleep(for: .milliseconds(250)) }
                        })
    }
}

/// 生产流端口替身：请求被取消后仍允许生产者尝试发送，用于迟到交错验证。
private final class ControlledFollowUpPort: FollowUpPort, @unchecked Sendable {
    struct Call {
        let history: [FollowUpExchange]
        let question: String
        let settings: LLMSettings
        let continuation: LLMStream.Continuation
    }
    private let lock = NSLock()
    private var records: [Call] = []
    private var cancellations: Set<Int> = []
    var calls: [Call] { lock.withLock { records } }
    func wasCancelled(_ index: Int) -> Bool { lock.withLock { cancellations.contains(index) } }

    func stream(seed: FollowUpSeed, history: [FollowUpExchange], question: String, settings: LLMSettings) throws -> LLMStream {
        LLMStream { continuation in
            let index = lock.withLock {
                records.append(Call(history: history, question: question, settings: settings, continuation: continuation))
                return records.count - 1
            }
            continuation.onTermination = { [weak self] termination in
                if case .cancelled = termination {
                    _ = self?.lock.withLock { self?.cancellations.insert(index) }
                }
            }
        }
    }
    func yield(_ index: Int, _ text: String) { calls[index].continuation.yield(.text(text)) }
    func finish(_ index: Int, text: String = "", error: LLMError? = nil) {
        let continuation = calls[index].continuation
        if !text.isEmpty { continuation.yield(.text(text)) }
        if let error { continuation.finish(throwing: error) }
        else { continuation.finish() }
    }
}

/// 手动单调时钟与检查唤醒；故意不自动响应任务取消，以模拟旧看门狗迟到。
@MainActor
private final class ManualFollowUpTime: Sendable {
    private struct ClockState {
        var instant = ContinuousClock.now
        var reads = 0
    }

    private let clock = OSAllocatedUnfairLock(initialState: ClockState())
    private(set) var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []

    nonisolated var reads: Int { clock.withLock { $0.reads } }
    nonisolated func now() -> ContinuousClock.Instant {
        clock.withLock { state in
            state.reads += 1
            return state.instant
        }
    }
    nonisolated func advance(by duration: Duration) {
        clock.withLock { $0.instant += duration }
    }
    func wait() async {
        await withCheckedContinuation { waiters.append((UUID(), $0)) }
    }
    func wake(id: UUID? = nil) {
        guard let index = id.flatMap({ id in waiters.firstIndex { $0.id == id } }) ?? waiters.indices.first else { return }
        waiters.remove(at: index).continuation.resume()
    }
    func releaseAll() {
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.continuation.resume() }
    }
}
