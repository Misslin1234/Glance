import AppKit
import XCTest
@testable import Glance

@MainActor
final class TranslationSessionDictionaryTests: TranslationSessionTestCase {
    func testUnconfiguredServiceHitsLocalDictionaryAcrossCapturedInputAndScreenshot() async throws {
        makeSession(recognizeImageText: { _ in .text("went") })
        service.requiresConfiguredAPIKey = true
        currentSettings.apiKey = ""

        currentSettings.targetLanguage = .japanese
        session.translate("apple", origin: .capturedText)
        let capturedPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(capturedPhase.content, .done)
        XCTAssertEqual(capturedPhase.providerProfileName, "本地词典")
        XCTAssertNil(capturedPhase.providerProfileID)
        XCTAssertEqual(capturedPhase.dictionaryEntry?.headword.lowercased(), "apple")
        XCTAssertEqual(capturedPhase.translation, "")
        XCTAssertTrue(capturedPhase.copyableText.contains("苹果"))
        XCTAssertTrue(capturedPhase.speakableOutputText.contains("苹果"))
        XCTAssertTrue(capturedPhase.isPureLocalDictionaryResult)
        XCTAssertEqual(capturedPhase.detectedLanguage?.languageCode, "en")
        XCTAssertEqual(capturedPhase.detectedLanguage?.isLowConfidence, false)
        XCTAssertEqual(capturedPhase.targetLanguage, .simplifiedChinese)
        XCTAssertTrue(service.calls.isEmpty, "无 API Key 命中本地词典不得发起网络请求")

        session.translate("run out", action: .explain, origin: .input)
        let inputPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(inputPhase.content, .done)
        XCTAssertEqual(inputPhase.providerProfileName, "本地词典")
        XCTAssertEqual(inputPhase.dictionaryEntry?.headword.lowercased(), "run out")
        XCTAssertEqual(inputPhase.translation, "")
        XCTAssertFalse(inputPhase.copyableText.isEmpty)
        XCTAssertEqual(inputPhase.speakableOutputText, inputPhase.copyableText)
        XCTAssertTrue(service.calls.isEmpty)

        session.translate(image: makeTestImage(), screenshotMode: .localRecognition)
        await waitUntil { self.session.phase?.content == .done }
        let screenshotPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(screenshotPhase.providerProfileName, "本地词典")
        XCTAssertEqual(screenshotPhase.dictionaryEntry?.inflection?.lemma, "go")
        XCTAssertEqual(screenshotPhase.dictionaryEntry?.inflection?.note, "went 是 go 的过去式")
        XCTAssertEqual(screenshotPhase.translation, "")
        XCTAssertTrue(screenshotPhase.copyableText.contains("went 是 go 的过去式"))
        XCTAssertEqual(screenshotPhase.speakableOutputText, screenshotPhase.copyableText)
        XCTAssertTrue(service.calls.isEmpty)
        XCTAssertTrue(service.imageCalls.isEmpty)
    }

