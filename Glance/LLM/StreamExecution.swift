import Foundation

@MainActor
final class StreamExecution {
    static let standardDeltaFlushInterval: TimeInterval = 0.05
    static let mediumDeltaFlushInterval: TimeInterval = 0.10
    static let longDeltaFlushInterval: TimeInterval = 0.18
    static let mediumFlushCharacterThreshold = 1500
    static let longFlushCharacterThreshold = 4000
    static let standardStallTimeout: TimeInterval = 25
    static let standardMaxStreamDuration: TimeInterval = 300

    enum Preparation: Sendable {
        case send(
            commit: @MainActor () -> Void,
            makeStream: @Sendable () throws -> LLMStream
        )
        case skip(commit: @MainActor () -> Void)
    }

    enum Event {
        case thinking
        case firstNonemptyDelta(at: ContinuousClock.Instant)
        case text(String)
        case ended(End)
    }

    enum End {
        case completed, stopped, cancelled, stalled
        case failed(Error)
    }

    private struct WeakOwner: @unchecked Sendable {
        weak var value: StreamExecution?
    }

    private final class Request {
        let id = UUID()
        var task: Task<Void, Never>?
        var stallTask: Task<Void, Never>?
        var prepareTimeoutTask: Task<Void, Never>?
        var onCancel: (() -> Void)?
        var receive: ((Event) -> Void)?
        var text = ""
        var settledCharacterCount = 0
        var buffer = ""
        var bufferCharacterCount = 0
        var hasDelta = false
        var isThinking = false
        var startedAt = ContinuousClock.now
        var lastFlush = ContinuousClock.now
        var lastDeltaAt = ContinuousClock.now
        var lastThinkingAt: ContinuousClock.Instant?

        init(onCancel: (() -> Void)? = nil, receive: @escaping (Event) -> Void) {
            self.onCancel = onCancel
            self.receive = receive
        }

        func cancel() {
            let cancelHandler = onCancel
            onCancel = nil
            cancelHandler?()
            task?.cancel()
            task = nil
            stallTask?.cancel()
            stallTask = nil
            prepareTimeoutTask?.cancel()
            prepareTimeoutTask = nil
            receive = nil
        }
    }

    private let fixedFlushInterval: TimeInterval?
    private let flushFirstDeltaImmediately: Bool
    private let now: @Sendable () -> ContinuousClock.Instant
    private let stallTimeout: TimeInterval
    private let maxStreamDuration: TimeInterval
    private let prepareTimeout: TimeInterval?
    private let waitForStallCheck: () async throws -> Void
    private var request: Request?

