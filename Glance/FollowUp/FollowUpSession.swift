import Foundation
import Observation

protocol FollowUpPort: Sendable {
    func stream(seed: FollowUpSeed, history: [FollowUpExchange], question: String, settings: LLMSettings) throws -> LLMStream
}

@MainActor
@Observable
final class FollowUpSession {
    struct Turn: Equatable, Identifiable {
        enum Status: Equatable {
            case streaming, done, stopped, failed(String)
        }

        var id: UUID
        var answerID = UUID()
        var question: String
        var answer: String
        var status: Status
        var isThinking = false

        var isStreaming: Bool { status == .streaming }
        var isDone: Bool { status == .done }
        var isIncomplete: Bool { !isStreaming && !isDone }
        var canCopyAnswer: Bool {
            !isStreaming && !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var incompleteMessage: String? {
            switch status {
            case .stopped: "未完成：已停止生成"
            case .failed(let message): "未完成：\(message)"
            case .streaming, .done: nil
            }
        }
        var failureMessage: String? {
            if case .failed(let message) = status { return message }
            return nil
        }
    }

    static let standardDeltaFlushInterval = StreamExecution.standardDeltaFlushInterval
    static let standardStallTimeout = StreamExecution.standardStallTimeout

    let seed: FollowUpSeed
    private(set) var turns: [Turn] = []
    var draft: String = "" {
        didSet { if draft != oldValue { dismissStatusMessage() } }
    }
    private(set) var statusMessage: String?
    private(set) var needsProviderConfiguration = false

    private let port: any FollowUpPort
    private let settingsForProvider: (UUID?) -> StrictProviderSettings
    @ObservationIgnored private let execution: StreamExecution
    private let stallTimeout: TimeInterval
    private var isClosed = false

    init(
        seed: FollowUpSeed,
        port: any FollowUpPort,
        settingsForProvider: @escaping (UUID?) -> StrictProviderSettings,
        deltaFlushInterval: TimeInterval? = nil,
        flushFirstDeltaImmediately: Bool? = nil,
        stallTimeout: TimeInterval = FollowUpSession.standardStallTimeout,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        waitForStallCheck: @escaping () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }
    ) {
        self.seed = seed
        self.port = port
        self.settingsForProvider = settingsForProvider
        self.stallTimeout = stallTimeout
        self.execution = StreamExecution(
            deltaFlushInterval: deltaFlushInterval,
            flushFirstDeltaImmediately: flushFirstDeltaImmediately ?? (deltaFlushInterval == nil),
            stallTimeout: stallTimeout,
            now: now,
            waitForStallCheck: waitForStallCheck
        )
    }

    var isStreaming: Bool { turns.last?.isStreaming ?? false }
    var canSend: Bool {
        !isClosed && !isStreaming && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func answerForCopy(turnID: UUID) -> String? {
        guard !isClosed, let turn = turns.first(where: { $0.id == turnID }), turn.canCopyAnswer else { return nil }
        return turn.answer
    }

    var transcriptForCopy: String? {
        guard !isClosed else { return nil }
        var sections = ["## 原文\n\n\(seed.originalText)", "## 初始解释\n\n\(seed.initialExplanation)"]
        for (index, turn) in turns.enumerated() {
            sections.append("## 问题 \(index + 1)\n\n\(turn.question)")
            let suffix = turn.incompleteMessage ?? (turn.isStreaming ? "未完成：回答生成中" : nil)
            let answer = "## 回答 \(index + 1)\n\n\(turn.answer)" + (suffix.map { "\n\n\($0)" } ?? "")
            sections.append(answer)
        }
        return sections.joined(separator: "\n\n")
    }

    func submit() {
        guard canSend else { return }
        guard draft.count <= FollowUpBudget.questionCharacters else {
            statusMessage = FollowUpBudget.questionExceededMessage
            return
        }
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let settings = readSettings() else { return }
        draft = ""
        let turnID = UUID()
        turns.append(Turn(id: turnID, question: question, answer: "", status: .streaming))
        startRequest(turnID: turnID, question: question, settings: settings)
    }

    func canRetry(turnID: UUID) -> Bool {
        !isClosed && !isStreaming && turns.last?.id == turnID && turns.last?.isIncomplete == true
    }

    func retry(turnID: UUID) {
        guard canRetry(turnID: turnID), let index = turns.indices.last else { return }
        let question = turns[index].question
        guard let settings = readSettings() else { return }
        turns[index].answer = ""
        turns[index].answerID = UUID()
        turns[index].status = .streaming
        turns[index].isThinking = false
        startRequest(turnID: turnID, question: question, settings: settings)
    }

    func stop() {
        guard !isClosed, isStreaming else { return }
        execution.stop()
    }

    func close() {
        restart()
        isClosed = true
    }

    func restart() {
        guard !isClosed else { return }
        execution.discard()
        turns = []
        draft = ""
        dismissStatusMessage()
    }

    func dismissStatusMessage() {
        needsProviderConfiguration = false
        statusMessage = nil
    }

    private func readSettings() -> LLMSettings? {
        switch settingsForProvider(seed.providerProfileID) {
        case .ready(let settings):
            dismissStatusMessage()
            return settings
        case .serviceUnavailable:
            statusMessage = "原服务「\(seed.providerProfileName)」已删除，请重新生成初始解释后继续问。"
            needsProviderConfiguration = false
        case .connectionIncomplete:
            statusMessage = "服务「\(seed.providerProfileName)」连接不完整，请补齐服务地址、模型或 API Key 后重试。"
            needsProviderConfiguration = true
        }
        return nil
    }

    private func startRequest(turnID: UUID, question: String, settings: LLMSettings) {
        let history = turns.filter(\.isDone).map { FollowUpExchange(question: $0.question, answer: $0.answer) }
        let seed = seed
        let port = port
        execution.start(prepare: {
            .send(commit: {}, makeStream: {
                try port.stream(seed: seed, history: history, question: question, settings: settings)
            })
        }, receive: { [weak self] event in
            self?.receive(event, turnID: turnID, apiKey: settings.apiKey)
        })
    }

    private func receive(_ event: StreamExecution.Event, turnID: UUID, apiKey: String) {
        guard let index = turns.firstIndex(where: { $0.id == turnID }) else { return }
        switch event {
        case .thinking:
            if turns[index].answer.isEmpty, turns[index].isStreaming { turns[index].isThinking = true }
        case .firstNonemptyDelta:
            turns[index].isThinking = false
        case .text(let text):
            turns[index].isThinking = false
            turns[index].answer = text
        case .ended(let end):
            turns[index].isThinking = false
            turns[index].status = resolvedStatus(for: end, answer: turns[index].answer, apiKey: apiKey)
        }
    }

    private func resolvedStatus(for end: StreamExecution.End, answer: String, apiKey: String) -> Turn.Status {
        switch end {
        case .completed:
            answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .failed(Self.emptyMessage) : .done
        case .stopped: .stopped
        case .cancelled: .failed("已取消")
        case .stalled: .failed("追问服务未响应（\(Int(stallTimeout.rounded())) 秒无新内容），请重试")
        case .failed(let error): .failed(LLMError.redactingAPIKey(apiKey, in: Self.message(for: error)))
        }
    }

    private static let emptyMessage = "服务没有返回任何回答，请重试"

    private static func message(for error: Error) -> String {
        guard let llmError = error as? LLMError else { return error.localizedDescription }
        return llmError.code == .emptyTranslation ? emptyMessage : llmError.description(outputNoun: "回答")
    }
}
