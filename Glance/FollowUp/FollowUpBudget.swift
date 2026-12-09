import Foundation

enum FollowUpBudget {
    static let questionCharacters = 30_000
    static let questionExceededMessage = "问题超过 \(questionCharacters) 字，请缩短后发送；草稿和已有问答已保留，也可以开始新的追问。"

    enum Refusal: LocalizedError {
        case blankQuestion
        case questionExceeded

        var errorDescription: String? {
            switch self {
            case .blankQuestion: "请输入非空白的问题。"
            case .questionExceeded: FollowUpBudget.questionExceededMessage
            }
        }
    }
}

struct FollowUpRequestText {
    let system: String
    let messages: [ChatMessage]

    init(seed: FollowUpSeed, history: [FollowUpExchange], question: String) throws {
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FollowUpBudget.Refusal.blankQuestion
        }
        guard question.count <= FollowUpBudget.questionCharacters else {
            throw FollowUpBudget.Refusal.questionExceeded
        }
        system = TranslationService.followUpSystemPrompt(seed: seed)
        var messages = [
            ChatMessage(role: .user, content: seed.originalText),
            ChatMessage(role: .assistant, content: seed.initialExplanation),
        ]
        for exchange in history {
            messages.append(ChatMessage(role: .user, content: exchange.question))
            messages.append(ChatMessage(role: .assistant, content: exchange.answer))
        }
        messages.append(ChatMessage(role: .user, content: question))
        self.messages = messages
    }
}