    init(
        deltaFlushInterval: TimeInterval? = nil,
        flushFirstDeltaImmediately: Bool = true,
        stallTimeout: TimeInterval = StreamExecution.standardStallTimeout,
        maxStreamDuration: TimeInterval = StreamExecution.standardMaxStreamDuration,
        prepareTimeout: TimeInterval? = nil,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        waitForStallCheck: @escaping () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }
    ) {
        self.fixedFlushInterval = deltaFlushInterval
        self.flushFirstDeltaImmediately = flushFirstDeltaImmediately
        self.now = now
        self.stallTimeout = stallTimeout
        self.maxStreamDuration = maxStreamDuration
        self.prepareTimeout = prepareTimeout
        self.waitForStallCheck = waitForStallCheck
    }

    func start(
        onCancel: (() -> Void)? = nil,
        prepare: @escaping () async throws -> Preparation,
        receive: @escaping (Event) -> Void
    ) {
        let (requestID, owner) = beginRequest(onCancel: onCancel, receive: receive)
        request?.task = Task { @MainActor in
            await Self.runOnMain(owner: owner, requestID: requestID, prepare: prepare)
        }
    }

    func startOffMain(
        onCancel: (() -> Void)? = nil,
        prepare: @escaping @Sendable () async throws -> Preparation,
        receive: @escaping (Event) -> Void
    ) {
        let (requestID, owner) = beginRequest(onCancel: onCancel, receive: receive)
        request?.task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            await Self.runOffMain(owner: owner, requestID: requestID, prepare: prepare)
        }
    }

    func stop() {
        guard let request else { return }
        finish(request, with: .stopped)
    }

    func discard() {
        let previous = request
        request = nil
        previous?.cancel()
    }

    private func beginRequest(
        onCancel: (() -> Void)?,
        receive: @escaping (Event) -> Void
    ) -> (UUID, WeakOwner) {
        discard()
        let current = Request(onCancel: onCancel, receive: receive)
        request = current
        if let prepareTimeout, prepareTimeout > 0 {
            let timeout = prepareTimeout
            current.prepareTimeoutTask = Task { @MainActor [weak self, weak current] in
                do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                guard let self, let current, self.request === current, !Task.isCancelled else { return }
                GlanceLog.translation.error("翻译准备阶段超时（\(Int(timeout.rounded()), privacy: .public)s）")
                self.finish(current, with: .stalled)
            }
        }
        return (current.id, WeakOwner(value: self))
    }

    private static func runOnMain(
        owner: WeakOwner,
        requestID: UUID,
        prepare: () async throws -> Preparation
    ) async {
        let stream: LLMStream
        do {
            guard owner.value?.request?.id == requestID else { return }
            switch try await prepare() {
            case .skip(let commit):
                owner.value?.commitSkip(commit, for: requestID)
                return
            case .send(let commit, let makeStream):
                guard owner.value?.attachStream(commit: commit, for: requestID) == true else { return }
                stream = try makeStream()
            }
        } catch is CancellationError {
            owner.value?.finish(requestID: requestID, with: .cancelled)
            return
        } catch {
            owner.value?.finish(requestID: requestID, with: .failed(error))
            return
        }
        await consume(stream, owner: owner, requestID: requestID)
    }

    private nonisolated static func runOffMain(
        owner: WeakOwner,
        requestID: UUID,
        prepare: @Sendable () async throws -> Preparation
    ) async {
        let stream: LLMStream
        do {
            let preparation = try await prepare()
            try Task.checkCancellation()
            switch preparation {
            case .skip(let commit):
                await owner.value?.commitSkip(commit, for: requestID)
                return
            case .send(let commit, let makeStream):
                let prepared = try makeStream()
                guard !Task.isCancelled,
                      await owner.value?.attachStream(commit: commit, for: requestID) == true else {
                    cancelStream(prepared)
                    return
                }
                stream = prepared
            }
        } catch is CancellationError {
            await owner.value?.finish(requestID: requestID, with: .cancelled)
            return
        } catch {
            await owner.value?.finish(requestID: requestID, with: .failed(error))
            return
        }
        await consume(stream, owner: owner, requestID: requestID)
    }

    private static func consume(_ stream: LLMStream, owner: WeakOwner, requestID: UUID) async {
        do {
            for try await chunk in stream {
                guard let execution = owner.value, let current = execution.request, current.id == requestID else { return }
                execution.handle(chunk, for: current)
            }
            owner.value?.finish(requestID: requestID, with: .completed)
        } catch is CancellationError {
            owner.value?.finish(requestID: requestID, with: .cancelled)
        } catch {
            owner.value?.finish(requestID: requestID, with: .failed(error))
        }
    }

    private func commitSkip(_ commit: @MainActor () -> Void, for requestID: UUID) {
        guard let current = request, current.id == requestID else { return }
        current.prepareTimeoutTask?.cancel()
        current.prepareTimeoutTask = nil
        commit()
        if request === current { discard() }
    }

    private func attachStream(commit: @MainActor () -> Void, for requestID: UUID) -> Bool {
        guard let current = request, current.id == requestID else { return false }
        current.prepareTimeoutTask?.cancel()
        current.prepareTimeoutTask = nil
        commit()
        guard request === current else { return false }
        let startInstant = now()
        current.startedAt = startInstant
        current.lastFlush = startInstant
        current.lastDeltaAt = startInstant
        startStallWatchdog(for: current)
        return true
    }

    private nonisolated static func cancelStream(_ stream: LLMStream) {
        let task = Task {
            var iterator = stream.makeAsyncIterator()
            _ = try? await iterator.next()
        }
        task.cancel()
    }

    private func handle(_ chunk: LLMStreamChunk, for current: Request) {
        switch chunk {
        case .thinking:
            recordThinking(for: current)
        case .text(let delta):
            append(delta, to: current)
        }
    }

    private func recordThinking(for current: Request) {
        let minInterval = min(0.5, max(0.05, stallTimeout / 4))
        let instant = now()
        if let last = current.lastThinkingAt, instant - last < .seconds(minInterval) { return }
        current.lastThinkingAt = instant
        current.lastDeltaAt = instant
        guard !current.hasDelta, !current.isThinking else { return }
        current.isThinking = true
        current.receive?(.thinking)
    }

    private func append(_ delta: String, to current: Request) {
        guard !delta.isEmpty else { return }
        let instant = now()
        current.lastDeltaAt = instant
        let isFirstDelta = !current.hasDelta
        if isFirstDelta {
            current.hasDelta = true
            current.isThinking = false
            current.receive?(.firstNonemptyDelta(at: instant))
        }
        guard request === current else { return }
        current.buffer += delta
        current.bufferCharacterCount += delta.count
        if (isFirstDelta && flushFirstDeltaImmediately)
            || instant - current.lastFlush >= .seconds(effectiveFlushInterval(for: current)) {
            flush(current)
            current.lastFlush = instant
        }
    }

    private func effectiveFlushInterval(for current: Request) -> TimeInterval {
        if let fixedFlushInterval { return fixedFlushInterval }
        guard current.settledCharacterCount > 0 else { return Self.standardDeltaFlushInterval }
        let total = current.settledCharacterCount + current.bufferCharacterCount
        if total >= Self.longFlushCharacterThreshold { return Self.longDeltaFlushInterval }
        if total >= Self.mediumFlushCharacterThreshold { return Self.mediumDeltaFlushInterval }
        return Self.standardDeltaFlushInterval
    }

    private func flush(_ current: Request) {
        guard !current.buffer.isEmpty else { return }
        current.text += current.buffer
        if current.settledCharacterCount < Self.longFlushCharacterThreshold {
            current.settledCharacterCount += current.bufferCharacterCount
        }
        current.buffer = ""
        current.bufferCharacterCount = 0
        current.receive?(.text(current.text))
    }

    private func finish(requestID: UUID, with end: End) {
        guard let current = request, current.id == requestID else { return }
        finish(current, with: end)
    }

    private func finish(_ current: Request, with end: End) {
        guard request === current else { return }
        flush(current)
        guard request === current else { return }
        let receive = current.receive
        request = nil
        current.cancel()
        receive?(.ended(end))
    }

    private func startStallWatchdog(for current: Request) {
        let wait = waitForStallCheck
        current.stallTask = Task { [weak self, weak current] in
            while !Task.isCancelled {
                do { try await wait() } catch { return }
                guard let self, let current, self.request === current, !Task.isCancelled else { return }
                let instant = self.now()
                if instant - current.lastDeltaAt >= .seconds(self.stallTimeout)
                    || instant - current.startedAt >= .seconds(self.maxStreamDuration) {
                    GlanceLog.translation.error("流式输出停滞或超过最大时长，已中止")
                    self.finish(current, with: .stalled)
                    return
                }
                if !current.buffer.isEmpty,
                   instant - current.lastFlush >= .seconds(self.effectiveFlushInterval(for: current)) {
                    self.flush(current)
                    current.lastFlush = instant
                }
            }
        }
    }

    isolated deinit { request?.cancel() }
}
