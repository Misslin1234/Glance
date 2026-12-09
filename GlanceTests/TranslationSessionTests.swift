import AppKit
import XCTest
@testable import Glance

@MainActor
class TranslationSessionTestCase: XCTestCase {
    var service: MockTranslationPort!
    var currentSettings: LLMSettings!
    var session: TranslationSession!

    func makeSession(
        deltaFlushInterval: TimeInterval = 0,
        stallTimeout: TimeInterval = 10,
        cache: SessionTranslationCache = SessionTranslationCache(),
        textRecognizer: (any ScreenshotTextRecognizing)? = nil,
        recognizeImageText: (@MainActor (CapturedImage) async -> ScreenshotTextRecognition)? = nil
    ) {
        service = MockTranslationPort()
        currentSettings = LLMSettings()
        session = TranslationSession(
            service: service,
            settings: { [weak self] in self?.currentSettings ?? LLMSettings() },
            cache: cache,
            textRecognizer: textRecognizer,
            recognizeImageText: recognizeImageText,
            deltaFlushInterval: deltaFlushInterval,
            stallTimeout: stallTimeout
        )
    }
}

@MainActor
final class TranslationSessionTests: TranslationSessionTestCase {
    func testTooLongRejectsWithoutCallingService() async {
        makeSession()
        let text = String(repeating: "字", count: 30_001)
        session.translate(text)

        XCTAssertEqual(session.phase?.content, .tooLong)
        XCTAssertEqual(session.phase?.original, text, "超限原文不得裁剪")
        XCTAssertTrue(service.calls.isEmpty, "超长文本不应发起请求")
    }

    func testExactLimitIsSent() async {
        makeSession()
        let text = String(repeating: "a", count: 30_000)
        session.translate(text)

        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(service.calls.map(\.text), [text])
    }

    func testSourceLimitUsesSwiftCharactersAndKeepsRejectedUnicodeText() async {
        for character in ["e\u{301}", "👨‍👩‍👧‍👦", "🇨🇳"] {
            makeSession()
            let text = String(repeating: character, count: 30_000)
            session.translate(text, sourceLanguage: .english)

            await waitUntil { self.session.phase?.content == .done }
            XCTAssertEqual(service.calls.map(\.text), [text], "组合字符在边界内须完整单次发送")

            let oversized = text + "字"
            session.translate(oversized, sourceLanguage: .english)
            XCTAssertEqual(session.phase?.content, .tooLong)
            XCTAssertEqual(session.phase?.original, oversized)
            XCTAssertEqual(service.calls.map(\.text), [text], "超限不得发送额外请求")
        }
    }

