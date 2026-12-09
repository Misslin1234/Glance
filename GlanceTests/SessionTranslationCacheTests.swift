import Foundation
import os
import XCTest
@testable import Glance

final class SessionTranslationCacheTests: XCTestCase {
    private func makeKey(
        text: String = "hello world",
        action: HintAction = .translate,
        sourceLanguage: SourceLanguage? = nil,
        targetLanguage: TargetLanguage = .simplifiedChinese,
        engine: TranslationCacheKey.EngineTag = .cloudProvider(
            profileID: nil,
            baseURL: "https://api.example.com/v1",
            model: "gpt-4o",
            apiProtocol: .openAI
        ),
        glossary: [GlossaryEntry] = [],
        hasDictionaryEntry: Bool = false,
        selectionContext: String? = nil
    ) -> TranslationCacheKey {
        TranslationCacheKey(
            text: text,
            action: action,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            engine: engine,
            glossary: glossary,
            hasDictionaryEntry: hasDictionaryEntry,
            selectionContext: selectionContext
        )
    }

    private func makeValue(
        _ translation: String,
        targetLanguage: TargetLanguage = .simplifiedChinese,
        engineSource: TranslationEngineSource = .cloudProvider(id: nil, name: "默认")
    ) -> CachedTranslation {
        CachedTranslation(
            translation: translation,
            dictionaryEntry: nil,
            engineSource: engineSource,
            detectedLanguage: nil,
            targetLanguage: targetLanguage,
            glossary: []
        )
    }

    func testDefaultCapacityIs200AndTrueLRUEvictionPreservesRecentlyReadEntry() {
        let cache = SessionTranslationCache()
        XCTAssertEqual(SessionTranslationCache.defaultCapacity, 200)
        XCTAssertEqual(cache.capacity, 200)

        for index in 0..<200 {
            cache.store(makeValue("译文-\(index)"), for: makeKey(text: "item-\(index)"))
        }
        XCTAssertEqual(cache.count, 200)

        XCTAssertEqual(cache.lookup(makeKey(text: "item-0"))?.translation, "译文-0")

        cache.store(makeValue("译文-200"), for: makeKey(text: "item-200"))
        XCTAssertEqual(cache.count, 200)
        XCTAssertEqual(cache.lookup(makeKey(text: "item-0"))?.translation, "译文-0", "最近读取的 item-0 应保留")
        XCTAssertNil(cache.lookup(makeKey(text: "item-1")), "最久未使用的 item-1 应被淘汰")
        XCTAssertEqual(cache.lookup(makeKey(text: "item-200"))?.translation, "译文-200")

        cache.store(makeValue("更新-2"), for: makeKey(text: "item-2"))
        cache.store(makeValue("译文-201"), for: makeKey(text: "item-201"))
        XCTAssertEqual(cache.count, 200)
        XCTAssertEqual(cache.lookup(makeKey(text: "item-2"))?.translation, "更新-2", "覆写已有键应刷新活跃度")
        XCTAssertNil(cache.lookup(makeKey(text: "item-3")), "覆写已有键后最久未使用的 item-3 应被淘汰")

        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertNil(cache.lookup(makeKey(text: "item-0")))
    }

    func testCacheRefusesEmptyAndWhitespaceOnlyTranslationsAndKeys() {
        let cache = SessionTranslationCache(capacity: 10)
        let key = makeKey(text: "hello")

        cache.store(makeValue(""), for: key)
        cache.store(makeValue("   \n\t  "), for: key)
        XCTAssertEqual(cache.count, 0)
        XCTAssertNil(cache.lookup(key))

        let emptyTextKey = makeKey(text: "   \n ")
        cache.store(makeValue("你好"), for: emptyTextKey)
        XCTAssertEqual(cache.count, 0)
        XCTAssertNil(cache.lookup(emptyTextKey))
    }