    func testUnconfiguredServiceMissDistinguishesUnrecordedWordFromSentenceCodeAndCustomAction() async {
        makeSession(recognizeImageText: { _ in .text("zyxwvutsrq") })
        service.requiresConfiguredAPIKey = true
        currentSettings.apiKey = ""

        session.translate("zyxwvutsrq")
        XCTAssertEqual(session.phase?.failureOffersSettings, true)
        XCTAssertEqual(
            session.phase?.content,
            .failed("本地词典未收录该词，可在设置中下载完整词典或配置翻译服务")
        )
        XCTAssertTrue(service.calls.isEmpty)

        for sentence in ["Thank you.", "hello world today"] {
            session.translate(sentence)
            XCTAssertEqual(session.phase?.failureOffersSettings, true)
            XCTAssertEqual(
                session.phase?.content,
                .failed("本地词典仅支持英文单词与短语查询；翻译长句或解释代码请配置翻译服务")
            )
            XCTAssertTrue(service.calls.isEmpty)
        }

        session.translate("useLayoutEffect")
        XCTAssertEqual(session.phase?.failureOffersSettings, true)
        XCTAssertEqual(
            session.phase?.content,
            .failed("本地词典仅支持英文单词与短语查询；翻译长句或解释代码请配置翻译服务")
        )
        XCTAssertTrue(service.calls.isEmpty)

        session.translate("这是一段需要大模型翻译的中文长句。")
        XCTAssertEqual(session.phase?.failureOffersSettings, true)
        XCTAssertEqual(
            session.phase?.content,
            .failed("本地词典仅支持英文单词与短语查询；翻译长句或解释代码请配置翻译服务")
        )
        XCTAssertTrue(service.calls.isEmpty)

        for foreignWord in ["bonjour", "danke", "gracias"] {
            session.translate(foreignWord)
            XCTAssertEqual(session.phase?.failureOffersSettings, true)
            XCTAssertEqual(
                session.phase?.content,
                .failed("本地词典仅支持英文单词与短语查询；翻译长句或解释代码请配置翻译服务"),
                "\(foreignWord) 已被识别为非英语外语词，不应提示为未收录英文词条"
            )
            XCTAssertTrue(service.calls.isEmpty)
        }

        session.translate(
            "apple",
            action: .custom(CustomActionConfig(name: "润色", prompt: "Polish"))
        )
        XCTAssertEqual(session.phase?.failureOffersSettings, true)
        XCTAssertEqual(
            session.phase?.content,
            .failed("本地词典仅支持英文单词与短语查询；翻译长句或解释代码请配置翻译服务")
        )
        XCTAssertTrue(service.calls.isEmpty)

        session.translate(image: makeTestImage(), screenshotMode: .localRecognition)
        await waitUntil {
            if case .failed = self.session.phase?.content { return true }
            return false
        }
        XCTAssertEqual(session.phase?.failureOffersSettings, true)
        XCTAssertEqual(
            session.phase?.content,
            .failed("本地词典未收录该词，可在设置中下载完整词典或配置翻译服务")
        )
        XCTAssertTrue(service.calls.isEmpty)

        session.translate(image: makeTestImage(), screenshotMode: .vision)
        XCTAssertEqual(session.phase?.failureOffersSettings, true)
        XCTAssertEqual(
            session.phase?.content,
            .failed("本地词典仅支持英文单词与短语查询；翻译长句或解释代码请配置翻译服务")
        )
        XCTAssertTrue(service.imageCalls.isEmpty)
    }

    func testConfiguredServiceLocalDictionaryHitCompletesOfflineImmediatelyAndStreamsContextualExplanationOnDemand() async throws {
        makeSession()
        service.requiresConfiguredAPIKey = true
        currentSettings.apiKey = "sk-configured"
        currentSettings.providerProfileName = "OpenAI"

        session.translate(
            "went",
            action: .translate,
            origin: .capturedText,
            selectionContext: "She went to the river bank yesterday."
        )

        let offlinePhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(offlinePhase.content, .done)
        XCTAssertEqual(offlinePhase.engineSource, .localDictionary)
        XCTAssertTrue(offlinePhase.isPureLocalDictionaryResult)
        XCTAssertEqual(offlinePhase.dictionaryEntry?.inflection?.lemma, "go")
        XCTAssertEqual(offlinePhase.dictionaryEntry?.inflection?.note, "went 是 go 的过去式")
        XCTAssertEqual(offlinePhase.selectionContext, "She went to the river bank yesterday.")
        XCTAssertEqual(offlinePhase.providerProfileName, LocalDictionary.providerDisplayName)
        XCTAssertTrue(service.calls.isEmpty, "点「译」命中本地词典应离线瞬出，不自动调用云端大模型")

        service.enqueue(.deltasThenPause(["在当前句中，", "went 表示“去了（某地）”。"]))
        session.explainDictionaryInContext()

        let streamingPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(streamingPhase.content, .streaming)
        XCTAssertEqual(streamingPhase.dictionaryEntry?.inflection?.lemma, "go")
        XCTAssertEqual(streamingPhase.selectionContext, "She went to the river bank yesterday.")
        XCTAssertEqual(streamingPhase.providerProfileName, "OpenAI")
        XCTAssertFalse(streamingPhase.isPureLocalDictionaryResult)

        await waitUntil { self.service.paused }
        XCTAssertEqual(session.phase?.translation, "在当前句中，went 表示“去了（某地）”。")
        XCTAssertEqual(session.phase?.dictionaryEntry?.inflection?.lemma, "go", "流式追加期间保留顶部本地词典词条")

        service.resumePausedStreams()
        await waitUntil { self.session.phase?.content == .done }
        let donePhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(donePhase.translation, "在当前句中，went 表示“去了（某地）”。")
        XCTAssertEqual(donePhase.dictionaryEntry?.inflection?.lemma, "go")
        XCTAssertFalse(donePhase.isPureLocalDictionaryResult)

        let call = try XCTUnwrap(service.calls.first)
        XCTAssertEqual(call.text, "went")
        XCTAssertEqual(call.dictionaryEntry?.inflection?.lemma, "go")
        XCTAssertEqual(call.selectionContext, "She went to the river bank yesterday.")
    }

