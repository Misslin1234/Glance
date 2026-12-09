import Foundation
import Observation

enum SourceLanguageIntent: Equatable {
    case inherit
    case automatic
    case corrected(SourceLanguage)
}

protocol TranslationPort: Sendable {
    var requiresConfiguredAPIKey: Bool { get }
    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream
    func stream(
        text: String,
        action: HintAction,
        settings: LLMSettings,
        dictionaryEntry: LocalDictionary.Entry?,
        selectionContext: String?
    ) throws -> LLMStream
    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream
}

extension TranslationPort {
    var requiresConfiguredAPIKey: Bool { false }

    func isServiceConfigured(_ settings: LLMSettings) -> Bool {
        requiresConfiguredAPIKey ? settings.hasUsableService : true
    }

    func stream(
        text: String,
        action: HintAction,
        settings: LLMSettings,
        dictionaryEntry: LocalDictionary.Entry?,
        selectionContext: String?
    ) throws -> LLMStream {
        try stream(text: text, action: action, settings: settings)
    }
}

@MainActor
@Observable
final class TranslationSession {
    enum Origin: Equatable {
        case capturedText
        case input
        case screenshot
    }

    nonisolated static let maxCharacters = 30_000
    nonisolated static let screenshotRecognitionFailedMessage = "本地识字失败，未发送翻译；可重试或切换为「模型看图」"
    nonisolated static let screenshotEmptyTextMessage = "未识别到截图中的文字，未发送翻译；可重试或切换为「模型看图」"
    static let standardDeltaFlushInterval = StreamExecution.standardDeltaFlushInterval
    static let standardStallTimeout = StreamExecution.standardStallTimeout

    struct Phase: Equatable {
        enum Content: Equatable {
            case detectingLanguage, streaming, done, cancelled
            case failed(String)
            case tooLong, languageUnrecognized
        }

        var original: String
        var resultID: UUID = UUID()
        var image: CapturedImage? = nil
        var action: HintAction
        var targetLanguage: TargetLanguage
        var engineSource: TranslationEngineSource = .cloudProvider(id: nil, name: "默认")
        var sourceLanguage: SourceLanguage? = nil
        var detectedLanguage: DetectedLanguage? = nil
        var automaticallySelectTargetLanguage = false
        var origin: Origin = .capturedText
        var screenshotMode: ScreenshotTranslationMode = .localRecognition
        var recognizedCharacterCount: Int? = nil
        var content: Content
        var translation: String
        var glossary: [GlossaryEntry] = []
        var isThinking = false
        var dictionaryEntry: LocalDictionary.Entry? = nil
        var selectionContext: String? = nil
        var failureOffersSettings = false

        nonisolated init(
            original: String, resultID: UUID = UUID(), image: CapturedImage? = nil,
            action: HintAction, targetLanguage: TargetLanguage,
            engineSource: TranslationEngineSource? = nil,
            providerProfileID: UUID? = nil, providerProfileName: String = "默认",
            sourceLanguage: SourceLanguage? = nil, detectedLanguage: DetectedLanguage? = nil,
            automaticallySelectTargetLanguage: Bool = false, origin: Origin = .capturedText,
            screenshotMode: ScreenshotTranslationMode = .localRecognition,
            recognizedCharacterCount: Int? = nil, content: Content, translation: String,
            glossary: [GlossaryEntry] = [], isThinking: Bool = false,
            dictionaryEntry: LocalDictionary.Entry? = nil, selectionContext: String? = nil,
            isPureLocalDictionaryResult: Bool = false, failureOffersSettings: Bool = false
        ) {
            self.original = original
            self.resultID = resultID
            self.image = image
            self.action = action
            self.targetLanguage = targetLanguage
            self.engineSource = engineSource ?? (
                isPureLocalDictionaryResult ? .localDictionary : .cloudProvider(id: providerProfileID, name: providerProfileName)
            )
            self.sourceLanguage = sourceLanguage
            self.detectedLanguage = detectedLanguage
            self.automaticallySelectTargetLanguage = automaticallySelectTargetLanguage
            self.origin = origin
            self.screenshotMode = screenshotMode
            self.recognizedCharacterCount = recognizedCharacterCount
            self.content = content
            self.translation = translation
            self.glossary = glossary
            self.isThinking = isThinking
            self.dictionaryEntry = dictionaryEntry
            self.selectionContext = selectionContext
            self.failureOffersSettings = failureOffersSettings
        }

