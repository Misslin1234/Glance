import XCTest
@testable import Glance

final class LLMSettingsTests: XCTestCase {
    /// 新装用户默认值：OpenAI 兼容协议 + GLM 预置 + 简体中文。
    func testFreshDefaultsPresetGLM() {
        let settings = LLMSettings()
        XCTAssertEqual(settings.apiProtocol, .openAI)
        XCTAssertEqual(settings.baseURL, "https://open.bigmodel.cn/api/paas/v4")
        XCTAssertEqual(settings.model, "glm-4.6")
        XCTAssertEqual(settings.targetLanguage, .simplifiedChinese)
        XCTAssertEqual(settings.apiKey, "")
        XCTAssertTrue(settings.prefersLocalSystemTranslation)
    }

    func testAnthropicDefaults() {
        XCTAssertEqual(APIProtocol.anthropic.defaultBaseURL, "https://api.anthropic.com")
        XCTAssertFalse(APIProtocol.anthropic.defaultModel.isEmpty)
    }

    func testDisplayNames() {
        XCTAssertEqual(APIProtocol.openAI.displayName, "OpenAI 兼容")
        XCTAssertEqual(APIProtocol.anthropic.displayName, "Anthropic 兼容")
        XCTAssertEqual(TargetLanguage.simplifiedChinese.displayName, "简体中文")
    }

    /// 目标语言可改：枚举覆盖全部可选值，默认简体中文。
    func testTargetLanguageOptions() {
        XCTAssertEqual(TargetLanguage.allCases.count, 4)
        XCTAssertEqual(TargetLanguage.allCases.first, .simplifiedChinese)
    }

    /// 快捷条「中↔英」切换目标：简体中文 ↔ 英语互切，其余切回简体中文（工单 #12）。
    func testQuickBarToggleTarget() {
        XCTAssertEqual(TargetLanguage.simplifiedChinese.quickBarToggleTarget, .english)
        XCTAssertEqual(TargetLanguage.english.quickBarToggleTarget, .simplifiedChinese)
        XCTAssertEqual(TargetLanguage.japanese.quickBarToggleTarget, .simplifiedChinese)
        XCTAssertEqual(TargetLanguage.traditionalChinese.quickBarToggleTarget, .simplifiedChinese)
    }

    func testSourceLanguageCorrectionMenuCannotBeReadAsTargetLanguage() {
        XCTAssertEqual(SourceLanguage.english.correctionMenuTitle, "原文是英语")
        XCTAssertEqual(SourceLanguage.simplifiedChinese.correctionMenuTitle, "原文是简体中文")
    }

    func testTranslationTargetModeMapsAutomaticAndFixedLanguages() {
        XCTAssertNil(TranslationTargetMode.automatic.targetLanguage)
        XCTAssertEqual(TranslationTargetMode.fixed(.english), .english)
        XCTAssertEqual(TranslationTargetMode.japanese.targetLanguage, .japanese)
    }

    func testLocalLanguageDetectorRecognizesChineseAndNonChineseLanguages() throws {
        let chinese = try XCTUnwrap(LocalLanguageDetector.detect("这是一个中文句子"))
        XCTAssertTrue(chinese.isChinese)
        XCTAssertEqual(chinese.displayName, "简体中文")

        XCTAssertEqual(LocalLanguageDetector.detect("Hello from Glance")?.languageCode, "en")
        XCTAssertEqual(LocalLanguageDetector.detect("これは日本語です")?.languageCode, "ja")
        XCTAssertEqual(LocalLanguageDetector.detect("이 문장은 한국어입니다")?.languageCode, "ko")
        XCTAssertFalse(try XCTUnwrap(LocalLanguageDetector.detect("Bonjour tout le monde")).isChinese)
        XCTAssertEqual(LocalLanguageDetector.detect("OK")?.languageCode, "en", "极短但明确的英文仍应识别")
    }

