import Foundation
import os
import XCTest
@testable import Glance

@MainActor
final class StreamExecutionTests: XCTestCase {
    func testIndependentExecutionsAndDeallocationCancelOnlyTheirOwnStream() async {
        var first: StreamExecution? = StreamExecution(deltaFlushInterval: 3600, flushFirstDeltaImmediately: false)
        let isReleased = { [weak first] in first == nil }
        let second = StreamExecution(deltaFlushInterval: 3600, flushFirstDeltaImmediately: false)
        let firstSource = ExecutionSource()
        let firstLog = ExecutionLog()
        firstSource.continuation.onTermination = { termination in
            if case .cancelled = termination {
                Task { @MainActor in firstLog.events.append("producer cancelled") }
            }
        }
        let secondSource = ExecutionSource()
        let secondLog = ExecutionLog()
        first?.start(prepare: { .send(commit: {}, makeStream: { firstSource.stream }) }, receive: firstLog.receive)
        second.start(prepare: { .send(commit: {}, makeStream: { secondSource.stream }) }, receive: secondLog.receive)
        firstSource.continuation.yield(.text("丢弃的内容"))
        secondSource.continuation.yield(.text("另一会话"))
        await waitUntil { firstLog.firstDeltaAt != nil && secondLog.firstDeltaAt != nil }
        first = nil
        XCTAssertTrue(isReleased(), "挂起的消费任务不能延长 module 生命周期")
        await waitUntil { firstLog.events.contains("producer cancelled") }
        XCTAssertEqual(firstLog.events, ["first", "producer cancelled"])
        XCTAssertNil(secondLog.end)
        secondSource.continuation.finish()
        await waitUntil { secondLog.end == "completed" }
        XCTAssertEqual(secondLog.text, "另一会话")
    }

    func testFailureAndUpstreamCancellationFlushBeforeEndingWhileEmptyStreamHasNoFirstDelta() async {
        for error: Error in [LLMError(.network("连接中断")), CancellationError()] {
            let execution = StreamExecution(deltaFlushInterval: 3600, flushFirstDeltaImmediately: false)
            let source = ExecutionSource()
            let log = ExecutionLog()
            execution.start(prepare: { .send(commit: {}, makeStream: { source.stream }) }, receive: log.receive)
            source.continuation.yield(.text("已收到"))
            source.continuation.finish(throwing: error)
            await waitUntil { log.end != nil }
            XCTAssertEqual(log.events, ["first", "text:已收到", error is CancellationError ? "cancelled" : "failed:连接中断"])
        }
        let execution = StreamExecution()
        let source = ExecutionSource()
        let log = ExecutionLog()
        execution.start(prepare: { .send(commit: {}, makeStream: { source.stream }) }, receive: log.receive)
        source.continuation.yield(.text(""))
        source.continuation.finish()
        await waitUntil { log.end != nil }
        XCTAssertEqual(log.events, ["completed"])
    }

    func testDiscardedPreparationCannotCommitOrCreateAStreamAndDoesNotStartWatchdog() async {
        let time = ExecutionTime()
        let execution = StreamExecution(now: time.now, waitForStallCheck: time.wait)
        defer { execution.discard(); time.releaseAll() }
        let preparation = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let commits = OSAllocatedUnfairLock<Int>(initialState: 0)
        let streamCreations = OSAllocatedUnfairLock<Int>(initialState: 0)
        let discarded = ExecutionLog()
        execution.start(prepare: {
            await withCheckedContinuation { continuation in
                preparation.withLock { $0 = continuation }
            }
            return .send(commit: { commits.withLock { $0 += 1 } }, makeStream: {
                streamCreations.withLock { $0 += 1 }
                return ExecutionSource().stream
            })
        }, receive: discarded.receive)
        await waitUntil { preparation.withLock { $0 != nil } }
        XCTAssertTrue(time.waiters.isEmpty, "准备期间不运行流的停滞期限")
        execution.discard()
        let current = ExecutionLog()
        execution.start(prepare: { .skip(commit: { commits.withLock { $0 += 1 } }) }, receive: current.receive)
        await waitUntil { commits.withLock { $0 } == 1 }
        preparation.withLock { continuation -> CheckedContinuation<Void, Never>? in
            let pending = continuation
            continuation = nil
            return pending
        }?.resume()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(commits.withLock { $0 }, 1)
        XCTAssertEqual(streamCreations.withLock { $0 }, 0)
        XCTAssertTrue(discarded.events.isEmpty)
        XCTAssertTrue(current.events.isEmpty, "跳过发送只提交领域状态，不报告流终态")
        XCTAssertTrue(time.waiters.isEmpty)
    }

