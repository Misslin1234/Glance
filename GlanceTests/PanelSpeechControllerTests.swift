import AVFoundation
import XCTest
@testable import Glance

@MainActor
final class PanelSpeechControllerTests: XCTestCase {
    func testSimplifiedChineseMapsToMainlandMandarinVoice() {
        XCTAssertEqual(
            PanelSpeechController.detectedLanguageCode(for: "这台机器学习模型用了大量训练数据，效果非常好。"),
            "zh-CN"
        )
    }

    func testTraditionalChineseMapsToTaiwaneseMandarinVoice() {
        XCTAssertEqual(
            PanelSpeechController.detectedLanguageCode(for: "這台機器學習模型用了大量訓練資料，效果非常好。"),
            "zh-TW"
        )
    }

    func testEnglishMapsToUSEnglishVoice() {
        XCTAssertEqual(
            PanelSpeechController.detectedLanguageCode(for: "The quick brown fox jumps over the lazy dog."),
            "en-US"
        )
    }

    func testJapaneseMapsToJapaneseVoice() {
        XCTAssertEqual(
            PanelSpeechController.detectedLanguageCode(for: "今日はいい天気なので、公園を散歩しましょう。"),
            "ja-JP"
        )
    }

    func testKoreanMapsToKoreanVoice() {
        XCTAssertEqual(
            PanelSpeechController.detectedLanguageCode(for: "오늘 날씨가 좋으니까 공원으로 산책하러 갑시다."),
            "ko-KR"
        )
    }

    func testUnknownLanguageFallsBackToRawValue() {
        XCTAssertEqual(
            PanelSpeechController.detectedLanguageCode(for: "Bonjour, ceci est un exemple de texte en français."),
            "fr"
        )
    }

    func testCancelledUtteranceLateCallbacksDoNotClearNewUtteranceSpeakingID() async throws {
        let stub = StubSpeechSynthesizer()
        let controller = PanelSpeechController(synthesizer: stub)
        let dummySynthesizer = AVSpeechSynthesizer()

        controller.toggle(text: "First original sentence", id: "original", languageCode: "en-US")
        XCTAssertEqual(controller.speakingID, "original")
        let firstUtterance = try XCTUnwrap(stub.lastUtterance)

        controller.toggle(text: "第二句译文", id: "translation", languageCode: "zh-CN")
        XCTAssertEqual(controller.speakingID, "translation")
        XCTAssertEqual(stub.speakCount, 2)

        controller.speechSynthesizer(dummySynthesizer, didFinish: firstUtterance)
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(controller.speakingID, "translation", "已取消的旧语句迟到回调不得清空新语句朗读状态")

        autoreleasepool {
            stub.finishCurrentUtterance()
        }
        await Task.yield()
        await Task.yield()
        XCTAssertNil(controller.speakingID, "当前语句自然结束时正常清空朗读状态")
    }

    func testNaturalFinishWhenSynthesizerReleasesUtteranceClearsSpeakingID() async {
        let stub = StubSpeechSynthesizer()
        let controller = PanelSpeechController(synthesizer: stub)

        autoreleasepool {
            controller.toggle(text: "The quick brown fox", id: "translation", languageCode: "en-US")
        }
        XCTAssertEqual(controller.speakingID, "translation")

        autoreleasepool {
            stub.finishCurrentUtterance()
        }
        await Task.yield()
        await Task.yield()
        XCTAssertNil(controller.speakingID, "语句自然结束且合成器释放实例后必须清空朗读状态")
    }

    func testToggleAndStopCancelUtteranceDuringAsyncStartupBeforeIsSpeakingBecomesTrue() {
        let stub = StubSpeechSynthesizer(delaysIsSpeaking: true)
        let controller = PanelSpeechController(synthesizer: stub)

        controller.toggle(text: "Hello world", id: "translation", languageCode: "en-US")
        XCTAssertEqual(controller.speakingID, "translation")
        XCTAssertFalse(stub.isSpeaking, "模拟系统异步起播尚未置 true")
        XCTAssertEqual(stub.speakCount, 1)

        controller.toggle(text: "Hello world", id: "translation", languageCode: "en-US")
        XCTAssertNil(controller.speakingID, "起播窗口再次点击应立即停止而非重播")
        XCTAssertEqual(stub.speakCount, 1)
        XCTAssertEqual(stub.stopCount, 1)

        controller.toggle(text: "Another sentence", id: "original", languageCode: "en-US")
        controller.stop()
        XCTAssertNil(controller.speakingID)
        XCTAssertEqual(stub.stopCount, 2, "stop() 在异步起播阶段也必须真正停止合成器")
    }

    func testSecondSpeechControllerStopsFirstControllerBeforeSpeaking() {
        let stubA = StubSpeechSynthesizer()
        let stubB = StubSpeechSynthesizer()
        let controllerA = PanelSpeechController(synthesizer: stubA)
        let controllerB = PanelSpeechController(synthesizer: stubB)

        controllerA.toggle(text: "First panel", id: "translation", languageCode: "en-US")
        XCTAssertEqual(controllerA.speakingID, "translation")

        controllerB.toggle(text: "Second panel", id: "translation", languageCode: "en-US")
        XCTAssertNil(controllerA.speakingID, "另一窗口起播时应先停掉前一个朗读控制器")
        XCTAssertEqual(stubA.stopCount, 1)
        XCTAssertEqual(controllerB.speakingID, "translation")
    }

    func testCustomActionSpeakableOutputLanguageCodeAllowsAutoDetection() {
        let custom = CustomActionConfig(name: "润色", prompt: "Polish the text")
        let phase = TranslationSession.Phase(
            original: "Hello world",
            action: .custom(custom),
            targetLanguage: .simplifiedChinese,
            content: .done,
            translation: "Polished English output."
        )
        XCTAssertNil(phase.speakableOutputLanguageCode, "自定义动作不绑定目标语言，朗读应自动检测输出语种")
    }
}

@MainActor
private final class StubSpeechSynthesizer: SpeechSynthesizing {
    weak var delegate: (any AVSpeechSynthesizerDelegate)?
    private let delaysIsSpeaking: Bool
    private(set) var isSpeaking = false
    private(set) var lastUtterance: AVSpeechUtterance?
    private(set) var speakCount = 0
    private(set) var stopCount = 0

    init(delaysIsSpeaking: Bool = false) {
        self.delaysIsSpeaking = delaysIsSpeaking
    }

    func speak(_ utterance: AVSpeechUtterance) {
        lastUtterance = utterance
        isSpeaking = !delaysIsSpeaking
        speakCount += 1
    }

    @discardableResult
    func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool {
        let wasSpeaking = isSpeaking
        stopCount += 1
        isSpeaking = false
        lastUtterance = nil
        return wasSpeaking
    }

    func finishCurrentUtterance() {
        guard let utterance = lastUtterance else { return }
        lastUtterance = nil
        isSpeaking = false
        let dummy = AVSpeechSynthesizer()
        autoreleasepool {
            delegate?.speechSynthesizer?(dummy, didFinish: utterance)
        }
    }
}