    func testKeySensitivityAcrossTextActionDirectionProviderAndEngine() {
        let base = makeKey(text: "  hello world \n")
        XCTAssertEqual(base, makeKey(text: "hello world"))
        XCTAssertNotEqual(base, makeKey(text: "hello world!"))
        XCTAssertNotEqual(base, makeKey(action: .explain))

        let customID = UUID()
        let customA = makeKey(
            action: .custom(CustomActionConfig(id: customID, name: "润色", prompt: "Polish text")),
            sourceLanguage: .english,
            targetLanguage: .english
        )
        let customSameNormalized = makeKey(
            action: .custom(CustomActionConfig(id: customID, name: "改名", prompt: "Polish text")),
            sourceLanguage: .japanese,
            targetLanguage: .japanese
        )
        XCTAssertEqual(customA, customSameNormalized, "自定义动作不注入源/目标语言，应忽略语言变化")
        XCTAssertNil(customA.targetLanguage)
        XCTAssertEqual(customA.sourceSelection, "auto")

        let customDifferentPrompt = makeKey(
            action: .custom(CustomActionConfig(id: customID, name: "润色", prompt: "Rewrite concisely"))
        )
        let customDifferentID = makeKey(
            action: .custom(CustomActionConfig(id: UUID(), name: "润色", prompt: "Polish text"))
        )
        XCTAssertNotEqual(customA, customDifferentPrompt)
        XCTAssertNotEqual(customA, customDifferentID)

        XCTAssertNotEqual(base, makeKey(sourceLanguage: .english))
        XCTAssertNotEqual(makeKey(sourceLanguage: .english), makeKey(sourceLanguage: .japanese))
        XCTAssertNotEqual(base, makeKey(targetLanguage: .english))

        let profileA = UUID()
        let profileB = UUID()
        let cloudA = makeKey(engine: .cloudProvider(profileID: profileA, baseURL: "https://a.example", model: "m1", apiProtocol: .openAI))
        XCTAssertNotEqual(cloudA, makeKey(engine: .cloudProvider(profileID: profileB, baseURL: "https://a.example", model: "m1", apiProtocol: .openAI)))
        XCTAssertNotEqual(cloudA, makeKey(engine: .cloudProvider(profileID: profileA, baseURL: "https://b.example", model: "m1", apiProtocol: .openAI)))
        XCTAssertNotEqual(cloudA, makeKey(engine: .cloudProvider(profileID: profileA, baseURL: "https://a.example", model: "m2", apiProtocol: .openAI)))
        XCTAssertNotEqual(cloudA, makeKey(engine: .cloudProvider(profileID: profileA, baseURL: "https://a.example", model: "m1", apiProtocol: .anthropic)))
        XCTAssertNotEqual(cloudA, makeKey(engine: .systemTranslation(sourceCode: "en", targetCode: "zh-Hans")))
        XCTAssertNotEqual(
            makeKey(engine: .systemTranslation(sourceCode: "en", targetCode: "zh-Hans")),
            makeKey(engine: .systemTranslation(sourceCode: "ja", targetCode: "zh-Hans"))
        )
    }

    func testKeyGlossaryDigestReflectsOnlyMatchedProseEntriesAndIgnoresOrderOrCode() {
        let hotkeyZH = GlossaryEntry(source: "hotkey", translation: "快捷键", target: .language(.simplifiedChinese))
        let hotkeyAlt = GlossaryEntry(source: "hotkey", translation: "热键", target: .language(.simplifiedChinese))
        let unrelated = GlossaryEntry(source: "sidebar", translation: "侧边栏", target: .language(.simplifiedChinese))
        let panelZH = GlossaryEntry(source: "panel", translation: "面板", target: .language(.simplifiedChinese))

        let noGlossary = makeKey(text: "Press the hotkey to open the panel.")
        let withUnrelated = makeKey(text: "Press the hotkey to open the panel.", glossary: [unrelated])
        XCTAssertEqual(noGlossary, withUnrelated, "未命中原文的术语不影响缓存键")

        let withMatched = makeKey(text: "Press the hotkey to open the panel.", glossary: [hotkeyZH])
        XCTAssertNotEqual(noGlossary, withMatched)
        XCTAssertNotEqual(withMatched, makeKey(text: "Press the hotkey to open the panel.", glossary: [hotkeyAlt]))

        let orderAB = makeKey(text: "Press the hotkey to open the panel.", glossary: [hotkeyZH, panelZH])
        let orderBA = makeKey(text: "Press the hotkey to open the panel.", glossary: [panelZH, hotkeyZH])
        XCTAssertEqual(orderAB, orderBA, "命中术语顺序不同不影响摘要")

        let codeOnlyPlain = makeKey(text: "Call `hotkey` directly.")
        let codeOnlyGlossary = makeKey(text: "Call `hotkey` directly.", glossary: [hotkeyZH])
        XCTAssertEqual(codeOnlyPlain, codeOnlyGlossary, "仅出现在代码内的术语不命中散文")

        let customNoGlossary = makeKey(
            text: "Press the hotkey.",
            action: .custom(CustomActionConfig(id: UUID(), name: "润色", prompt: "Polish"))
        )
        let customWithGlossary = makeKey(
            text: "Press the hotkey.",
            action: .custom(CustomActionConfig(id: customNoGlossary.actionIDForTest, name: "润色", prompt: "Polish")),
            glossary: [hotkeyZH]
        )
        XCTAssertEqual(customNoGlossary, customWithGlossary, "自定义动作不使用术语表")
    }