    func testStallDeadlineResetsOnlyOnContentAndFlushesBeforeFailure() async {
        let time = ExecutionTime()
        let execution = StreamExecution(
            deltaFlushInterval: 3600,
            flushFirstDeltaImmediately: false,
            now: time.now,
            waitForStallCheck: time.wait
        )
        defer { execution.discard(); time.releaseAll() }
        let source = ExecutionSource()
        let log = ExecutionLog()
        execution.start(prepare: { .send(commit: {}, makeStream: { source.stream }) }, receive: log.receive)
        await waitUntil { time.waiters.count == 1 }
        time.advance(by: .seconds(24))
        source.continuation.yield(.text("缓存内容"))
        await waitUntil { log.firstDeltaAt != nil }
        time.wake()
        await waitUntil { time.waiters.count == 1 }
        time.advance(by: .seconds(24))
        source.continuation.yield(.text(""))
        time.wake()
        await waitUntil { time.waiters.count == 1 }
        XCTAssertNil(log.end)
        XCTAssertEqual(log.text, "")
        time.advance(by: .seconds(1))
        time.wake()
        await waitUntil { log.end != nil }
        XCTAssertEqual(log.events, ["first", "text:缓存内容", "stalled"])
    }

    func testLateWatchdogCannotStopReplacementRequest() async throws {
        let time = ExecutionTime()
        let execution = StreamExecution(now: time.now, waitForStallCheck: time.wait)
        defer { execution.discard(); time.releaseAll() }
        let old = ExecutionLog()
        let oldSource = ExecutionSource()
        execution.start(prepare: { .send(commit: {}, makeStream: { oldSource.stream }) }, receive: old.receive)
        await waitUntil { time.waiters.count == 1 }
        let oldWaiter = try XCTUnwrap(time.waiters.first?.id)
        let current = ExecutionLog()
        let currentSource = ExecutionSource()
        execution.start(prepare: { .send(commit: {}, makeStream: { currentSource.stream }) }, receive: current.receive)
        await waitUntil { time.waiters.count == 2 }
        time.advance(by: .seconds(25))
        time.wake(id: oldWaiter)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(current.end)
        XCTAssertTrue(old.events.isEmpty)
        currentSource.continuation.yield(.text("有效内容"))
        currentSource.continuation.finish()
        await waitUntil { current.end == "completed" }
        XCTAssertEqual(current.text, "有效内容")
    }

    func testFlushThresholdRequiresANonemptyDeltaAndFirstDeltaPrecedesText() async {
        let time = ExecutionTime()
        let execution = StreamExecution(now: time.now)
        defer { execution.discard(); time.releaseAll() }
        let source = ExecutionSource()
        let log = ExecutionLog()
        execution.start(prepare: { .send(commit: {}, makeStream: { source.stream }) }, receive: log.receive)
        source.continuation.yield(.text("甲"))
        await waitUntil { log.text == "甲" }
        XCTAssertEqual(log.firstDeltaAt, time.instant)
        XCTAssertEqual(log.events, ["first", "text:甲"], "标准 50ms 窗口下首字不等待合并窗口即刻显示")
        time.advance(by: .milliseconds(49))
        let reads = time.reads
        source.continuation.yield(.text("乙"))
        await waitUntil { time.reads > reads }
        XCTAssertEqual(log.text, "甲", "后续增量仍遵守 50ms 合并窗口")
        time.advance(by: .milliseconds(1))
        source.continuation.yield(.text(""))
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(log.text, "甲", "静默经过门槛及空增量都不冲刷")
        source.continuation.yield(.text("丙"))
        await waitUntil { log.text == "甲乙丙" }
        XCTAssertEqual(log.events, ["first", "text:甲", "text:甲乙丙"])
        source.continuation.finish()
        await waitUntil { log.end == "completed" }
    }