    func testLocalLanguageDetectorUsesDominantScriptForChineseMixedText() throws {
        let traditional = try XCTUnwrap(LocalLanguageDetector.detect("這是一段繁體中文內容"))
        XCTAssertTrue(traditional.isChinese)

        let chineseDominant = try XCTUnwrap(LocalLanguageDetector.detect("这是主要的中文内容 with API"))
        XCTAssertTrue(chineseDominant.isChinese)

        let englishDominant = try XCTUnwrap(LocalLanguageDetector.detect("This sentence is mostly English，只含少量中文"))
        XCTAssertFalse(englishDominant.isChinese)
    }

    func testLocalLanguageDetectorRejectsNonlinguisticInput() {
        XCTAssertNil(LocalLanguageDetector.detect("123 + 456"))
        XCTAssertNil(LocalLanguageDetector.detect("https://example.com/path"))
        XCTAssertNil(LocalLanguageDetector.detect("let value = foo(bar);"))
    }

    func testLocalLanguageDetectorReusesRecentCachedResultThreadSafely() async {
        let english = LocalLanguageDetector.detect("  Hello from Glance cache test  ")
        XCTAssertEqual(english?.languageCode, "en")
        XCTAssertEqual(
            LocalLanguageDetector.detect("Hello from Glance cache test"),
            english,
            "规整后相同的文本应直接返回一致的缓存识别结果"
        )
        XCTAssertNil(LocalLanguageDetector.detect("   123456   "))
        XCTAssertNil(LocalLanguageDetector.detect("123456"))

        await withTaskGroup(of: DetectedLanguage?.self) { group in
            for index in 0..<16 {
                let sample = index.isMultiple(of: 2)
                    ? "这是并发缓存验证的中文文本"
                    : "Concurrent language detection cache verification"
                group.addTask {
                    LocalLanguageDetector.detect(sample)
                }
            }
            for await detected in group {
                XCTAssertNotNil(detected)
            }
        }
    }

    func testMixedTextWithEqualWordCountsUsesLeadingLanguageAndSignalsUncertainty() throws {
        let chinese = try XCTUnwrap(LocalLanguageDetector.detect("刷新 cache"))
        XCTAssertTrue(chinese.isChinese)
        XCTAssertTrue(chinese.isLowConfidence)
        XCTAssertLessThan(chinese.confidence, 0.45)

        let english = try XCTUnwrap(LocalLanguageDetector.detect("Read 文件"))
        XCTAssertFalse(english.isChinese)
        XCTAssertTrue(english.isLowConfidence)
        XCTAssertLessThan(english.confidence, 0.45)
    }

    func testMixedTextTokenizesChineseRunsWithoutSpacesOrEnglishLengthBias() throws {
        for text in ["这是主要的中文内容 with API", "API 的 token 已过期", "请检查 endpoint。", "请检查 OpenAI-compatible endpoint。"] {
            XCTAssertTrue(try XCTUnwrap(LocalLanguageDetector.detect(text)).isChinese, text)
        }
        for text in ["This sentence is mostly English，只含少量中文", "Please refresh the cache after changing 设置."] {
            XCTAssertFalse(try XCTUnwrap(LocalLanguageDetector.detect(text)).isChinese, text)
        }
    }

