import CryptoKit
import Foundation
import os

struct TranslationCacheKey: Hashable, Sendable {
    enum ActionTag: Hashable, Sendable {
        case translate
        case explain
        case custom(id: UUID, promptDigest: Data)

        static func from(_ action: HintAction) -> ActionTag {
            switch action {
            case .translate: .translate
            case .explain: .explain
            case .custom(let config): .custom(id: config.id, promptDigest: TranslationCacheKey.sha256(config.prompt))
            }
        }
    }

    enum EngineTag: Hashable, Sendable {
        case systemTranslation(sourceCode: String, targetCode: String)
        case cloudProvider(profileID: UUID?, baseURL: String, model: String, apiProtocol: APIProtocol)
    }

    enum DictionaryPromptScope: Hashable, Sendable {
        case none
        case contextual(contextDigest: Data?)
    }

    let normalizedText: String
    let action: ActionTag
    let sourceSelection: String
    let targetLanguage: TargetLanguage?
    let engine: EngineTag
    let matchedGlossaryDigest: Data
    let dictionaryPromptScope: DictionaryPromptScope

    init(
        text: String,
        action: HintAction,
        sourceLanguage: SourceLanguage?,
        targetLanguage: TargetLanguage,
        engine: EngineTag,
        glossary: [GlossaryEntry],
        hasDictionaryEntry: Bool,
        selectionContext: String?,
        precomputedMatchedGlossary: [GlossaryEntry]? = nil
    ) {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTarget: TargetLanguage? = action.usesTargetLanguage ? targetLanguage : nil
        let effectiveSource: SourceLanguage? = action.usesTargetLanguage ? sourceLanguage : nil
        let trimmedContext = selectionContext?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        self.normalizedText = trimmedText
        self.action = ActionTag.from(action)
        self.sourceSelection = effectiveSource?.rawValue ?? "auto"
        self.targetLanguage = effectiveTarget
        self.engine = engine
        self.matchedGlossaryDigest = Self.computeMatchedGlossaryDigest(
            glossary: glossary, action: action, targetLanguage: effectiveTarget,
            text: trimmedText, hasDictionaryEntry: hasDictionaryEntry,
            trimmedSelectionContext: trimmedContext, precomputedMatchedGlossary: precomputedMatchedGlossary
        )
        self.dictionaryPromptScope = hasDictionaryEntry
            ? .contextual(contextDigest: trimmedContext.isEmpty ? nil : Self.sha256(trimmedContext))
            : .none
    }

    private static func computeMatchedGlossaryDigest(
        glossary: [GlossaryEntry],
        action: HintAction,
        targetLanguage: TargetLanguage?,
        text: String,
        hasDictionaryEntry: Bool,
        trimmedSelectionContext: String,
        precomputedMatchedGlossary: [GlossaryEntry]?
    ) -> Data {
        if case .custom = action { return Data() }
        guard let targetLanguage else { return Data() }
        let matched = precomputedMatchedGlossary ?? GlossarySelection.matchedEntries(
            from: glossary,
            targetLanguage: targetLanguage,
            in: (hasDictionaryEntry && !trimmedSelectionContext.isEmpty) ? "\(text)\n\(trimmedSelectionContext)" : text
        )
        guard !matched.isEmpty else { return Data() }

        let pairs = matched
            .map { (
                source: $0.source.trimmingCharacters(in: .whitespacesAndNewlines),
                translation: $0.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            ) }
            .sorted { $0.source != $1.source ? $0.source < $1.source : $0.translation < $1.translation }

        var hasher = SHA256()
        for pair in pairs {
            let record = "\(pair.source.utf8.count):\(pair.source)\0\(pair.translation.utf8.count):\(pair.translation)\n"
            hasher.update(data: Data(record.utf8))
        }
        return Data(hasher.finalize())
    }

    static func sha256(_ value: String) -> Data {
        Data(SHA256.hash(data: Data(value.utf8)))
    }
}

struct CachedTranslation: Equatable, Sendable {
    let translation: String
    let dictionaryEntry: LocalDictionary.Entry?
    let engineSource: TranslationEngineSource
    let detectedLanguage: DetectedLanguage?
    let targetLanguage: TargetLanguage
    let glossary: [GlossaryEntry]
}

extension CachedTranslation {
    init(phase: TranslationSession.Phase) {
        self.init(
            translation: phase.translation,
            dictionaryEntry: phase.dictionaryEntry,
            engineSource: phase.engineSource,
            detectedLanguage: phase.detectedLanguage,
            targetLanguage: phase.targetLanguage,
            glossary: phase.glossary
        )
    }
}

extension TranslationSession.Phase {
    nonisolated mutating func apply(_ cached: CachedTranslation) {
        translation = cached.translation
        dictionaryEntry = cached.dictionaryEntry
        engineSource = cached.engineSource
        detectedLanguage = cached.detectedLanguage ?? detectedLanguage
        targetLanguage = cached.targetLanguage
        glossary = cached.glossary
        isThinking = false
        failureOffersSettings = false
        content = .done
    }
}

final class SessionTranslationCache: Sendable {
    static let defaultCapacity = 200
    static let defaultMaxTotalBytes = 8 * 1024 * 1024
    static let shared = SessionTranslationCache()

    private struct Storage: Sendable {
        var lru: LRUCache<TranslationCacheKey, Entry>
        var totalBytes = 0
    }

    private struct Entry: Sendable {
        let value: CachedTranslation
        let byteCost: Int
    }

    let capacity: Int
    let maxTotalBytes: Int
    private let storage: OSAllocatedUnfairLock<Storage>

    init(
        capacity: Int = SessionTranslationCache.defaultCapacity,
        maxTotalBytes: Int = SessionTranslationCache.defaultMaxTotalBytes
    ) {
        let clamped = max(1, capacity)
        self.capacity = clamped
        self.maxTotalBytes = max(1, maxTotalBytes)
        self.storage = OSAllocatedUnfairLock(initialState: Storage(lru: LRUCache(capacity: clamped)))
    }

    var count: Int { storage.withLock { $0.lru.count } }
    var totalBytes: Int { storage.withLock { $0.totalBytes } }

    func lookup(_ key: TranslationCacheKey) -> CachedTranslation? {
        guard !key.normalizedText.isEmpty else { return nil }
        return storage.withLock { $0.lru.get(key)?.value }
    }

    func store(_ value: CachedTranslation, for key: TranslationCacheKey) {
        guard !key.normalizedText.isEmpty,
              !value.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let cost = Self.estimatedByteCost(key: key, value: value)
        guard cost <= maxTotalBytes else { return }
        storage.withLock { state in
            if let existing = state.lru.removeValue(forKey: key) {
                state.totalBytes = max(0, state.totalBytes - existing.byteCost)
            }
            while state.lru.count >= capacity || state.totalBytes + cost > maxTotalBytes {
                guard let evicted = state.lru.evictOldest() else { break }
                state.totalBytes = max(0, state.totalBytes - evicted.value.byteCost)
            }
            state.lru.put(Entry(value: value, byteCost: cost), for: key)
            state.totalBytes += cost
        }
    }

    func removeAll() {
        storage.withLock { state in
            state.lru.removeAll()
            state.totalBytes = 0
        }
    }

    private static func estimatedByteCost(key: TranslationCacheKey, value: CachedTranslation) -> Int {
        var bytes = key.normalizedText.utf8.count + value.translation.utf8.count
        if let entry = value.dictionaryEntry {
            bytes += entry.headword.utf8.count + entry.formattedSummary.utf8.count
        }
        return max(1, bytes)
    }
}