    func testKeySelectionContextDigestAppliesOnlyWhenDictionaryEntryIsPresent() {
        let noDictA = makeKey(text: "bank", hasDictionaryEntry: false, selectionContext: "He walked to the river bank.")
        let noDictB = makeKey(text: "bank", hasDictionaryEntry: false, selectionContext: "She deposited money at the bank.")
        let noDictNil = makeKey(text: "bank", hasDictionaryEntry: false, selectionContext: nil)
        XCTAssertEqual(noDictA, noDictB)
        XCTAssertEqual(noDictA, noDictNil)
        XCTAssertEqual(noDictA.dictionaryPromptScope, .none)

        let dictRiver = makeKey(text: "bank", hasDictionaryEntry: true, selectionContext: "  He walked to the river bank. \n")
        let dictRiverTrimmed = makeKey(text: "bank", hasDictionaryEntry: true, selectionContext: "He walked to the river bank.")
        let dictFinance = makeKey(text: "bank", hasDictionaryEntry: true, selectionContext: "She deposited money at the bank.")
        let dictEmpty = makeKey(text: "bank", hasDictionaryEntry: true, selectionContext: nil)
        let dictWhitespace = makeKey(text: "bank", hasDictionaryEntry: true, selectionContext: "   ")

        XCTAssertEqual(dictEmpty.dictionaryPromptScope, .contextual(contextDigest: nil))
        XCTAssertEqual(
            dictRiver.dictionaryPromptScope,
            .contextual(contextDigest: TranslationCacheKey.sha256("He walked to the river bank."))
        )
        XCTAssertEqual(dictRiver, dictRiverTrimmed)
        XCTAssertNotEqual(dictRiver, dictFinance)
        XCTAssertNotEqual(dictRiver, dictEmpty)
        XCTAssertEqual(dictEmpty, dictWhitespace)
        XCTAssertNotEqual(dictEmpty, noDictNil, "词典语境模式与普通翻译模式必须隔离缓存键")

        let glossary = [GlossaryEntry(source: "river", translation: "河流", target: .language(.simplifiedChinese))]
        let dictWithContextGlossary = makeKey(
            text: "bank",
            glossary: glossary,
            hasDictionaryEntry: true,
            selectionContext: "He walked to the river bank."
        )
        XCTAssertNotEqual(dictRiver, dictWithContextGlossary, "语境句子中命中的术语须反映在摘要中")
    }