    func testDeltasAccumulateToDone() async {
        makeSession()
        service.enqueue(.deltas(["你", "好", "，世界"]))
        session.translate("hello world")

        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "你好，世界")
        XCTAssertEqual(session.phase?.original, "hello world")
    }

    func testFailureShowsMessageAndResendSucceeds() async {
        makeSession()
        service.enqueue(.fail("网络未连接"))
        session.translate("retry me")
        await waitUntil { self.session.phase?.content == .failed("网络未连接") }

        XCTAssertEqual(session.phase?.original, "retry me")
        service.enqueue(.deltas(["好了"]))
        session.resend()

        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "好了")
        XCTAssertEqual(service.calls.count, 2)
    }

    func testFailedRetryKeepsSourceCorrectionAndUsesLatestSettings() async {
        makeSession()
        currentSettings.apiKey = "旧密钥"
        service.enqueue(.fail("鉴权失败"))
        session.translate("glance", sourceLanguage: .japanese)
        await waitUntil { self.session.phase?.content == .failed("鉴权失败") }

        currentSettings.apiKey = "新密钥"
        service.enqueue(.deltas(["一瞥"]))
        session.resend()
        await waitUntil { self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.settings.apiKey), ["旧密钥", "新密钥"])
        XCTAssertEqual(service.calls.map(\.settings.sourceLanguage), [.japanese, .japanese])
        XCTAssertEqual(service.calls.map(\.text), ["glance", "glance"])
    }

    func testFailedRetryCanReturnToAutomaticSourceDetection() async {
        makeSession()
        currentSettings.automaticallySelectTargetLanguage = true
        service.enqueue(.fail("网络未连接"))
        session.translate("这是中文", sourceLanguage: .japanese)
        await waitUntil { self.session.phase?.content == .failed("网络未连接") }

        service.enqueue(.deltas(["This is Chinese"]))
        session.resend(sourceIntent: .automatic)
        await waitUntil { self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.settings.sourceLanguage), [.japanese, nil])
        XCTAssertEqual(service.calls.map(\.settings.targetLanguage), [.simplifiedChinese, .english])
    }

    func testPartialTranslationKeptOnMidStreamFailure() async {
        makeSession()
        service.enqueue(.deltasThenFail(["部分译"], "网络连接中断"))
        session.translate("sample text")

        await waitUntil { self.session.phase?.content == .failed("网络连接中断") }
        XCTAssertEqual(session.phase?.translation, "部分译")
    }

    func testNewRequestCancelsInFlightOne() async {
        makeSession()
        service.enqueue(.hang)
        service.enqueue(.deltas(["最新结果"]))
        session.translate("旧请求")
        await waitUntil { self.service.calls.count == 1 }

        session.translate("新请求")
        await waitUntil { self.session.phase?.content == .done }
        await waitUntil { self.service.hangCancelled }

        XCTAssertEqual(session.phase?.original, "新请求")
        XCTAssertEqual(session.phase?.translation, "最新结果")
        XCTAssertEqual(service.calls.map(\.text), ["旧请求", "新请求"])
    }

    func testStopCancelsAndClears() async {
        makeSession()
        service.enqueue(.hang)
        session.translate("hanging request")
        await waitUntil { self.service.calls.count == 1 }

        session.stop()
        XCTAssertNil(session.phase)
        await waitUntil { self.service.hangCancelled }

        session.resend(intent: .target(.simplifiedChinese))
        XCTAssertEqual(service.calls.count, 1, "stop 之后没有可重发的请求")
    }

    func testResendUsesLatestSettings() async {
        makeSession()
        currentSettings = LLMSettings(baseURL: "https://first.example/v4")
        service.enqueue(.fail("鉴权失败"))
        session.translate("sample text")
        await waitUntil { self.session.phase?.content == .failed("鉴权失败") }

        currentSettings = LLMSettings(baseURL: "https://second.example/v4")
        session.resend(intent: .target(.simplifiedChinese))
        await waitUntil { self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.settings.baseURL), ["https://first.example/v4", "https://second.example/v4"])
    }

    func testResendTogglesTargetLanguage() async {
        makeSession()
        service.enqueue(.deltas(["你好"]))
        service.enqueue(.deltas(["Hello"]))
        session.translate("hello world")
        await waitUntil { self.session.phase?.content == .done }

        session.resend(intent: .target(.english))
        await waitUntil { self.service.calls.count == 2 && self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.settings.targetLanguage), [.simplifiedChinese, .english], "重发请求携带切换后的目标语言")
        XCTAssertEqual(session.phase?.original, "hello world", "切语言原文不丢")
        XCTAssertEqual(session.phase?.translation, "Hello", "译文区被新结果流式替换")
        XCTAssertEqual(session.phase?.targetLanguage, .english)

        session.resend(intent: .target(.simplifiedChinese))
        XCTAssertEqual(session.phase?.content, .done, "切回已翻译过的目标语言应立即命中会话缓存")
        XCTAssertEqual(session.phase?.targetLanguage, .simplifiedChinese)
        XCTAssertEqual(session.phase?.translation, "你好")
        XCTAssertEqual(service.calls.count, 2, "命中会话缓存不重复发起云端请求")
    }

    func testGlossaryCarriedOnTranslateAndResend() async {
        makeSession()
        currentSettings = LLMSettings()
        currentSettings.glossary = [GlossaryEntry(source: "hotkey", translation: "快捷键")]
        session.translate("hotkey")
        await waitUntil { self.session.phase?.content == .done }

        session.resend(intent: .target(.english))
        await waitUntil { self.service.calls.count == 2 && self.session.phase?.content == .done }
        session.resend()
        await waitUntil { self.service.calls.count == 3 && self.session.phase?.content == .done }

        XCTAssertEqual(
            service.calls.map(\.settings.glossary),
            Array(repeating: currentSettings!.glossary, count: 3),
            "首译与「中↔英」「重译」两条重发路径都携带术语表"
        )
    }

    func testResendWithActionOverride() async {
        makeSession()
        service.enqueue(.deltas(["译文"]))
        service.enqueue(.deltas(["解释内容"]))
        service.enqueue(.deltas(["重译结果"]))
        session.translate("closure syntax")
        await waitUntil { self.session.phase?.content == .done }

        session.resend(action: .explain)
        await waitUntil { self.service.calls.count == 2 && self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.action), [.translate, .explain], "重发请求携带覆盖后的动作")
        XCTAssertEqual(service.calls.last?.settings.targetLanguage, .simplifiedChinese, "目标语言不变")
        XCTAssertEqual(session.phase?.original, "closure syntax", "换动作原文不丢")
        XCTAssertEqual(session.phase?.translation, "解释内容")
        XCTAssertEqual(session.phase?.action, .explain, "phase 动作更新，占位/复制文案跟随")

        session.resend()
        await waitUntil { self.service.calls.count == 3 && self.session.phase?.content == .done }
        XCTAssertEqual(service.calls.last?.action, .explain, "重译不带覆盖沿用当前动作")
        XCTAssertEqual(session.phase?.translation, "重译结果")
    }

    func testDefaultActionIsTranslate() async {
        makeSession()
        session.translate("hello world")
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(service.calls.map(\.action), [.translate])
    }

    func testAutomaticTargetTranslatesChineseToEnglishAndEnglishToChinese() async {
        makeSession()
        currentSettings.automaticallySelectTargetLanguage = true

        session.translate("这是中文")
        await waitUntil { self.service.calls.count == 1 && self.session.phase?.content == .done }
        XCTAssertEqual(service.calls[0].settings.targetLanguage, .english)
        XCTAssertTrue(session.phase?.detectedLanguage?.isChinese == true)
        XCTAssertTrue(session.phase?.automaticallySelectTargetLanguage == true)

        session.translate("This is English")
        await waitUntil { self.service.calls.count == 2 && self.session.phase?.content == .done }
        XCTAssertEqual(service.calls[1].settings.targetLanguage, .simplifiedChinese)
        XCTAssertFalse(session.phase?.detectedLanguage?.isChinese == true)
    }

    func testAutomaticTargetSendsOtherNaturalLanguagesToSimplifiedChinese() async {
        makeSession()
        currentSettings.automaticallySelectTargetLanguage = true

        session.translate("Bonjour tout le monde")
        await waitUntil { self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.first?.settings.targetLanguage, .simplifiedChinese)
        XCTAssertFalse(session.phase?.detectedLanguage?.isChinese == true)
    }

    func testAutomaticTargetTranslatesChineseWithLongEnglishTermsToEnglish() async {
        makeSession()
        currentSettings.automaticallySelectTargetLanguage = true
        let originals = [
            "刷新 cache",
            "请刷新 cache。",
            "这是一个 prompt。",
            "请检查 endpoint。",
            "请检查 API endpoint 的 token 和 cache。",
            "請檢查 endpoint。",
        ]
        for (index, original) in originals.enumerated() {
            session.translate(original)
            await waitUntil { self.service.calls.count == index + 1 && self.session.phase?.content == .done }
            XCTAssertEqual(service.calls.last?.settings.targetLanguage, .english, original)
            XCTAssertEqual(session.phase?.targetLanguage, .english, original)
            XCTAssertTrue(session.phase?.detectedLanguage?.isChinese == true, original)
        }
    }

    func testAutomaticTargetKeepsEnglishMixedSentencesDirectedToChinese() async {
        makeSession()
        currentSettings.automaticallySelectTargetLanguage = true
        let originals = [
            "This sentence is mostly English，只含少量中文",
            "Please refresh the cache after changing 设置.",
            "Read 文件",
        ]
        for (index, original) in originals.enumerated() {
            session.translate(original)
            await waitUntil { self.service.calls.count == index + 1 && self.session.phase?.content == .done }
            XCTAssertEqual(service.calls.last?.settings.targetLanguage, .simplifiedChinese, original)
            XCTAssertFalse(session.phase?.detectedLanguage?.isChinese == true, original)
        }
    }

    func testSourceCorrectionRecomputesAutomaticTarget() async {
        makeSession()
        currentSettings.automaticallySelectTargetLanguage = true
        session.translate("hello world")
        await waitUntil { self.session.phase?.content == .done }

        session.resend(sourceIntent: .corrected(.simplifiedChinese))
        await waitUntil { self.service.calls.count == 2 && self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.settings.targetLanguage), [.simplifiedChinese, .english])
        XCTAssertEqual(session.phase?.sourceLanguage, .simplifiedChinese)
        XCTAssertTrue(session.phase?.detectedLanguage?.wasManuallyCorrected == true)
    }

    func testManualTargetOverridesAutomaticModeAndPersistsForResend() async {
        makeSession()
        currentSettings.automaticallySelectTargetLanguage = true
        session.translate("这是中文")
        await waitUntil { self.session.phase?.content == .done }

        session.resend(intent: .target(.japanese))
        await waitUntil { self.service.calls.count == 2 && self.session.phase?.content == .done }
        session.resend()
        await waitUntil { self.service.calls.count == 3 && self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.settings.targetLanguage), [.english, .japanese, .japanese])
        XCTAssertFalse(session.phase?.automaticallySelectTargetLanguage == true)
    }

    func testAutomaticModeDoesNotSendNonlinguisticTextUntilManualTargetChosen() async {
        makeSession()
        currentSettings.automaticallySelectTargetLanguage = true
        session.translate("https://example.com/123")

        XCTAssertEqual(session.phase?.content, .languageUnrecognized)
        XCTAssertTrue(service.calls.isEmpty)

        session.resend(intent: .target(.simplifiedChinese))
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(service.calls.first?.settings.targetLanguage, .simplifiedChinese)
    }

    func testExplainKeepsConfiguredTargetWhenAutomaticTranslationIsEnabled() async {
        makeSession()
        currentSettings.automaticallySelectTargetLanguage = true
        currentSettings.targetLanguage = .japanese
        session.translate("这是中文", action: .explain)
        await waitUntil { self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.first?.settings.targetLanguage, .japanese)
        XCTAssertFalse(session.phase?.automaticallySelectTargetLanguage == true)
    }

    func testExplainActionPassesThroughAndResendKeepsIt() async {
        makeSession()
        service.enqueue(.fail("网络未连接"))
        session.translate("closure syntax", action: .explain)
        await waitUntil { self.session.phase?.content == .failed("网络未连接") }

        service.enqueue(.deltas(["解释内容"]))
        session.resend()
        await waitUntil { self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.action), [.explain, .explain])
        XCTAssertEqual(service.calls.map(\.text), ["closure syntax", "closure syntax"])
    }

    func testFailedExplainRetryKeepsTargetAfterSettingsChange() async {
        makeSession()
        currentSettings.targetLanguage = .japanese
        service.enqueue(.fail("网络未连接"))
        session.translate("term", action: .explain)
        await waitUntil { self.session.phase?.content == .failed("网络未连接") }

        currentSettings.targetLanguage = .english
        service.enqueue(.deltas(["解释"]))
        session.resend()
        await waitUntil { self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.settings.targetLanguage), [.japanese, .japanese])
        XCTAssertEqual(session.phase?.targetLanguage, .japanese)
    }

    func testDeltasAreDeferredWithinWindowAndFlushedAtEnd() async {
        makeSession(deltaFlushInterval: 10)
        service.enqueue(.deltasThenPause(["你", "好"]))
        session.translate("hello world")

        await waitUntil { self.service.paused }
        XCTAssertEqual(session.phase?.translation, "", "窗口内增量攒缓冲，不逐笔写状态")
        XCTAssertEqual(session.phase?.content, .streaming)

        service.resumePausedStreams()
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "你好", "流结束统一冲刷")
    }

    func testZeroWindowRestoresPerDeltaWrites() async {
        makeSession(deltaFlushInterval: 0)
        service.enqueue(.deltasThenPause(["你", "好"]))
        session.translate("hello world")

        await waitUntil { self.service.paused }
        XCTAssertEqual(session.phase?.translation, "你好", "窗口 0 时每个增量到达即写")

        service.resumePausedStreams()
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "你好")
    }

    func testBufferedDeltasFlushBeforeFailure() async {
        makeSession(deltaFlushInterval: 10)
        service.enqueue(.deltasThenPauseThenFail(["部分译"], "网络连接中断"))
        session.translate("sample text")

        await waitUntil { self.service.paused }
        XCTAssertEqual(session.phase?.translation, "", "窗口内增量仍在缓冲")

        service.resumePausedStreams()
        await waitUntil { self.session.phase?.content == .failed("网络连接中断") }
        XCTAssertEqual(session.phase?.translation, "部分译", "失败前冲刷，保留已到达部分")
    }

    func testBufferedDeltasSurviveStall() async {
        makeSession(deltaFlushInterval: 10, stallTimeout: 0.2)
        service.enqueue(.deltasThenPause(["尚未显示的文字"]))
        session.translate("sample text")
        await waitUntil { self.session.firstTokenLatency.milliseconds != nil }
        XCTAssertEqual(session.phase?.translation, "")
        await waitUntil { !self.session.isStreaming }
        guard case .failed = session.phase?.content else { return XCTFail("应以停滞失败收尾") }
        XCTAssertEqual(session.phase?.translation, "尚未显示的文字")
        service.resumePausedStreams()
    }

    func testCancelFlushesAndImmediateRestartUsesNewSettings() async {
        makeSession(deltaFlushInterval: 10)
        service.enqueue(.deltasThenPause(["旧文字"]))
        session.translate(TranslationService.sampleText)
        await waitUntil { self.session.firstTokenLatency.milliseconds != nil }
        let latency = session.firstTokenLatency.milliseconds
        session.cancel()
        XCTAssertEqual(session.phase?.content, .cancelled)
        XCTAssertEqual(session.phase?.translation, "旧文字")
        XCTAssertEqual(session.firstTokenLatency.milliseconds, latency)

        currentSettings.model = "new-model"
        service.enqueue(.hang)
        session.translate(TranslationService.sampleText)
        XCTAssertNil(session.firstTokenLatency.milliseconds)
        XCTAssertEqual(session.phase?.translation, "")
        service.resumePausedStreams()
        await waitUntil { self.service.calls.count == 2 }
        XCTAssertEqual(service.calls.last?.settings.model, "new-model")
        XCTAssertEqual(session.phase?.content, .streaming)
        session.cancel()
        await waitUntil { self.service.hangCancelled }
    }

    func testFirstTokenLatencyArrivesBeforeBufferedDisplayAndSurvivesCompletion() async {
        makeSession(deltaFlushInterval: 10)
        service.enqueue(.deltasThenPause(["首字"]))
        session.translate("sample text")
        await waitUntil { self.session.firstTokenLatency.milliseconds != nil }
        let latency = session.firstTokenLatency.milliseconds
        XCTAssertEqual(session.phase?.translation, "")
        service.resumePausedStreams()
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.firstTokenLatency.milliseconds, latency)
        XCTAssertEqual(session.phase?.translation, "首字")
    }

    func testFailureBeforeFirstDeltaHasNoLatency() async {
        makeSession()
        service.enqueue(.fail("失败"))
        session.translate("sample text")
        await waitUntil { self.session.phase?.content == .failed("失败") }
        XCTAssertNil(session.firstTokenLatency.milliseconds)
    }

    func testEmptyDeltasDoNotRecordFirstTokenLatency() async {
        makeSession()
        service.enqueue(.deltasThenPause(["", ""]))
        session.translate("sample text")
        await waitUntil { self.service.paused }
        XCTAssertNil(session.firstTokenLatency.milliseconds)
        XCTAssertEqual(session.phase?.translation, "")
        service.resumePausedStreams()
        await waitUntil { self.session.phase?.content == .failed("服务没有返回任何译文") }
        XCTAssertNil(session.firstTokenLatency.milliseconds)
    }

    func testWhitespaceOnlyCompletionFailsAndAPIKeyIsRedactedFromErrorMessages() async {
        makeSession()
        currentSettings.apiKey = "sk-secret-credential-999"
        service.enqueue(.deltas(["  \n\t  "]))
        session.translate("hello world")
        await waitUntil { self.session.phase?.content == .failed("服务没有返回任何译文") }

        service.enqueue(.fail("Authentication failed for key sk-secret-credential-999"))
        session.resend()
        await waitUntil {
            self.session.phase?.content == .failed("Authentication failed for key [已隐藏凭证]")
        }
    }

    func testReplacementBeforeTaskStartsSendsOnlyLatestRequest() async {
        makeSession()
        session.translate("旧请求")
        session.translate("新请求")
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(service.calls.map(\.text), ["新请求"])
        XCTAssertEqual(session.phase?.original, "新请求")
    }

    func testClosingSettingsCancelsOnlyItsOwnSession() async {
        makeSession()
        service.enqueue(.hang)
        session.translate(TranslationService.sampleText)
        let panelService = MockTranslationPort()
        panelService.enqueue(.hang)
        let panelSession = TranslationSession(service: panelService, settings: { LLMSettings() })
        panelSession.translate("面板翻译")
        await waitUntil { self.service.calls.count == 1 && panelService.calls.count == 1 }

        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let observer = SettingsWindowLifecycleObserver.LifecycleObserverView()
        observer.onClose = { [session] in session?.cancel() }
        window.contentView = observer
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: NSWindow())
        XCTAssertTrue(session.isStreaming)
        window.close()
        XCTAssertEqual(session.phase?.content, .cancelled)
        await waitUntil { self.service.hangCancelled }
        XCTAssertTrue(panelSession.isStreaming)
        XCTAssertFalse(panelService.hangCancelled)
        panelSession.stop()
        await waitUntil { panelService.hangCancelled }
    }

    func testStallFailsAfterTimeoutWithoutDeltas() async {
        makeSession(stallTimeout: 0.2)
        service.enqueue(.hang)
        session.translate("sample text")

        await waitUntil {
            if case .failed(let message) = self.session.phase?.content { return message.contains("翻译服务未响应") }
            return false
        }
        await waitUntil { self.service.hangCancelled }
    }

    func testProviderSwitchPersistsInSessionButSourceCorrectionIsOneShot() async {
        let firstID = UUID(), secondID = UUID()
        service = MockTranslationPort()
        session = TranslationSession(
            engine: TranslationEngine(cloud: service),
            settingsForProvider: { requested in
                var value = LLMSettings()
                let id = requested ?? firstID
                value.providerProfileID = id
                value.providerProfileName = id == firstID ? "默认" : "备用"
                value.apiKey = "test"
                return value
            },
            deltaFlushInterval: 0,
            stallTimeout: 10
        )
        session.translate("hello world")
        await waitUntil { self.session.phase?.content == .done }
        session.resend(providerProfileID: secondID, sourceIntent: .corrected(.japanese))
        await waitUntil { self.service.calls.count == 2 && self.session.phase?.content == .done }
        session.resend()
        await waitUntil { self.service.calls.count == 3 && self.session.phase?.content == .done }
        session.resend(sourceIntent: .automatic)
        await waitUntil { self.service.calls.count == 4 && self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.settings.providerProfileID), [firstID, secondID, secondID, secondID])
        XCTAssertEqual(service.calls.map(\.settings.sourceLanguage), [nil, .japanese, .japanese, nil])
        XCTAssertEqual(session.phase?.providerProfileName, "备用")
    }

    func testThinkingStateBeforeFirstTokenUpdatesPlaceholderWithoutRecordingFirstTokenLatency() async throws {
        makeSession(deltaFlushInterval: 0)
        service.enqueue(.thinkingThenPauseThenDeltas(["首字", "后续"]))
        session.translate("hello world")

        await waitUntil { self.service.paused && self.session.phase?.isThinking == true }
        let thinkingPhase = try XCTUnwrap(session.phase)
        XCTAssertTrue(thinkingPhase.isThinking, "收到思考信号后首字到达前应标记为思考等待态")
        XCTAssertEqual(thinkingPhase.translation, "")
        XCTAssertNil(session.firstTokenLatency.milliseconds, "思考阶段不应记录首字延迟")
        XCTAssertEqual(
            PanelPresentation(input: PanelPresentationInput(phase: thinkingPhase)).translationArea.placeholderText,
            "正在思考…"
        )

        service.resumePausedStreams()
        await waitUntil { self.session.phase?.content == .done }
        let completedPhase = try XCTUnwrap(session.phase)
        XCTAssertFalse(completedPhase.isThinking, "首字与完成态应清除思考标记")
        XCTAssertEqual(completedPhase.translation, "首字后续")
        XCTAssertNotNil(session.firstTokenLatency.milliseconds, "首个可见译文增量到达后应记录首字延迟")
    }

    func testStreamingTranslationStaysPureWithoutInlineCaretDuringAndAfterStream() async throws {
        makeSession(deltaFlushInterval: 0)
        service.enqueue(.deltasThenPause(["使用Swift", "第二段"]))
        session.translate("hello world")

        await waitUntil { self.service.paused }
        let streamingPhase = try XCTUnwrap(session.phase)
        let streamingPresentation = PanelPresentation(input: PanelPresentationInput(phase: streamingPhase))
        XCTAssertEqual(streamingPresentation.translationArea.streamingState, .streaming)
        XCTAssertNil(streamingPresentation.translationArea.placeholderText)
        XCTAssertEqual(streamingPhase.translation, "使用Swift第二段", "会话译文原文不得混入窄空格或流式光标字符")
        XCTAssertFalse(streamingPhase.translation.contains("▍"))
        XCTAssertFalse(streamingPhase.translation.contains(DesignTokens.Typography.cjkThinSpace))
        XCTAssertEqual(PanelMarkdown.blocks(from: streamingPhase.translation), [.paragraph(content: "使用Swift第二段")])
        let thin = DesignTokens.Typography.cjkThinSpace
        XCTAssertEqual(
            String(PanelMarkdown.inlineParsed(streamingPhase.translation, cachesResult: false).characters),
            "使用\(thin)Swift\(thin)第二段"
        )

        service.resumePausedStreams()
        await waitUntil { self.session.phase?.content == .done }
        let donePhase = try XCTUnwrap(session.phase)
        let donePresentation = PanelPresentation(input: PanelPresentationInput(phase: donePhase))
        XCTAssertEqual(donePresentation.translationArea.streamingState, .settled)
        XCTAssertEqual(donePhase.translation, "使用Swift第二段")
        XCTAssertEqual(donePhase.copyableText, "使用Swift第二段", "复制文本保持原始字符不混入排版窄空格")
        XCTAssertFalse(donePhase.copyableText.contains(DesignTokens.Typography.cjkThinSpace))
        XCTAssertEqual(PanelMarkdown.blocks(from: donePhase.translation), [.paragraph(content: "使用Swift第二段")])
        XCTAssertEqual(
            String(PanelMarkdown.inlineParsed(donePhase.translation).characters),
            "使用\(thin)Swift\(thin)第二段"
        )
    }

    func testSessionCacheHitCompletesSynchronouslyAndResendBypassesAndOverwritesCache() async {
        let sharedCache = SessionTranslationCache()
        makeSession(cache: sharedCache)
        let profileID = UUID()
        currentSettings.providerProfileID = profileID
        currentSettings.providerProfileName = "主力"
        service.enqueue(.deltas(["你好，世界"]))
        session.translate("hello world")
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(service.calls.count, 1)

        let secondSession = TranslationSession(
            service: service,
            settings: { [weak self] in self?.currentSettings ?? LLMSettings() },
            cache: sharedCache,
            deltaFlushInterval: 0
        )
        secondSession.translate("  hello world \n")
        XCTAssertEqual(secondSession.phase?.content, .done)
        XCTAssertEqual(secondSession.phase?.translation, "你好，世界")
        XCTAssertEqual(secondSession.phase?.engineSource, .cloudProvider(id: profileID, name: "主力"))
        XCTAssertEqual(service.calls.count, 1)

        service.enqueue(.deltas(["全新译文"]))
        secondSession.resend()
        await waitUntil { self.service.calls.count == 2 && secondSession.phase?.content == .done }
        XCTAssertEqual(secondSession.phase?.translation, "全新译文")

        session.translate("hello world")
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertEqual(session.phase?.translation, "全新译文")
        XCTAssertEqual(service.calls.count, 2)
    }

    func testFailuresStoppedPartialsAndCloudProviderTestNeverPolluteOrHitCache() async {
        let sharedCache = SessionTranslationCache()
        makeSession(cache: sharedCache)
        service.enqueue(.fail("网络失败"))
        session.translate("cache test")
        await waitUntil { self.session.phase?.content == .failed("网络失败") }
        XCTAssertEqual(sharedCache.count, 0)

        service.enqueue(.deltasThenPause(["半截内容"]))
        session.translate("cache test")
        await waitUntil { self.service.paused }
        session.cancel()
        XCTAssertEqual(session.phase?.content, .cancelled)
        service.resumePausedStreams()
        XCTAssertEqual(sharedCache.count, 0)

        service.enqueue(.deltas(["正式译文"]))
        session.translate("cache test")
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(service.calls.count, 3)
        XCTAssertEqual(sharedCache.count, 1)

        service.enqueue(.deltas(["探针结果"]))
        session.translate("cache test", mode: .cloudProviderTest)
        await waitUntil { self.service.calls.count == 4 && self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "探针结果")

        session.translate("cache test")
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertEqual(session.phase?.translation, "正式译文")
        XCTAssertEqual(service.calls.count, 4)
    }

    func testVisionAutoTargetUsesFastRecognitionAndSwitchingToLocalUpgradesToAccurate() async {
        let recognizer = LevelProbeTextRecognizer { level in
            level == .fast ? .text("Fast English probe") : .text("Accurate English text")
        }
        makeSession(textRecognizer: recognizer)
        currentSettings.screenshotTranslationMode = .vision
        currentSettings.automaticallySelectTargetLanguage = true
        let image = CapturedImage(pngData: Data([0x89, 0x50]), pixelSize: CGSize(width: 20, height: 20))

        service.enqueue(.deltas(["看图结果"]))
        session.translate(image: image)
        await waitUntil { self.service.imageCalls.count == 1 && self.session.phase?.content == .done }
        XCTAssertEqual(recognizer.levels, [.fast])
        XCTAssertEqual(service.imageCalls.first?.settings.targetLanguage, .simplifiedChinese)

        service.enqueue(.deltas(["精识结果"]))
        XCTAssertTrue(session.setScreenshotMode(.localRecognition))
        await waitUntil { self.service.calls.count == 1 && self.session.phase?.content == .done }
        XCTAssertEqual(recognizer.levels, [.fast, .accurate])
        XCTAssertEqual(service.calls.first?.text, "Accurate English text")
    }

    func testStartOffMainBeginsPreparationWithoutBlockingOnMainActor() async {
        let started = DispatchSemaphore(value: 0)
        let recognizer = LevelProbeTextRecognizer { _ in
            started.signal()
            return .text("Off-main text")
        }
        makeSession(textRecognizer: recognizer)
        let image = CapturedImage(pngData: Data([0x89, 0x50]), pixelSize: CGSize(width: 20, height: 20))
        service.enqueue(.deltas(["后台准备结果"]))

        session.translate(image: image)
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(recognizer.mainThreadFlags, [false])
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "后台准备结果")
    }
}