    func testStopFlushesButDiscardDropsBufferedContentAndLateEvents() async {
        let execution = StreamExecution(deltaFlushInterval: 3600, flushFirstDeltaImmediately: false)
        let stopped = ExecutionLog()
        let first = ExecutionSource()
        execution.start(prepare: { .send(commit: {}, makeStream: { first.stream }) }, receive: stopped.receive)
        first.continuation.yield(.text("保留"))
        await waitUntil { stopped.events == ["first"] }
        execution.stop()
        XCTAssertEqual(stopped.events, ["first", "text:保留", "stopped"])

        let discarded = ExecutionLog()
        let second = ExecutionSource()
        execution.start(prepare: { .send(commit: {}, makeStream: { second.stream }) }, receive: discarded.receive)
        second.continuation.yield(.text("丢弃"))
        await waitUntil { discarded.events == ["first"] }
        execution.discard()
        first.continuation.finish(throwing: LLMError(.network("旧错误")))
        second.continuation.yield(.text("迟到"))
        second.continuation.finish()

        let current = ExecutionLog()
        let third = ExecutionSource()
        execution.start(prepare: { .send(commit: {}, makeStream: { third.stream }) }, receive: current.receive)
        third.continuation.yield(.text("新内容"))
        third.continuation.finish()
        await waitUntil { current.end == "completed" }
        XCTAssertEqual(current.events, ["first", "text:新内容", "completed"])
        XCTAssertEqual(discarded.events, ["first"])
        XCTAssertEqual(stopped.end, "stopped")
    }

    func testCompletionPublishesBufferedTextBeforeTerminal() async {
        let execution = StreamExecution(deltaFlushInterval: 3600, flushFirstDeltaImmediately: false)
        var received: [String] = []
        execution.start(prepare: {
            .send(commit: {}, makeStream: {
                LLMStream { continuation in
                    continuation.yield(.text("你"))
                    continuation.yield(.text("好"))
                    continuation.finish()
                }
            })
        }, receive: { event in
            switch event {
            case .thinking: received.append("thinking")
            case .firstNonemptyDelta: received.append("first")
            case .text(let text): received.append("text:\(text)")
            case .ended(.completed): received.append("completed")
            case .ended: received.append("unexpected end")
            }
        })
        await waitUntil { received.last == "completed" }
        XCTAssertEqual(received, ["first", "text:你好", "completed"])
    }

    func testThinkingSignalEmitsThinkingBeforeFirstDeltaAndKeepsWatchdogAliveUntilThinkingStops() async {
        let time = ExecutionTime()
        let execution = StreamExecution(deltaFlushInterval: 0, now: time.now, waitForStallCheck: time.wait)
        defer { execution.discard(); time.releaseAll() }
        let source = ExecutionSource()
        let log = ExecutionLog()
        execution.start(prepare: { .send(commit: {}, makeStream: { source.stream }) }, receive: log.receive)
        await waitUntil { time.waiters.count == 1 }

        // 第 20 秒收到第一次思考活动：发出 .thinking 并刷新停滞计时。
        time.advance(by: .seconds(20))
        source.continuation.yield(.thinking)
        await waitUntil { log.events == ["thinking"] }
        XCTAssertNil(log.firstDeltaAt, "思考信号不应计入首字到达时间")

        // 再过 20 秒（累计 40 秒 > 25 秒超时）唤醒看门狗：因第 20 秒刷新过，距上次活动仅 20 秒，不断流。
        time.advance(by: .seconds(20))
        time.wake()
        await waitUntil { time.waiters.count == 1 }
        XCTAssertNil(log.end, "持续思考超过 25 秒不应被误判为停滞")

        // 第 40 秒再次收到思考活动：不重复发出 .thinking，但继续刷新停滞计时。
        let readsBeforeSecondThinking = time.reads
        source.continuation.yield(.thinking)
        await waitUntil { time.reads > readsBeforeSecondThinking }
        time.advance(by: .seconds(20))
        time.wake()
        await waitUntil { time.waiters.count == 1 }
        XCTAssertEqual(log.events, ["thinking"])
        XCTAssertNil(log.end)

        // 第 60 秒首个可见文本增量到达：此刻才记录 firstNonemptyDelta。
        let firstTokenInstant = time.instant
        source.continuation.yield(.text("正文"))
        await waitUntil { log.text == "正文" }
        XCTAssertEqual(log.firstDeltaAt, firstTokenInstant)
        XCTAssertEqual(log.events, ["thinking", "first", "text:正文"])

        // 正文到达后的思考信号不再发出 .thinking，但若此后彻底断流满 25 秒仍判定停滞。
        let readsBeforePostTextThinking = time.reads
        source.continuation.yield(.thinking)
        await waitUntil { time.reads > readsBeforePostTextThinking }
        time.advance(by: .seconds(25))
        time.wake()
        await waitUntil { log.end == "stalled" }
        XCTAssertEqual(log.events, ["thinking", "first", "text:正文", "stalled"])
    }

