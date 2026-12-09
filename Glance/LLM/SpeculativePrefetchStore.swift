import Foundation
import os

@MainActor
protocol TranslationSpeculating: AnyObject {
    func beginSpeculation(for captured: CapturedText, settings: LLMSettings)
    func cancelSpeculation()
}

@MainActor
final class SpeculativePrefetchStore {
    static let maxSpeculationCharacters = 4_000

    enum SystemHit {
        case completed(SystemTranslationResult)
        case inFlight(Task<SystemTranslationResult, Error>)
    }

    private let dictionary: LocalDictionary
    private let systemEngine: any SystemTranslationPort
    private let cache: SessionTranslationCache
    private var active: (
        normalizedText: String,
        pair: SystemLanguagePair,
        task: Task<SystemTranslationResult, Error>,
        outcome: OSAllocatedUnfairLock<Result<SystemTranslationResult, Error>?>
    )?

    init(
        dictionary: LocalDictionary,
        systemEngine: any SystemTranslationPort,
        cache: SessionTranslationCache
    ) {
        self.dictionary = dictionary
        self.systemEngine = systemEngine
        self.cache = cache
    }

    isolated deinit {
        active?.task.cancel()
    }

    func begin(for captured: CapturedText, settings: LLMSettings) {
        cancel()
        let trimmed = captured.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, captured.text.count <= Self.maxSpeculationCharacters else { return }

        let initialPlan = TargetResolution.resolveText(
            captured.text, action: .translate, intent: .default,
            previous: nil, snapshot: settings, sourceLanguage: nil
        )
        let (plan, dictionaryHit) = TranslationEngine.resolvePlanAndDictionary(
            text: captured.text, action: .translate, plan: initialPlan,
            dictionary: dictionary, preservesExistingEnglishDetection: false
        )
        let input = TranslationEngine.RouteInput(
            original: captured.text, action: .translate, plan: plan,
            dictionaryHit: dictionaryHit, selectionContext: nil,
            mode: .standard, isVisionMode: false
        )
        guard case .systemTranslation(let pair, _) = TranslationEngine.resolveTextRoute(
            input, systemEngine: systemEngine, cache: cache, isCloudConfigured: false
        ) else {
            return
        }

        let text = captured.text
        let engine = systemEngine
        let outcome = OSAllocatedUnfairLock<Result<SystemTranslationResult, Error>?>(initialState: nil)
        let task = Task<SystemTranslationResult, Error>(priority: .userInitiated) {
            do {
                let result = try await engine.translate(text, pair: pair, protectMarkdownCode: true)
                outcome.withLock { $0 = .success(result) }
                return result
            } catch {
                outcome.withLock { $0 = .failure(error) }
                throw error
            }
        }
        active = (trimmed, pair, task, outcome)
    }

    func cancel() {
        let current = active
        active = nil
        current?.task.cancel()
    }

    func awaitSettled() async { _ = try? await active?.task.value }

    func takeSystem(normalizedText: String, pair: SystemLanguagePair) -> SystemHit? {
        guard let current = active else { return nil }
        guard current.normalizedText == normalizedText && current.pair == pair else {
            cancel()
            return nil
        }
        active = nil
        switch current.outcome.withLock({ $0 }) {
        case .success(let result): return .completed(result)
        case .failure: return nil
        case nil: return .inFlight(current.task)
        }
    }
}