    func testAutomaticModeDictionaryHitsOverrideSingleWordMisclassificationAndPunctuatedCodeFalsePositives() async throws {
        makeSession()
        service.requiresConfiguredAPIKey = true
        currentSettings.apiKey = "sk-configured"
        currentSettings.automaticallySelectTargetLanguage = true

        for (index, input) in ["apple", "apple;", "(let down)", "\"let go\""].enumerated() {
            session.translate(input, action: .translate)

            let offlinePhase = try XCTUnwrap(session.phase)
            XCTAssertEqual(offlinePhase.content, .done, "\(input) 命中本地词典后不应卡在 .languageUnrecognized")
            XCTAssertEqual(offlinePhase.engineSource, .localDictionary)
            XCTAssertNotNil(offlinePhase.dictionaryEntry, "\(input) 应命中本地词典")
            XCTAssertEqual(offlinePhase.detectedLanguage?.languageCode, "en", "\(input) 命中英文词典后源语言应锁定为英语而非误判为土耳其语等")
            XCTAssertEqual(offlinePhase.detectedLanguage?.isLowConfidence, false)
            XCTAssertEqual(offlinePhase.targetLanguage, .simplifiedChinese)
            XCTAssertEqual(service.calls.count, index)

            service.enqueue(.deltas(["语境解释-\(index)"]))
            session.explainDictionaryInContext()
            await waitUntil { self.service.calls.count == index + 1 && self.session.phase?.content == .done }
            XCTAssertEqual(session.phase?.translation, "语境解释-\(index)")
        }
    }

    func testConfiguredServiceLocalDictionaryHitKeepsEntryOnFailureAndPreservesSelectionContextAcrossResend() async throws {
        makeSession()
        service.requiresConfiguredAPIKey = true
        currentSettings.apiKey = "sk-configured"

        session.translate(
            "bank",
            action: .translate,
            origin: .capturedText,
            selectionContext: "He deposited the check at the bank."
        )
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertEqual(session.phase?.engineSource, .localDictionary)
        XCTAssertTrue(service.calls.isEmpty)

        service.enqueue(.fail("网络连接中断"))
        session.explainDictionaryInContext()
        await waitUntil { self.session.phase?.content == .failed("网络连接中断") }

        let failedPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(failedPhase.dictionaryEntry?.headword.lowercased(), "bank", "大模型流失败时仍须保留顶部本地词典卡片")
        XCTAssertEqual(failedPhase.selectionContext, "He deposited the check at the bank.")

        service.enqueue(.deltas(["在此句中指“银行”。"]))
        session.resend()
        await waitUntil { self.session.phase?.content == .done }

        XCTAssertEqual(session.phase?.translation, "在此句中指“银行”。")
        XCTAssertEqual(session.phase?.dictionaryEntry?.headword.lowercased(), "bank")
        XCTAssertEqual(service.calls.count, 2)
        XCTAssertEqual(service.calls.last?.dictionaryEntry?.headword.lowercased(), "bank")
        XCTAssertEqual(service.calls.last?.selectionContext, "He deposited the check at the bank.")
    }

    func testConfiguredServiceMissSkipsDictionaryAndSendsStandardPipeline() async throws {
        makeSession()
        service.requiresConfiguredAPIKey = true
        currentSettings.apiKey = "sk-configured"

        let cases: [(text: String, action: HintAction)] = [
            ("The quick brown fox jumps over the lazy dog.", .translate),
            ("这是一段需要翻译的中文句子。", .translate),
            ("useLayoutEffect", .explain),
            ("zyxwvutsrq", .translate),
            ("apple", .custom(CustomActionConfig(name: "润色", prompt: "Polish"))),
        ]

        for (index, item) in cases.enumerated() {
            service.enqueue(.deltas(["结果-\(index)"]))
            session.translate(item.text, action: item.action)
            await waitUntil { self.service.calls.count == index + 1 && self.session.phase?.content == .done }

            let phase = try XCTUnwrap(session.phase)
            XCTAssertNil(phase.dictionaryEntry, "\(item.text) 不应产生本地词典卡片")
            XCTAssertEqual(phase.translation, "结果-\(index)")
            let call = try XCTUnwrap(service.calls.last)
            XCTAssertNil(call.dictionaryEntry, "\(item.text) 应走原有大模型管线（dictionaryEntry == nil）")
        }
    }
}