    func testThinkingThrottleCoalescesRapidBurstsUsingInjectedClock() async {
        let time = ExecutionTime()
        let execution = StreamExecution(deltaFlushInterval: 0, stallTimeout: 25, now: time.now, waitForStallCheck: time.wait)
        defer { execution.discard(); time.releaseAll() }
        let source = ExecutionSource()
        let log = ExecutionLog()
        execution.start(prepare: { .send(commit: {}, makeStream: { source.stream }) }, receive: log.receive)
        await waitUntil { time.waiters.count == 1 }

        // 第 10 秒首次思考被接受，lastDeltaAt = t0 + 10s。
        time.advance(by: .seconds(10))
        source.continuation.yield(.thinking)
        await waitUntil { log.events == ["thinking"] }

        // 200ms 后（小于 500ms 节流窗口）的突发思考应被节流忽略，不推进 lastDeltaAt。
        time.advance(by: .milliseconds(200))
        let readsBeforeThrottledThinking = time.reads
        source.continuation.yield(.thinking)
        await waitUntil { time.reads > readsBeforeThrottledThinking }

        // 推进到 t0 + 35s（距第 10 秒满 25 秒，但距被节流的 10.2 秒仅 24.8 秒）：应判定停滞。
        time.advance(by: .milliseconds(24_800))
        time.wake()
        await waitUntil { log.end == "stalled" }
        XCTAssertEqual(log.events, ["thinking", "stalled"])
    }

    func testWatchdogFlushesBufferedTailDuringMidStreamPauseWhenFlushWindowElapsed() async {
        let time = ExecutionTime()
        let execution = StreamExecution(now: time.now, waitForStallCheck: time.wait)
        defer { execution.discard(); time.releaseAll() }
        let source = ExecutionSource()
        let log = ExecutionLog()
        execution.start(prepare: { .send(commit: {}, makeStream: { source.stream }) }, receive: log.receive)
        await waitUntil { time.waiters.count == 1 }

        // 首字在 60ms 到达（超过 50ms 初始窗口），立即冲刷显示。
        time.advance(by: .milliseconds(60))
        source.continuation.yield(.text("首字"))
        await waitUntil { log.text == "首字" }

        // 随后在 20ms 后到达尾部字符（未满 50ms 窗口，暂存缓冲区），模型进入句中短暂停顿。
        time.advance(by: .milliseconds(20))
        let readsBeforeTail = time.reads
        source.continuation.yield(.text("尾部"))
        await waitUntil { time.reads > readsBeforeTail }
        XCTAssertEqual(log.text, "首字", "未满 50ms 窗口时暂存缓冲")

        // 经过 20ms（距上次冲刷 40ms < 50ms）看门狗唤醒：尚未满冲刷窗口，不冲刷。
        time.advance(by: .milliseconds(20))
        time.wake()
        await waitUntil { time.waiters.count == 1 }
        XCTAssertEqual(log.text, "首字")

        // 再经过 15ms（距上次冲刷 55ms >= 50ms）看门狗唤醒：无需等待下一批增量，立即补刷尾部缓冲。
        time.advance(by: .milliseconds(15))
        time.wake()
        await waitUntil { log.text == "首字尾部" && time.waiters.count == 1 }
        XCTAssertNil(log.end)

        source.continuation.finish()
        await waitUntil { log.end == "completed" }
        XCTAssertEqual(log.events, ["first", "text:首字", "text:首字尾部", "completed"])
    }