    func testConcurrentReadsAndWritesStayBoundedAndConsistent() async {
        let cache = SessionTranslationCache(capacity: 32)
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for step in 0..<80 {
                        let key = TranslationCacheKey(
                            text: "word-\(worker)-\(step % 40)",
                            action: .translate,
                            sourceLanguage: nil,
                            targetLanguage: .simplifiedChinese,
                            engine: .cloudProvider(profileID: nil, baseURL: "https://example.com", model: "m", apiProtocol: .openAI),
                            glossary: [],
                            hasDictionaryEntry: false,
                            selectionContext: nil
                        )
                        cache.store(
                            CachedTranslation(
                                translation: "结果-\(worker)-\(step)",
                                dictionaryEntry: nil,
                                engineSource: .cloudProvider(id: nil, name: "默认"),
                                detectedLanguage: nil,
                                targetLanguage: .simplifiedChinese,
                                glossary: []
                            ),
                            for: key
                        )
                        _ = cache.lookup(key)
                    }
                }
            }
        }
        XCTAssertLessThanOrEqual(cache.count, 32)
        XCTAssertGreaterThan(cache.count, 0)
    }

    func testEngineSourceDisplayNameAndTimingSampleFormatting() {
        let profileID = UUID()
        XCTAssertEqual(TranslationEngineSource.localDictionary.displayName, LocalDictionary.providerDisplayName)
        XCTAssertNil(TranslationEngineSource.localDictionary.providerProfileID)
        XCTAssertEqual(TranslationEngineSource.systemTranslation.displayName, "本地翻译")
        XCTAssertNil(TranslationEngineSource.systemTranslation.providerProfileID)
        XCTAssertEqual(TranslationEngineSource.cloudProvider(id: profileID, name: "主力").displayName, "主力")
        XCTAssertEqual(TranslationEngineSource.cloudProvider(id: profileID, name: "主力").providerProfileID, profileID)

        var recorded: [TranslationTimingSample] = []
        TranslationTiming.record(stage: .cacheHit, durationMilliseconds: 0.24) { recorded.append($0) }
        TranslationTiming.record(stage: .cloudFirstToken, elapsed: .milliseconds(123)) { recorded.append($0) }
        TranslationTiming.record(stage: .localDictionary, durationMilliseconds: -5) { recorded.append($0) }
        XCTAssertEqual(recorded, [
            TranslationTimingSample(stage: .cacheHit, durationMilliseconds: 0.2),
            TranslationTimingSample(stage: .cloudFirstToken, durationMilliseconds: 123.0),
            TranslationTimingSample(stage: .localDictionary, durationMilliseconds: 0.0),
        ])
    }

    func testByteBudgetEvictsOldestEntriesAndSkipsOversizedEntry() {
        let cache = SessionTranslationCache(capacity: 10, maxTotalBytes: 260)
        func key(_ word: String) -> TranslationCacheKey {
            TranslationCacheKey(
                text: word,
                action: .translate,
                sourceLanguage: nil,
                targetLanguage: .simplifiedChinese,
                engine: .cloudProvider(profileID: nil, baseURL: "https://example.com", model: "m", apiProtocol: .openAI),
                glossary: [],
                hasDictionaryEntry: false,
                selectionContext: nil
            )
        }
        func entry(_ text: String) -> CachedTranslation {
            CachedTranslation(
                translation: text,
                dictionaryEntry: nil,
                engineSource: .cloudProvider(id: nil, name: "默认"),
                detectedLanguage: nil,
                targetLanguage: .simplifiedChinese,
                glossary: []
            )
        }

        cache.store(entry(String(repeating: "a", count: 90)), for: key("k1"))
        cache.store(entry(String(repeating: "b", count: 90)), for: key("k2"))
        XCTAssertNotNil(cache.lookup(key("k1")))
        XCTAssertNotNil(cache.lookup(key("k2")))

        cache.store(entry(String(repeating: "c", count: 90)), for: key("k3"))
        XCTAssertNil(cache.lookup(key("k1")), "超出字节预算时必须淘汰最旧条目")
        XCTAssertNotNil(cache.lookup(key("k2")))
        XCTAssertNotNil(cache.lookup(key("k3")))
        XCTAssertLessThanOrEqual(cache.totalBytes, 260)

        cache.store(entry(String(repeating: "x", count: 400)), for: key("oversized"))
        XCTAssertNil(cache.lookup(key("oversized")), "单条超过总字节预算的条目不应写入并清空既有缓存")
        XCTAssertNotNil(cache.lookup(key("k3")))
    }

    @MainActor
    func testFailedSystemDownloadDoesNotStartBackgroundPolling() async {
        let port = CountingNotInstalledSystemPort()
        let store = SystemTranslationAvailabilityStore(
            port: port,
            pollInterval: .milliseconds(10),
            maxPollAttempts: 20
        )
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        await store.handleDownloadCompletion(
            SystemTranslationDownloadCompletion(pair: pair, elapsedMilliseconds: 50, succeeded: false)
        )
        let refreshesAfterCompletion = port.refreshCount
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(port.refreshCount, refreshesAfterCompletion, "下载失败/取消后不应启动 6 分钟后台轮询")
        XCTAssertFalse(store.isDownloadingInBackground(pair))
    }

    func testAnthropicOutputCapacityInvalidateAllClearsCachedValues() async throws {
        defer { URLProtocolStub.reset() }
        URLProtocolStub.install(.init(status: 200, chunks: [Data("{\"max_tokens\":16384}".utf8)]))
        let session = URLProtocolStub.makeSession()
        let capacity = AnthropicOutputCapacity()
        var settings = LLMSettings()
        settings.apiProtocol = .anthropic
        settings.baseURL = "https://api.anthropic.com"
        settings.model = "claude-sonnet-4-5"
        settings.apiKey = "sk-ant-secret"

        let initial = try await capacity.resolveImmediately(settings: settings, session: session)
        XCTAssertEqual(initial, AnthropicOutputCapacity.fallbackMaxOutputTokens)
        await capacity.awaitPendingRefreshes()
        let cached = try await capacity.resolveImmediately(settings: settings, session: session)
        XCTAssertEqual(cached, 16384)

        await capacity.invalidateAll()
        URLProtocolStub.install(.init(status: 200, chunks: [Data("{\"max_tokens\":32768}".utf8)]))
        let afterInvalidate = try await capacity.resolveImmediately(settings: settings, session: session)
        XCTAssertEqual(afterInvalidate, AnthropicOutputCapacity.fallbackMaxOutputTokens, "invalidateAll 后应重新回落默认容量并刷新")
        await capacity.awaitPendingRefreshes()
        let refreshed = try await capacity.resolveImmediately(settings: settings, session: session)
        XCTAssertEqual(refreshed, 32768)
    }

    @MainActor
    func testDictionaryDeleteInvokesOnDictionaryDidChangeCallback() {
        var changes = 0
        let coordinator = LocalDictionaryCoordinator(
            directoryURL: nil,
            onDictionaryDidChange: { changes += 1 }
        )
        coordinator.deleteInstalledDictionary()
        XCTAssertEqual(changes, 1, "删除完整词典后必须触发缓存失效回调")
    }
}

