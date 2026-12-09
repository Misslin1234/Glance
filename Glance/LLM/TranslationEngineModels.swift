import Foundation

enum TranslationEngineSource: Equatable, Hashable, Sendable {
    case localDictionary
    case systemTranslation
    case cloudProvider(id: UUID?, name: String)

    var displayName: String {
        switch self {
        case .localDictionary: LocalDictionary.providerDisplayName
        case .systemTranslation: "本地翻译"
        case .cloudProvider(_, let name): name
        }
    }

    var providerProfileID: UUID? {
        if case .cloudProvider(let id, _) = self { return id }
        return nil
    }
}

enum TranslationRoute: Equatable, Sendable {
    case memoryCache(CachedTranslation)
    case localDictionary(LocalDictionary.Entry)
    case systemTranslation(pair: SystemLanguagePair, cacheKey: TranslationCacheKey)
    case cloudLLM(cacheKey: TranslationCacheKey?)
}

enum TranslationExecutionMode: Equatable, Hashable, Sendable {
    case standard
    case bypassCache
    case refineWithCloudLLM
    case contextualDictionaryExplain(bypassCache: Bool = false)
    case cloudProviderTest

    var isContextualDictionaryExplain: Bool {
        if case .contextualDictionaryExplain = self { return true }
        return false
    }

    var readsCache: Bool {
        switch self {
        case .standard: true
        case .contextualDictionaryExplain(let bypassCache): !bypassCache
        case .bypassCache, .refineWithCloudLLM, .cloudProviderTest: false
        }
    }

    var writesCache: Bool {
        self != .cloudProviderTest
    }
}
