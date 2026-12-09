import AVFoundation
import NaturalLanguage
import Observation

@MainActor
protocol SpeechSynthesizing: AnyObject {
    var delegate: (any AVSpeechSynthesizerDelegate)? { get set }
    var isSpeaking: Bool { get }
    func speak(_ utterance: AVSpeechUtterance)
    @discardableResult
    func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool
}

@MainActor
private final class SystemSpeechSynthesizer: SpeechSynthesizing {
    private let base = AVSpeechSynthesizer()
    var delegate: (any AVSpeechSynthesizerDelegate)? {
        get { base.delegate }
        set { base.delegate = newValue }
    }
    var isSpeaking: Bool { base.isSpeaking }
    func speak(_ utterance: AVSpeechUtterance) { base.speak(utterance) }
    func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool { base.stopSpeaking(at: boundary) }
}

@MainActor
@Observable
final class PanelSpeechController: NSObject, AVSpeechSynthesizerDelegate {
    private static weak var activeController: PanelSpeechController?

    private let synthesizer: any SpeechSynthesizing
    private let coordinatesGlobally: Bool
    private var currentUtterance: AVSpeechUtterance?
    private var currentUtteranceID: ObjectIdentifier?
    private(set) var speakingID: String?

    init(synthesizer: (any SpeechSynthesizing)? = nil, coordinatesGlobally: Bool = true) {
        self.synthesizer = synthesizer ?? SystemSpeechSynthesizer()
        self.coordinatesGlobally = coordinatesGlobally
        super.init()
        self.synthesizer.delegate = self
    }

    isolated deinit {
        if coordinatesGlobally, Self.activeController === self {
            Self.activeController = nil
        }
        stop()
        synthesizer.delegate = nil
    }

    func toggle(text: String, id: String, languageCode: String? = nil) {
        if speakingID == id { stop(); return }
        if coordinatesGlobally, let other = Self.activeController, other !== self {
            other.stop()
        }
        stop()
        let plain = PanelMarkdown.spokenText(text)
        guard !plain.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: plain)
        let code = languageCode ?? Self.detectedLanguageCode(for: plain)
        if let code { utterance.voice = AVSpeechSynthesisVoice(language: code) }
        currentUtterance = utterance
        currentUtteranceID = ObjectIdentifier(utterance)
        speakingID = id
        if coordinatesGlobally { Self.activeController = self }
        synthesizer.speak(utterance)
    }

    func stop() {
        let shouldStop = speakingID != nil || currentUtterance != nil || synthesizer.isSpeaking
        currentUtterance = nil
        currentUtteranceID = nil
        speakingID = nil
        if coordinatesGlobally, Self.activeController === self {
            Self.activeController = nil
        }
        if shouldStop {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        clearIfCurrentUtterance(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        clearIfCurrentUtterance(ObjectIdentifier(utterance))
    }

    nonisolated private func clearIfCurrentUtterance(_ utteranceID: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, self.currentUtteranceID == utteranceID else { return }
            self.currentUtterance = nil
            self.currentUtteranceID = nil
            self.speakingID = nil
            if self.coordinatesGlobally, Self.activeController === self {
                Self.activeController = nil
            }
        }
    }

    static func detectedLanguageCode(for text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage else { return nil }
        return SourceLanguage(rawValue: language.rawValue)?.speechLanguageCode ?? language.rawValue
    }
}