private final class CountingNotInstalledSystemPort: SystemTranslationPort, @unchecked Sendable {
    private let count = OSAllocatedUnfairLock<Int>(initialState: 0)

    var refreshCount: Int { count.withLock { $0 } }

    func cachedStatus(for pair: SystemLanguagePair) -> SystemTranslationPairStatus? { .supportedNotInstalled }
    func warmAvailabilityCache() async {}
    func refreshPair(_ pair: SystemLanguagePair) async -> SystemTranslationPairStatus {
        count.withLock { $0 += 1 }
        return .supportedNotInstalled
    }
    func translate(_ text: String, pair: SystemLanguagePair, protectMarkdownCode: Bool) async throws -> SystemTranslationResult {
        throw SystemTranslationError.notInstalled(pair)
    }
}

private extension TranslationCacheKey {
    var actionIDForTest: UUID {
        if case .custom(let id, _) = action { return id }
        return UUID()
    }
}

final class LevelProbeTextRecognizer: ScreenshotTextRecognizing {
    private struct State: Sendable {
        var levels: [ScreenshotTextRecognizer.RecognitionLevel] = []
        var mainThreadFlags: [Bool] = []
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State())
    private let handler: @Sendable (ScreenshotTextRecognizer.RecognitionLevel) -> ScreenshotTextRecognition

    init(handler: @escaping @Sendable (ScreenshotTextRecognizer.RecognitionLevel) -> ScreenshotTextRecognition) {
        self.handler = handler
    }

    var levels: [ScreenshotTextRecognizer.RecognitionLevel] { state.withLock { $0.levels } }
    var mainThreadFlags: [Bool] { state.withLock { $0.mainThreadFlags } }

    func recognize(in image: CapturedImage, level: ScreenshotTextRecognizer.RecognitionLevel) async -> ScreenshotTextRecognition {
        state.withLock {
            $0.levels.append(level)
            $0.mainThreadFlags.append(Thread.isMainThread)
        }
        return handler(level)
    }
}
