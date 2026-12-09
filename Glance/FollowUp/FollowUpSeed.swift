import Foundation

struct FollowUpSeed: Equatable, Sendable {
    var resultID: UUID
    var originalText: String
    var initialExplanation: String
    var targetLanguage: TargetLanguage
    var sourceLanguage: SourceLanguage?
    var providerProfileID: UUID?
    var providerProfileName: String
    var glossary: [GlossaryEntry]
}

extension FollowUpSeed {
    init(phase: TranslationSession.Phase) {
        self.init(
            resultID: phase.resultID,
            originalText: phase.original,
            initialExplanation: phase.translation,
            targetLanguage: phase.targetLanguage,
            sourceLanguage: phase.sourceLanguage,
            providerProfileID: phase.providerProfileID,
            providerProfileName: phase.providerProfileName,
            glossary: phase.glossary
        )
    }
}

struct FollowUpExchange: Equatable, Sendable {
    let question: String
    let answer: String
}