        nonisolated var providerProfileID: UUID? { engineSource.providerProfileID }
        nonisolated var providerProfileName: String { engineSource.displayName }
        nonisolated var isPureLocalDictionaryResult: Bool { engineSource == .localDictionary }
        var isScreenshot: Bool { origin == .screenshot || image != nil }
        nonisolated var hasDictionaryResult: Bool { isPureLocalDictionaryResult || dictionaryEntry != nil }

        nonisolated var copyableText: String {
            guard let entry = dictionaryEntry else { return translation }
            let summary = entry.formattedSummary
            if isPureLocalDictionaryResult { return summary.isEmpty ? translation : summary }
            if translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return summary }
            return summary.isEmpty ? translation : "\(summary)\n\n\(translation)"
        }

        nonisolated var speakableOutputText: String {
            !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? translation : copyableText
        }

        nonisolated var speakableOutputLanguageCode: String? {
            if translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, dictionaryEntry != nil {
                return TargetLanguage.simplifiedChinese.speechLanguageCode
            }
            guard action.usesTargetLanguage else { return nil }
            return targetLanguage.speechLanguageCode
        }
    }

    private struct CachedScreenshotRecognition {
        let image: CapturedImage
        let text: String?
        let detectedLanguage: DetectedLanguage?
        let level: ScreenshotTextRecognizer.RecognitionLevel
    }

    private(set) var phase: Phase?
    private(set) var firstTokenLatency = FirstTokenLatency()
    var isStreaming: Bool { phase?.content == .streaming || phase?.content == .detectingLanguage }

    var currentSystemLanguagePair: SystemLanguagePair? {
        guard let phase, phase.action == .translate, !(phase.isScreenshot && phase.screenshotMode == .vision) else {
            return nil
        }
        return SystemLanguagePair.pair(
            sourceLanguage: phase.sourceLanguage, detectedLanguage: phase.detectedLanguage, target: phase.targetLanguage
        )
    }

    var currentSystemPairStatus: SystemTranslationPairStatus? {
        currentSystemLanguagePair.flatMap { engine.availabilityStore.status(for: $0) }
    }

    @ObservationIgnored let engine: TranslationEngine
    @ObservationIgnored private let execution: StreamExecution
    @ObservationIgnored private var cachedScreenshotRecognition: CachedScreenshotRecognition?
    @ObservationIgnored private var activeCacheKey: TranslationCacheKey?
    private let settingsForProvider: (UUID?) -> LLMSettings
    private let stallTimeout: TimeInterval
    private let recognizeImageText: @Sendable (CapturedImage, ScreenshotTextRecognizer.RecognitionLevel) async -> ScreenshotTextRecognition

    init(
        engine: TranslationEngine, settingsForProvider: @escaping (UUID?) -> LLMSettings,
        textRecognizer: (any ScreenshotTextRecognizing)? = nil,
        recognizeImageText: (@MainActor (CapturedImage) async -> ScreenshotTextRecognition)? = nil,
        deltaFlushInterval: TimeInterval? = nil,
        flushFirstDeltaImmediately: Bool? = nil,
        stallTimeout: TimeInterval = TranslationSession.standardStallTimeout,
        prepareTimeout: TimeInterval? = 60
    ) {
        self.engine = engine
        self.settingsForProvider = settingsForProvider
        self.execution = StreamExecution(
            deltaFlushInterval: deltaFlushInterval,
            flushFirstDeltaImmediately: flushFirstDeltaImmediately ?? (deltaFlushInterval == nil),
            stallTimeout: stallTimeout,
            prepareTimeout: prepareTimeout
        )
        self.stallTimeout = stallTimeout
        if let textRecognizer {
            self.recognizeImageText = { image, level in await textRecognizer.recognize(in: image, level: level) }
        } else if let recognizeImageText {
            self.recognizeImageText = { image, _ in await recognizeImageText(image) }
        } else {
            self.recognizeImageText = { image, level in await ScreenshotTextRecognizer.recognize(in: image, level: level) }
        }
    }

    convenience init(
        engine: TranslationEngine, settings: @escaping () -> LLMSettings,
        textRecognizer: (any ScreenshotTextRecognizing)? = nil,
        recognizeImageText: (@MainActor (CapturedImage) async -> ScreenshotTextRecognition)? = nil,
        deltaFlushInterval: TimeInterval? = nil,
        flushFirstDeltaImmediately: Bool? = nil,
        stallTimeout: TimeInterval = TranslationSession.standardStallTimeout
    ) {
        self.init(
            engine: engine, settingsForProvider: { _ in settings() },
            textRecognizer: textRecognizer, recognizeImageText: recognizeImageText,
            deltaFlushInterval: deltaFlushInterval,
            flushFirstDeltaImmediately: flushFirstDeltaImmediately,
            stallTimeout: stallTimeout
        )
    }

    convenience init(
        service: any TranslationPort, settings: @escaping () -> LLMSettings,
        dictionary: LocalDictionary = .shared, cache: SessionTranslationCache = SessionTranslationCache(),
        systemEngine: any SystemTranslationPort = SystemTranslationEngine.disabled,
        textRecognizer: (any ScreenshotTextRecognizing)? = nil,
        recognizeImageText: (@MainActor (CapturedImage) async -> ScreenshotTextRecognition)? = nil,
        deltaFlushInterval: TimeInterval? = nil,
        flushFirstDeltaImmediately: Bool? = nil,
        stallTimeout: TimeInterval = TranslationSession.standardStallTimeout
    ) {
        self.init(
            engine: TranslationEngine(cloud: service, dictionary: dictionary, systemEngine: systemEngine, cache: cache),
            settingsForProvider: { _ in settings() },
            textRecognizer: textRecognizer, recognizeImageText: recognizeImageText,
            deltaFlushInterval: deltaFlushInterval,
            flushFirstDeltaImmediately: flushFirstDeltaImmediately,
            stallTimeout: stallTimeout
        )
    }

    func translate(
        _ original: String, action: HintAction = .translate, intent: TargetIntent = .default,
        providerProfileID: UUID? = nil, sourceLanguage: SourceLanguage? = nil,
        origin: Origin = .capturedText, selectionContext: String? = nil,
        mode: TranslationExecutionMode = .standard
    ) {
        let requestStart = ContinuousClock.now
        let previous = TargetResolution.PreviousState(phase: phase)
        stop()
        let dispatchPlan = engine.prepareTextDispatch(
            original: original, action: action, intent: intent, previous: previous,
            snapshot: settingsForProvider(providerProfileID), sourceLanguage: sourceLanguage,
            origin: origin, selectionContext: selectionContext, mode: mode,
            requestStart: requestStart, session: self
        )
        apply(dispatchPlan, requestStart: requestStart)
    }

    func translate(
        image: CapturedImage, intent: TargetIntent = .default, providerProfileID: UUID? = nil,
        sourceLanguage: SourceLanguage? = nil, screenshotMode: ScreenshotTranslationMode? = nil,
        mode executionMode: TranslationExecutionMode = .standard
    ) {
        let requestStart = ContinuousClock.now
        let previous = TargetResolution.PreviousState(phase: phase)
        if let previousImage = phase?.image, !previousImage.sharesPixels(with: image) {
            previousImage.releasePixels()
        }
        if let cached = cachedScreenshotRecognition, !cached.image.sharesPixels(with: image) {
            cached.image.releasePixels()
            cachedScreenshotRecognition = nil
        }
        clearRequest()

        let snapshot = settingsForProvider(providerProfileID)
        let mode = screenshotMode ?? snapshot.screenshotTranslationMode
        let cached = cachedScreenshotRecognition.flatMap { $0.image.sharesPixels(with: image) ? $0 : nil }
        let plan = TargetResolution.resolveScreenshot(
            intent: intent, previous: previous, snapshot: snapshot,
            sourceLanguage: sourceLanguage, cachedLanguage: cached?.detectedLanguage
        )

        switch mode {
        case .localRecognition:
            if let cached, let recognizedText = cached.text, cached.level == .accurate {
                let dispatchPlan = engine.preparePreparedScreenshotDispatch(
                    image: image, mode: .localRecognition, plan: plan, recognizedText: recognizedText,
                    executionMode: executionMode, requestStart: requestStart, session: self
                )
                apply(dispatchPlan, requestStart: requestStart)
                return
            }
        case .vision:
            if !engine.cloud.isServiceConfigured(plan.settings) {
                var nextPhase = plan.makeScreenshotPhase(image: image, mode: .vision, content: .detectingLanguage)
                TranslationEngine.applyUnconfiguredLocalDictionaryOutcome(
                    to: &nextPhase, dictionaryHit: nil, missReason: .unsupportedInput
                )
                phase = nextPhase
                return
            }
            if !plan.usesAutomatic || sourceLanguage != nil || cached != nil {
                let dispatchPlan = engine.preparePreparedScreenshotDispatch(
                    image: image, mode: .vision, plan: plan, recognizedText: nil,
                    executionMode: executionMode, requestStart: requestStart, session: self
                )
                apply(dispatchPlan, requestStart: requestStart)
                return
            }
        }

        let recognitionLevel: ScreenshotTextRecognizer.RecognitionLevel = mode == .vision ? .fast : .accurate
        phase = plan.makeScreenshotPhase(image: image, mode: mode, content: .detectingLanguage)
        let recognizeImageText = recognizeImageText
        let engine = engine
        let apiKey = plan.settings.apiKey
        execution.startOffMain(prepare: { [weak self] in
            let recognitionStart = ContinuousClock.now
            let recognition = await recognizeImageText(image, recognitionLevel)
            TranslationTiming.record(stage: .localRecognition, elapsed: ContinuousClock.now - recognitionStart)
            return try await TranslationEngine.prepareRecognizedScreenshot(
                recognition, level: recognitionLevel, image: image, mode: mode, basePlan: plan,
                executionMode: executionMode, systemEngine: engine.systemEngine, cache: engine.cache,
                cloud: engine.cloud, dictionary: engine.dictionary, requestStart: requestStart, session: self
            )
        }, receive: { [weak self] in self?.receive($0, apiKey: apiKey) })
    }

    @discardableResult
    func setScreenshotMode(_ mode: ScreenshotTranslationMode) -> Bool {
        guard let phase, phase.origin == .screenshot, phase.screenshotMode != mode else { return false }
        resend(screenshotMode: mode)
        return true
    }

    func refineWithCloudLLM() {
        guard phase != nil else { return }
        resend(mode: .refineWithCloudLLM)
    }

    func explainDictionaryInContext() {
        guard phase?.dictionaryEntry != nil else { return }
        resend(mode: .contextualDictionaryExplain())
    }

    func resend(
        intent: TargetIntent = .inherit, action: HintAction? = nil, providerProfileID: UUID? = nil,
        sourceIntent: SourceLanguageIntent = .inherit, screenshotMode: ScreenshotTranslationMode? = nil,
        mode: TranslationExecutionMode? = nil
    ) {
        guard let phase,
              let plan = TargetResolution.prepareResend(
                  from: phase, intent: intent, action: action, providerProfileID: providerProfileID,
                  sourceIntent: sourceIntent, screenshotMode: screenshotMode
              ) else { return }
        let isExplicitResend = intent == .inherit && action == nil && providerProfileID == nil
            && sourceIntent == .inherit && screenshotMode == nil
        let wasContextualDictionary = phase.dictionaryEntry != nil
            && phase.engineSource != .localDictionary
            && phase.action == .translate
        let effectiveMode: TranslationExecutionMode = {
            if let mode { return mode }
            if providerProfileID != nil {
                return (phase.engineSource == .localDictionary || wasContextualDictionary)
                    ? .contextualDictionaryExplain() : .refineWithCloudLLM
            }
            if isExplicitResend {
                if phase.engineSource == .localDictionary { return .standard }
                if wasContextualDictionary { return .contextualDictionaryExplain(bypassCache: true) }
                if case .cloudProvider = phase.engineSource, plan.action == .translate, !phase.failureOffersSettings {
                    return .refineWithCloudLLM
                }
                return .bypassCache
            }
            return .standard
        }()

        if let image = phase.image {
            translate(
                image: image, intent: plan.intent, providerProfileID: plan.providerProfileID,
                sourceLanguage: plan.sourceLanguage, screenshotMode: plan.screenshotMode,
                mode: effectiveMode
            )
        } else {
            translate(
                phase.original, action: plan.action, intent: plan.intent,
                providerProfileID: plan.providerProfileID, sourceLanguage: plan.sourceLanguage,
                origin: phase.origin, selectionContext: phase.selectionContext,
                mode: effectiveMode
            )
        }
    }

    func cancel() {
        guard isStreaming else { return }
        execution.stop()
    }

    func stop() {
        phase?.image?.releasePixels()
        cachedScreenshotRecognition?.image.releasePixels()
        cachedScreenshotRecognition = nil
        clearRequest()
    }

    private func apply(_ dispatchPlan: TranslationEngine.TextDispatchPlan, requestStart: ContinuousClock.Instant) {
        switch dispatchPlan {
        case .immediate(let nextPhase, let timingStage):
            phase = nextPhase
            if let timingStage {
                TranslationTiming.record(stage: timingStage, elapsed: ContinuousClock.now - requestStart)
            }
        case .offMain(let initialPhase, let apiKey, let startsFirstTokenLatency, let cacheKey, let onCancel, let prepare):
            phase = initialPhase
            activeCacheKey = cacheKey
            if startsFirstTokenLatency { firstTokenLatency.start() }
            execution.startOffMain(
                onCancel: onCancel,
                prepare: prepare,
                receive: { [weak self] in self?.receive($0, apiKey: apiKey) }
            )
        }
    }

    private func clearRequest() {
        execution.discard()
        activeCacheKey = nil
        phase = nil
        firstTokenLatency = FirstTokenLatency()
    }

    func recordUnavailableScreenshotRecognition(
        image: CapturedImage, level: ScreenshotTextRecognizer.RecognitionLevel, content: Phase.Content
    ) {
        cachedScreenshotRecognition = CachedScreenshotRecognition(image: image, text: nil, detectedLanguage: nil, level: level)
        phase?.content = content
    }

    func recordRecognizedScreenshot(
        image: CapturedImage, text: String, detectedLanguage: DetectedLanguage?,
        resolvedDetectedLanguage: DetectedLanguage?, targetLanguage: TargetLanguage,
        characterCount: Int?, level: ScreenshotTextRecognizer.RecognitionLevel
    ) {
        cachedScreenshotRecognition = CachedScreenshotRecognition(
            image: image, text: text, detectedLanguage: detectedLanguage, level: level
        )
        if let characterCount { phase?.recognizedCharacterCount = characterCount }
        phase?.detectedLanguage = resolvedDetectedLanguage
        phase?.targetLanguage = targetLanguage
    }

    func applyTerminalContent(_ content: Phase.Content) { phase?.content = content }

    func applyDictionaryAndContent(_ entry: LocalDictionary.Entry?, content: Phase.Content) {
        phase?.dictionaryEntry = entry
        phase?.content = content
    }

    func applyPureLocalDictionary(_ entry: LocalDictionary.Entry, requestStart: ContinuousClock.Instant) {
        guard var nextPhase = phase else { return }
        TranslationEngine.applyPureLocalDictionaryOutcome(to: &nextPhase, entry: entry)
        phase = nextPhase
        TranslationTiming.record(stage: .localDictionary, elapsed: ContinuousClock.now - requestStart)
    }

    func applyCachedTranslation(_ cached: CachedTranslation, requestStart: ContinuousClock.Instant) {
        guard var nextPhase = phase else { return }
        nextPhase.apply(cached)
        phase = nextPhase
        TranslationTiming.record(stage: .cacheHit, elapsed: ContinuousClock.now - requestStart)
    }

    func applyUnconfiguredOutcome(
        dictionaryHit: LocalDictionary.Entry?, missReason: LocalDictionary.UnconfiguredMissReason,
        requestStart: ContinuousClock.Instant
    ) {
        guard var nextPhase = phase else { return }
        TranslationEngine.applyUnconfiguredLocalDictionaryOutcome(
            to: &nextPhase, dictionaryHit: dictionaryHit, missReason: missReason
        )
        if nextPhase.isPureLocalDictionaryResult {
            TranslationTiming.record(stage: .localDictionary, elapsed: ContinuousClock.now - requestStart)
        }
        phase = nextPhase
    }

    func applySystemTranslationFailure(_ error: Error, apiKey: String) {
        phase?.engineSource = .systemTranslation
        applyFailure(error, apiKey: apiKey)
    }

    func applyFailure(_ error: Error, apiKey: String) {
        phase?.isThinking = false
        if let code = (error as? LLMError)?.code, code == .missingAPIKey || code == .missingModel {
            phase?.failureOffersSettings = true
        }
        phase?.content = .failed(LLMError.redactingAPIKey(apiKey, in: Self.message(for: error)))
    }

    func completeSystemTranslation(
        text: String, cacheKey: TranslationCacheKey?, cache: SessionTranslationCache,
        requestStart: ContinuousClock.Instant
    ) {
        guard var nextPhase = phase else { return }
        nextPhase.engineSource = .systemTranslation
        nextPhase.dictionaryEntry = nil
        nextPhase.isThinking = false
        nextPhase.failureOffersSettings = false
        nextPhase.translation = text
        nextPhase.content = .done
        phase = nextPhase
        if let cacheKey { cache.store(CachedTranslation(phase: nextPhase), for: cacheKey) }
        TranslationTiming.record(stage: .systemTranslation, elapsed: ContinuousClock.now - requestStart)
    }

    func prepareForCloudStream(
        settings: LLMSettings, dictionaryEntry: LocalDictionary.Entry?, cacheKey: TranslationCacheKey?
    ) {
        phase?.engineSource = .cloudProvider(id: settings.providerProfileID, name: settings.providerProfileName)
        phase?.dictionaryEntry = dictionaryEntry
        phase?.failureOffersSettings = false
        phase?.content = .streaming
        activeCacheKey = cacheKey
        firstTokenLatency.start()
    }

    private func receive(_ event: StreamExecution.Event, apiKey: String) {
        if case .thinking = event {
            if phase?.content == .streaming, phase?.translation.isEmpty == true { phase?.isThinking = true }
            return
        }
        phase?.isThinking = false
        switch event {
        case .thinking: break
        case .firstNonemptyDelta(let instant):
            firstTokenLatency.recordDelta(at: instant)
            if let startedAt = firstTokenLatency.startedAt {
                TranslationTiming.record(stage: .cloudFirstToken, elapsed: startedAt.duration(to: instant))
            }
        case .text(let text):
            phase?.translation = text
        case .ended(let end):
            let cacheKey = activeCacheKey
            activeCacheKey = nil
            switch end {
            case .completed:
                if (phase?.translation ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    phase?.content = .failed(Self.emptyMessage)
                } else {
                    phase?.content = .done
                    if let cacheKey, let completedPhase = phase {
                        engine.cache.store(CachedTranslation(phase: completedPhase), for: cacheKey)
                    }
                }
            case .stopped, .cancelled:
                phase?.content = .cancelled
            case .stalled:
                phase?.content = .failed("翻译服务未响应（\(Int(stallTimeout.rounded())) 秒无新内容），请重试")
            case .failed(let error):
                applyFailure(error, apiKey: apiKey)
            }
        }
    }

    private static let emptyMessage = LLMError(.emptyTranslation).description(outputNoun: "译文")

    private static func message(for error: Error) -> String {
        (error as? LLMError)?.errorDescription ?? error.localizedDescription
    }
}