    /// 旧版单槽位记录没有 id（工单 #40）：解码补发新 id 而不是整份作废，
    /// 名称与提示词原样保留；新格式记录的 id 原样读回。
    func testCustomActionConfigDecodesLegacyJSONWithoutID() throws {
        let legacy = try JSONDecoder().decode(CustomActionConfig.self, from: Data(#"{"name":"润色","prompt":"polish"}"#.utf8))
        XCTAssertEqual(legacy.name, "润色")
        XCTAssertEqual(legacy.prompt, "polish")

        let migrated = CustomActionConfig(id: UUID(uuidString: "BA187D9E-2B9A-4E62-9B62-2E3F0B5E6F9A")!, name: "润色", prompt: "polish")
        let data = try JSONEncoder().encode(migrated)
        let decoded = try JSONDecoder().decode(CustomActionConfig.self, from: data)
        XCTAssertEqual(decoded, migrated, "id 随编码写盘、原样读回")
    }

    func testLocalLanguageDetectorDoesNotMisclassifyKatakanaMiddleDotOrIncidentalKanaInChinese() {
        let middleDot = LocalLanguageDetector.detect("阿尔伯特・爱因斯坦提出相对论")
        XCTAssertEqual(middleDot?.languageCode, SourceLanguage.simplifiedChinese.rawValue)

        let incidentalKana = LocalLanguageDetector.detect("这段中文技术文档讨论字符编码规范，顺便提到一个の符号的历史来源与排版规则。")
        XCTAssertEqual(incidentalKana?.languageCode, SourceLanguage.simplifiedChinese.rawValue)

        let genuineJapanese = LocalLanguageDetector.detect("日本の心")
        XCTAssertEqual(genuineJapanese?.languageCode, SourceLanguage.japanese.rawValue)
    }

    func testStreamClientsRejectEmptyModelBeforeSending() {
        var settings = LLMSettings(baseURL: "https://api.openai.com/v1", model: "   ", apiKey: "test-key")
        XCTAssertThrowsError(try OpenAIStreamClient.makeRequest(settings: settings, system: "sys", user: "hi")) { error in
            XCTAssertEqual((error as? LLMError)?.code, .missingModel)
        }
        settings.apiProtocol = .anthropic
        settings.baseURL = "https://api.anthropic.com"
        settings.anthropicMaxOutputTokens = 1024
        XCTAssertThrowsError(try AnthropicStreamClient.makeRequest(settings: settings, system: "sys", user: "hi")) { error in
            XCTAssertEqual((error as? LLMError)?.code, .missingModel)
        }
    }

    @MainActor
    func testDisablingPrefersLocalSystemTranslationRoutesToCloudAndSkipsSpeculation() async throws {
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let cloud = MockTranslationPort()
        cloud.requiresConfiguredAPIKey = true
        let system = MockSystemTranslationPort(statuses: [pair: .installed])
        system.handler = { text, resolvedPair in
            SystemTranslationResult(
                text: "本地译文：\(text)",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 4.0
            )
        }

        var settings = LLMSettings()
        settings.apiKey = "sk-configured"
        settings.providerProfileName = "主力云端"
        settings.targetLanguage = .simplifiedChinese
        settings.prefersLocalSystemTranslation = false

        let engine = TranslationEngine(
            cloud: cloud,
            dictionary: .shared,
            systemEngine: system,
            cache: SessionTranslationCache()
        )
        let session = TranslationSession(engine: engine, settings: { settings }, deltaFlushInterval: 0)

        let sentence = "Good morning, everyone in the studio."
        engine.beginSpeculation(for: CapturedText(text: sentence, method: .accessibility), settings: settings)
        await Task.yield()
        XCTAssertEqual(system.translateCallCount, 0, "关闭本地极速翻译时不得触发端侧预译")

        cloud.enqueue(.deltas(["演播室的各位早安。"]))
        session.translate(sentence)
        await waitUntil { cloud.calls.count == 1 && session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .cloudProvider(id: nil, name: "主力云端"))
        XCTAssertEqual(session.phase?.translation, "演播室的各位早安。")
        XCTAssertEqual(system.translateCallCount, 0)

        session.translate("apple")
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertEqual(session.phase?.engineSource, .localDictionary, "关闭系统本地翻译不影响英文单词的本地词典查词")

        settings.prefersLocalSystemTranslation = true
        session.translate("Have a great afternoon in the studio.")
        await waitUntil { session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .systemTranslation)
        XCTAssertEqual(system.translateCallCount, 1)
        XCTAssertEqual(cloud.calls.count, 1)
    }
}