    func testAdaptiveFlushWindowWidensWithAccumulatedLengthWhileCustomIntervalStaysFixed() async {
        let time = ExecutionTime()
        let execution = StreamExecution(now: time.now, waitForStallCheck: time.wait)
        defer { execution.discard(); time.releaseAll() }
        let source = ExecutionSource()
        let log = ExecutionLog()
        execution.start(prepare: { .send(commit: {}, makeStream: { source.stream }) }, receive: log.receive)
        await waitUntil { time.waiters.count == 1 }

        // 1) 首字到达（网络往返 50ms）即时冲刷，< 1500 字保持 50ms 窗口。
        time.advance(by: .milliseconds(50))
        let chunk700 = String(repeating: "甲", count: 700)
        source.continuation.yield(.text(chunk700))
        await waitUntil { log.text.count == 700 }

        time.advance(by: .milliseconds(50))
        let chunk700More = String(repeating: "乙", count: 700)
        source.continuation.yield(.text(chunk700More))
        await waitUntil { log.text.count == 1400 }

        // 2) 累积达 1600 字（1500..<4000 档，窗口 100ms）：60ms 不冲刷，满 100ms 才冲刷。
        time.advance(by: .milliseconds(60))
        let readsAt1400 = time.reads
        let chunk200 = String(repeating: "丙", count: 200)
        source.continuation.yield(.text(chunk200))
        await waitUntil { time.reads > readsAt1400 }
        XCTAssertEqual(log.text.count, 1400, "1500..<4000 字档在 60ms 时不冲刷")

        time.advance(by: .milliseconds(40))
        source.continuation.yield(.text("丁"))
        await waitUntil { log.text.count == 1601 }

        // 3) 累积达 4101 字（>= 4000 档，窗口 180ms）：120ms 不冲刷，满 180ms 才冲刷。
        time.advance(by: .milliseconds(120))
        let readsAt1601 = time.reads
        let chunk2500 = String(repeating: "戊", count: 2500)
        source.continuation.yield(.text(chunk2500))
        await waitUntil { time.reads > readsAt1601 }
        XCTAssertEqual(log.text.count, 1601, ">= 4000 字档在 120ms 时不冲刷")

        time.advance(by: .milliseconds(60))
        source.continuation.yield(.text("己"))
        await waitUntil { log.text.count == 4102 }

        source.continuation.finish()
        await waitUntil { log.end == "completed" }
    }

    func testStartOffMainPreparesOffMainThreadPreservesThinkingHookAndDeallocatesCleanly() async {
        let time = ExecutionTime()
        var execution: StreamExecution? = StreamExecution(now: time.now, waitForStallCheck: time.wait)
        let isReleased = { [weak execution] in execution == nil }
        let preparedOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let committedOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let source = ExecutionSource()
        let log = ExecutionLog()
        source.continuation.onTermination = { termination in
            if case .cancelled = termination {
                Task { @MainActor in log.events.append("producer cancelled") }
            }
        }

        execution?.startOffMain(prepare: {
            preparedOnMain.withLock { $0 = Thread.isMainThread }
            return .send(
                commit: {
                    committedOnMain.withLock { $0 = Thread.isMainThread }
                },
                makeStream: { source.stream }
            )
        }, receive: log.receive)

        source.continuation.yield(.thinking)
        await waitUntil { log.events == ["thinking"] && time.waiters.count == 1 }
        XCTAssertEqual(preparedOnMain.withLock { $0 }, false)
        XCTAssertEqual(committedOnMain.withLock { $0 }, true)

        source.continuation.yield(.text("首字"))
        await waitUntil { log.text == "首字" }
        XCTAssertEqual(log.events, ["thinking", "first", "text:首字"])

        execution = nil
        time.releaseAll()
        XCTAssertTrue(isReleased(), "挂起中的 startOffMain 消费任务不能延长 execution 生命周期")
        await waitUntil { log.events.contains("producer cancelled") }
    }