final class MockTranslationPort: TranslationPort, @unchecked Sendable {
    var requiresConfiguredAPIKey = false

    enum Behavior: Sendable {
        case deltas([String])
        case deltasThenFail([String], String)
        case fail(String)
        case hang
        case deltasThenPause([String])
        case deltasThenPauseThenFail([String], String)
        case thinkingThenPauseThenDeltas([String])
        case deltasWithGap([String], gapMilliseconds: UInt64)
    }

    struct Call: Sendable {
        var text: String
        var action: HintAction
        var settings: LLMSettings
        var dictionaryEntry: LocalDictionary.Entry? = nil
        var selectionContext: String? = nil
    }

    struct ImageCall: Sendable, Equatable {
        var image: CapturedImage
        var settings: LLMSettings
    }

    private let lock = NSLock()
    private var behaviors: [Behavior] = []
    private var recordedCalls: [Call] = []
    private var recordedImageCalls: [ImageCall] = []
    private var hangTerminated = false
    private var pauseContinuations: [CheckedContinuation<Void, Never>] = []

    var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return recordedCalls
    }

    var imageCalls: [ImageCall] {
        lock.lock(); defer { lock.unlock() }
        return recordedImageCalls
    }

    var hangCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return hangTerminated
    }

    var paused: Bool {
        lock.lock(); defer { lock.unlock() }
        return !pauseContinuations.isEmpty
    }

    func resumePausedStreams() {
        lock.lock()
        let continuations = pauseContinuations
        pauseContinuations = []
        lock.unlock()
        for continuation in continuations { continuation.resume() }
    }

    func enqueue(_ behavior: Behavior) {
        lock.lock(); defer { lock.unlock() }
        behaviors.append(behavior)
    }

    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        try stream(
            text: text,
            action: action,
            settings: settings,
            dictionaryEntry: nil,
            selectionContext: nil
        )
    }

    func stream(
        text: String,
        action: HintAction,
        settings: LLMSettings,
        dictionaryEntry: LocalDictionary.Entry?,
        selectionContext: String?
    ) throws -> LLMStream {
        lock.lock()
        recordedCalls.append(
            Call(
                text: text,
                action: action,
                settings: settings,
                dictionaryEntry: dictionaryEntry,
                selectionContext: selectionContext
            )
        )
        let behavior = behaviors.isEmpty ? .deltas(["默认译文"]) : behaviors.removeFirst()
        lock.unlock()

        return makeStream(behavior: behavior)
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        lock.lock()
        recordedImageCalls.append(ImageCall(image: image, settings: settings))
        let behavior = behaviors.isEmpty ? .deltas(["默认译文"]) : behaviors.removeFirst()
        lock.unlock()

        return makeStream(behavior: behavior)
    }

    private func makeStream(behavior: Behavior) -> LLMStream {
        LLMStream { continuation in
            switch behavior {
            case .deltas(let parts):
                Task { @MainActor in
                    for part in parts { continuation.yield(.text(part)) }
                    continuation.finish()
                }
            case .deltasThenFail(let parts, let message):
                Task { @MainActor in
                    for part in parts { continuation.yield(.text(part)) }
                    continuation.finish(throwing: LLMError(.network(message)))
                }
            case .fail(let message):
                Task { @MainActor in
                    continuation.finish(throwing: LLMError(.network(message)))
                }
            case .deltasThenPause(let parts):
                Task { @MainActor in
                    for part in parts { continuation.yield(.text(part)) }
                    await self.waitForResume()
                    continuation.finish()
                }
            case .deltasThenPauseThenFail(let parts, let message):
                Task { @MainActor in
                    for part in parts { continuation.yield(.text(part)) }
                    await self.waitForResume()
                    continuation.finish(throwing: LLMError(.network(message)))
                }
            case .thinkingThenPauseThenDeltas(let parts):
                Task { @MainActor in
                    continuation.yield(.thinking)
                    await self.waitForResume()
                    for part in parts { continuation.yield(.text(part)) }
                    continuation.finish()
                }
            case .deltasWithGap(let parts, let gapMilliseconds):
                Task { @MainActor in
                    for part in parts {
                        continuation.yield(.text(part))
                        try? await Task.sleep(for: .milliseconds(gapMilliseconds))
                    }
                    continuation.finish()
                }
            case .hang:
                continuation.onTermination = { [weak self] _ in
                    self?.recordHangTermination()
                }
            }
        }
    }

    private func waitForResume() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            pauseContinuations.append(continuation)
            lock.unlock()
        }
    }

    private func recordHangTermination() {
        lock.lock(); defer { lock.unlock() }
        hangTerminated = true
    }
}