    func testStartOffMainDiscardedPreparationNeverCommitsOrOpensStream() async {
        let execution = StreamExecution()
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let commits = OSAllocatedUnfairLock<Int>(initialState: 0)
        let streamCreations = OSAllocatedUnfairLock<Int>(initialState: 0)
        let log = ExecutionLog()

        execution.startOffMain(prepare: {
            await withCheckedContinuation { continuation in
                gate.withLock { $0 = continuation }
            }
            return .send(
                commit: { commits.withLock { $0 += 1 } },
                makeStream: {
                    streamCreations.withLock { $0 += 1 }
                    return ExecutionSource().stream
                }
            )
        }, receive: log.receive)

        await waitUntil { gate.withLock { $0 != nil } }
        execution.discard()
        gate.withLock { continuation -> CheckedContinuation<Void, Never>? in
            let pending = continuation
            continuation = nil
            return pending
        }?.resume()

        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(commits.withLock { $0 }, 0)
        XCTAssertEqual(streamCreations.withLock { $0 }, 0)
        XCTAssertTrue(log.events.isEmpty)
    }

    func testExplicitFlushFirstDeltaFlagControlsFirstDeltaRegardlessOfIntervalValue() async {
        let time = ExecutionTime()
        let immediateWithLargeWindow = StreamExecution(
            deltaFlushInterval: 3600,
            flushFirstDeltaImmediately: true,
            now: time.now
        )
        let immediateSource = ExecutionSource()
        let immediateLog = ExecutionLog()
        immediateWithLargeWindow.start(
            prepare: { .send(commit: {}, makeStream: { immediateSource.stream }) },
            receive: immediateLog.receive
        )
        immediateSource.continuation.yield(.text("首"))
        await waitUntil { immediateLog.text == "首" }
        XCTAssertEqual(immediateLog.events, ["first", "text:首"])
        immediateSource.continuation.finish()
        await waitUntil { immediateLog.end == "completed" }

        let deferredWithStandardValue = StreamExecution(
            deltaFlushInterval: StreamExecution.standardDeltaFlushInterval,
            flushFirstDeltaImmediately: false,
            now: time.now
        )
        let deferredSource = ExecutionSource()
        let deferredLog = ExecutionLog()
        deferredWithStandardValue.start(
            prepare: { .send(commit: {}, makeStream: { deferredSource.stream }) },
            receive: deferredLog.receive
        )
        deferredSource.continuation.yield(.text("缓"))
        await waitUntil { deferredLog.firstDeltaAt != nil }
        XCTAssertEqual(deferredLog.text, "")
        XCTAssertEqual(deferredLog.events, ["first"])
        deferredSource.continuation.finish()
        await waitUntil { deferredLog.end == "completed" }
        XCTAssertEqual(deferredLog.events, ["first", "text:缓", "completed"])
    }

    func testStartOffMainOpensSendOffMainStreamOffMainThreadAndCancelsOnDiscard() async {
        let execution = StreamExecution()
        let openedOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let consumedOnMain = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let source = ExecutionSource()
        let log = ExecutionLog()

        execution.startOffMain(prepare: {
            .send(commit: {}, makeStream: {
                openedOnMain.withLock { $0 = Thread.isMainThread }
                return source.stream
            })
        }, receive: { event in
            consumedOnMain.withLock { $0.append(Thread.isMainThread) }
            log.receive(event)
        })

        await waitUntil { openedOnMain.withLock { $0 != nil } }
        XCTAssertEqual(openedOnMain.withLock { $0 }, false)
        source.continuation.yield(.text("异步首字"))
        source.continuation.finish()
        await waitUntil { log.end == "completed" }
        XCTAssertEqual(log.text, "异步首字")
        XCTAssertTrue(consumedOnMain.withLock { !$0.isEmpty && $0.allSatisfy { $0 } })

        let cancelled = OSAllocatedUnfairLock<Bool>(initialState: false)
        let streamOpened = DispatchSemaphore(value: 0)
        let discardedStream = LLMStream { continuation in
            continuation.onTermination = { _ in
                cancelled.withLock { $0 = true }
            }
        }
        execution.startOffMain(prepare: {
            .send(commit: {}, makeStream: {
                streamOpened.signal()
                return discardedStream
            })
        }, receive: { _ in })

        XCTAssertEqual(
            streamOpened.wait(timeout: .now() + 2),
            .success,
            "sendOffMain must execute makeStream off-main even while MainActor is synchronously busy"
        )
        execution.discard()
        await waitUntil { cancelled.withLock { $0 } }
    }

    func testContinuousThinkingHeartbeatsEnforceMaxStreamDuration() async {
        let time = ExecutionTime()
        let log = ExecutionLog()
        let source = ExecutionSource()
        let execution = StreamExecution(
            stallTimeout: 10,
            maxStreamDuration: 30,
            now: time.now,
            waitForStallCheck: time.wait
        )
        defer { time.releaseAll() }

        execution.start(prepare: {
            .send(commit: {}, makeStream: { source.stream })
        }, receive: log.receive)
        await waitUntil { !time.waiters.isEmpty }

        for _ in 0..<3 {
            source.continuation.yield(.thinking)
            await Task.yield()
            time.advance(by: .seconds(9))
            time.wake()
            await waitUntil { !time.waiters.isEmpty }
            XCTAssertNil(log.end, "未超过总时长上限前，持续 thinking 心跳应保活")
        }

        source.continuation.yield(.thinking)
        await Task.yield()
        time.advance(by: .seconds(4))
        time.wake()
        await waitUntil { log.end == "stalled" }
        XCTAssertEqual(log.end, "stalled", "持续 thinking 超过总流式时长上限必须触发 stalled")
    }

    func testPrepareTimeoutCancelsHungPrepareAndReportsStalled() async {
        let log = ExecutionLog()
        let execution = StreamExecution(prepareTimeout: 0.05)

        execution.start(prepare: {
            try? await Task.sleep(for: .seconds(5))
            return .skip(commit: {})
        }, receive: log.receive)

        await waitUntil({ log.end == "stalled" }, timeout: 1.0)
        XCTAssertEqual(log.end, "stalled", "prepare 阶段挂起超时后必须终止并回报 stalled")
    }
}

private final class ExecutionSource: Sendable {
    let stream: LLMStream
    let continuation: LLMStream.Continuation
    init() {
        (stream, continuation) = LLMStream.makeStream()
    }
}

@MainActor
private final class ExecutionLog {
    var events: [String] = []
    var text = ""
    var end: String?
    var firstDeltaAt: ContinuousClock.Instant?
    func receive(_ event: StreamExecution.Event) {
        switch event {
        case .thinking:
            events.append("thinking")
        case .firstNonemptyDelta(let instant):
            firstDeltaAt = instant
            events.append("first")
        case .text(let text):
            self.text = text
            events.append("text:\(text)")
        case .ended(let end):
            let value: String = switch end {
            case .completed: "completed"
            case .stopped: "stopped"
            case .cancelled: "cancelled"
            case .stalled: "stalled"
            case .failed(let error): "failed:\(error.localizedDescription)"
            }
            self.end = value
            events.append(value)
        }
    }
}

/// 时间与唤醒 adapter 故意允许取消后的等待晚到，验证执行身份隔离。
@MainActor
private final class ExecutionTime: Sendable {
    private struct ClockState {
        var instant = ContinuousClock.now
        var reads = 0
    }

    private let clock = OSAllocatedUnfairLock(initialState: ClockState())
    private(set) var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []

    nonisolated var instant: ContinuousClock.Instant { clock.withLock { $0.instant } }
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
