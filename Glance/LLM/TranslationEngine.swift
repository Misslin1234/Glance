import Foundation

@MainActor
final class TranslationEngine: TranslationSpeculating {
    enum TextDispatchPlan {
        case immediate(phase: TranslationSession.Phase, timingStage: TranslationTimingStage?)
        case offMain(
            initialPhase: TranslationSession.Phase, apiKey: String,
            startsFirstTokenLatency: Bool, activeCacheKey: TranslationCacheKey?,
            onCancel: (() -> Void)? = nil,
            prepare: @Sendable () async throws -> StreamExecution.Preparation
        )
    }

    struct RouteInput: Sendable {
        let original: String
        let action: HintAction
        let plan: TargetResolution.Plan
        let dictionaryHit: LocalDictionary.Entry?
        let selectionContext: String?
        let mode: TranslationExecutionMode
        let isVisionMode: Bool
    }

    private struct SystemRunRequest: Sendable {
        let input: RouteInput
        let pair: SystemLanguagePair
        let systemCacheKey: TranslationCacheKey
        let inFlightTask: Task<SystemTranslationResult, Error>?
        let systemEngine: any SystemTranslationPort
        let cloud: any TranslationPort
        let cache: SessionTranslationCache
        let requestStart: ContinuousClock.Instant
    }

    let cloud: any TranslationPort
    let dictionary: LocalDictionary
    let systemEngine: any SystemTranslationPort
    let availabilityStore: SystemTranslationAvailabilityStore
    let cache: SessionTranslationCache
    private let speculation: SpeculativePrefetchStore

    init(
        cloud: any TranslationPort, dictionary: LocalDictionary = .shared,
        systemEngine: any SystemTranslationPort = SystemTranslationEngine.disabled,
        availabilityStore: SystemTranslationAvailabilityStore? = nil,
        cache: SessionTranslationCache = SessionTranslationCache()
    ) {
        self.cloud = cloud
        self.dictionary = dictionary
        self.systemEngine = systemEngine
        self.availabilityStore = availabilityStore ?? SystemTranslationAvailabilityStore(port: systemEngine)
        self.cache = cache
        self.speculation = SpeculativePrefetchStore(dictionary: dictionary, systemEngine: systemEngine, cache: cache)
    }

    func beginSpeculation(for captured: CapturedText, settings: LLMSettings) { speculation.begin(for: captured, settings: settings) }
    func cancelSpeculation() { speculation.cancel() }
    func awaitSpeculationSettled() async { await speculation.awaitSettled() }

    nonisolated static func resolveTextRoute(
        _ input: RouteInput, systemEngine: any SystemTranslationPort,
        cache: SessionTranslationCache, isCloudConfigured: Bool
    ) -> TranslationRoute {
        if input.isVisionMode || input.mode == .cloudProviderTest {
            return .cloudLLM(cacheKey: nil)
        }
        if input.mode == .standard,
           input.action == .translate,
           input.plan.targetLanguage == .simplifiedChinese,
           let entry = input.dictionaryHit {
            return .localDictionary(entry)
        }

        let isStreamable = input.plan.content(characterCount: input.original.count) == .streaming
        let trimmedText = input.original.trimmingCharacters(in: .whitespacesAndNewlines)
        var precomputedGlossary: [GlossaryEntry]?

        if input.plan.settings.prefersLocalSystemTranslation,
           input.mode == .standard || input.mode == .bypassCache,
           input.action == .translate, isStreamable {
            let matched = GlossarySelection.matchedEntries(
                from: input.plan.settings.glossary, targetLanguage: input.plan.targetLanguage, in: trimmedText
            )
            precomputedGlossary = matched
            if matched.isEmpty,
               let pair = SystemLanguagePair.pair(
                   sourceLanguage: input.plan.sourceLanguage,
                   detectedLanguage: input.plan.detectedLanguage,
                   target: input.plan.targetLanguage
               ),
               systemEngine.cachedStatus(for: pair) == .installed {
                let key = systemCacheKey(
                    text: trimmedText, sourceLanguage: input.plan.sourceLanguage,
                    targetLanguage: input.plan.targetLanguage, pair: pair,
                    glossary: input.plan.settings.glossary, precomputedMatchedGlossary: matched
                )
                if input.mode.readsCache, let cached = cache.lookup(key) {
                    return .memoryCache(cached)
                }
                return .systemTranslation(pair: pair, cacheKey: key)
            }
        }

        var resolvedCloudKey: TranslationCacheKey?
        if isCloudConfigured, isStreamable {
            let attached = shouldAttachDictionaryToCloud(action: input.action, mode: input.mode) ? input.dictionaryHit : nil
            resolvedCloudKey = cloudCacheKey(
                text: trimmedText, action: input.action, settings: input.plan.settings,
                hasDictionaryEntry: attached != nil, selectionContext: input.selectionContext,
                executionMode: input.mode, precomputedMatchedGlossary: attached == nil ? precomputedGlossary : nil
            )
            if input.mode.readsCache, let key = resolvedCloudKey, let cached = cache.lookup(key) {
                return .memoryCache(cached)
            }
        }
        return .cloudLLM(cacheKey: resolvedCloudKey)
    }

    func prepareTextDispatch(
        original: String, action: HintAction, intent: TargetIntent,
        previous: TargetResolution.PreviousState?, snapshot: LLMSettings,
        sourceLanguage: SourceLanguage?, origin: TranslationSession.Origin,
        selectionContext: String?, mode: TranslationExecutionMode,
        requestStart: ContinuousClock.Instant, session: TranslationSession?
    ) -> TextDispatchPlan {
        let initialPlan = TargetResolution.resolveText(
            original, action: action, intent: intent,
            previous: previous, snapshot: snapshot, sourceLanguage: sourceLanguage
        )
        let (plan, dictionaryHit) = Self.resolvePlanAndDictionary(
            text: original, action: action, plan: initialPlan, dictionary: dictionary,
            preservesExistingEnglishDetection: false
        )
        let effectiveSelectionContext = snapshot.includeSelectionContext ? selectionContext : nil
        var nextPhase = plan.makeTextPhase(original: original, action: action, origin: origin)
        nextPhase.selectionContext = effectiveSelectionContext
        guard nextPhase.content != .tooLong else {
            speculation.cancel()
            return .immediate(phase: nextPhase, timingStage: nil)
        }
        let input = RouteInput(
            original: original, action: action, plan: plan, dictionaryHit: dictionaryHit,
            selectionContext: effectiveSelectionContext, mode: mode, isVisionMode: false
        )
        return dispatchRoutedText(
            input: input, initialPhase: nextPhase, usesSpeculation: true,
            requestStart: requestStart, session: session
        )
    }

    func preparePreparedScreenshotDispatch(
        image: CapturedImage, mode: ScreenshotTranslationMode, plan: TargetResolution.Plan,
        recognizedText: String?, executionMode: TranslationExecutionMode,
        requestStart: ContinuousClock.Instant, session: TranslationSession?
    ) -> TextDispatchPlan {
        let characterCount = recognizedText?.count
        let (resolvedPlan, dictionaryHit) = Self.resolvePlanAndDictionary(
            text: mode == .localRecognition ? recognizedText : nil,
            action: .translate, plan: plan, dictionary: dictionary
        )
        let content = resolvedPlan.content(characterCount: characterCount)
        let nextPhase = resolvedPlan.makeScreenshotPhase(
            image: image, mode: mode, recognizedCharacterCount: characterCount, content: content
        )
        guard content != .tooLong else { return .immediate(phase: nextPhase, timingStage: nil) }
        let input = RouteInput(
            original: recognizedText ?? "", action: .translate, plan: resolvedPlan, dictionaryHit: dictionaryHit,
            selectionContext: nil, mode: executionMode, isVisionMode: mode == .vision
        )
        return dispatchRoutedText(
            input: input, initialPhase: nextPhase, usesSpeculation: false,
            visionImage: mode == .vision ? image : nil,
            requestStart: requestStart, session: session
        )
    }

    private func dispatchRoutedText(
        input: RouteInput, initialPhase: TranslationSession.Phase, usesSpeculation: Bool,
        visionImage: CapturedImage? = nil,
        requestStart: ContinuousClock.Instant, session: TranslationSession?
    ) -> TextDispatchPlan {
        var nextPhase = initialPhase
        let route = Self.resolveTextRoute(
            input, systemEngine: systemEngine, cache: cache,
            isCloudConfigured: cloud.isServiceConfigured(input.plan.settings)
        )
        switch route {
        case .localDictionary(let entry):
            if usesSpeculation { speculation.cancel() }
            Self.applyPureLocalDictionaryOutcome(to: &nextPhase, entry: entry)
            return .immediate(phase: nextPhase, timingStage: .localDictionary)

        case .memoryCache(let cached):
            if usesSpeculation { speculation.cancel() }
            nextPhase.apply(cached)
            return .immediate(phase: nextPhase, timingStage: .cacheHit)

        case .systemTranslation(let pair, let systemKey):
            nextPhase.engineSource = .systemTranslation
            nextPhase.dictionaryEntry = nil
            nextPhase.failureOffersSettings = false
            let trimmed = input.original.trimmingCharacters(in: .whitespacesAndNewlines)
            let hit: SpeculativePrefetchStore.SystemHit? = usesSpeculation && input.mode.readsCache
                ? speculation.takeSystem(normalizedText: trimmed, pair: pair)
                : nil
            if usesSpeculation && !input.mode.readsCache { speculation.cancel() }

            if case .completed(let result) = hit,
               !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                nextPhase.translation = result.text
                nextPhase.content = .done
                if input.mode.writesCache { cache.store(CachedTranslation(phase: nextPhase), for: systemKey) }
                return .immediate(phase: nextPhase, timingStage: .systemTranslation)
            }

            let inFlightTask: Task<SystemTranslationResult, Error>? = if case .inFlight(let task) = hit { task } else { nil }
            let request = SystemRunRequest(
                input: input, pair: pair, systemCacheKey: systemKey, inFlightTask: inFlightTask,
                systemEngine: systemEngine, cloud: cloud, cache: cache, requestStart: requestStart
            )
            return .offMain(
                initialPhase: nextPhase,
                apiKey: input.plan.settings.apiKey,
                startsFirstTokenLatency: false,
                activeCacheKey: nil,
                onCancel: inFlightTask.map { task in { task.cancel() } },
                prepare: { [weak session] in
                    try await Self.executeSystemTranslation(request, session: session, beforeCommit: nil)
                }
            )

        case .cloudLLM(let precomputedCacheKey):
            if usesSpeculation { speculation.cancel() }
            guard cloud.isServiceConfigured(input.plan.settings) else {
                let missReason: LocalDictionary.UnconfiguredMissReason = input.isVisionMode
                    ? .unsupportedInput
                    : Self.unconfiguredMissReason(
                        for: input.original, action: input.action,
                        sourceLanguage: input.plan.sourceLanguage, detectedLanguage: input.plan.detectedLanguage
                    )
                Self.applyUnconfiguredLocalDictionaryOutcome(
                    to: &nextPhase, dictionaryHit: input.dictionaryHit, missReason: missReason
                )
                return .immediate(phase: nextPhase, timingStage: nextPhase.isPureLocalDictionaryResult ? .localDictionary : nil)
            }
            let attached = (!input.isVisionMode && Self.shouldAttachDictionaryToCloud(action: input.action, mode: input.mode))
                ? input.dictionaryHit : nil
            nextPhase.dictionaryEntry = attached
            guard nextPhase.content == .streaming else { return .immediate(phase: nextPhase, timingStage: nil) }
            let settings = input.plan.settings
            let cloud = self.cloud
            return .offMain(
                initialPhase: nextPhase,
                apiKey: settings.apiKey,
                startsFirstTokenLatency: true,
                activeCacheKey: input.mode.writesCache ? precomputedCacheKey : nil,
                prepare: {
                    .send(commit: {}, makeStream: {
                        if let visionImage {
                            return try cloud.stream(image: visionImage, settings: settings)
                        }
                        return try cloud.stream(
                            text: input.original, action: input.action, settings: settings,
                            dictionaryEntry: attached, selectionContext: input.selectionContext
                        )
                    })
                }
            )
        }
    }

    nonisolated static func prepareRecognizedScreenshot(
        _ recognition: ScreenshotTextRecognition, level: ScreenshotTextRecognizer.RecognitionLevel,
        image: CapturedImage, mode: ScreenshotTranslationMode, basePlan: TargetResolution.Plan,
        executionMode: TranslationExecutionMode, systemEngine: any SystemTranslationPort,
        cache: SessionTranslationCache, cloud: any TranslationPort, dictionary: LocalDictionary,
        requestStart: ContinuousClock.Instant, session: TranslationSession?
    ) async throws -> StreamExecution.Preparation {
        let recognizedPair: (text: String, detected: DetectedLanguage?)? = switch recognition {
        case .failed, .empty: nil
        case .recognized(let rawText, let rawDetected):
            rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : (rawText, rawDetected)
        }
        guard let (rawText, rawDetected) = recognizedPair else {
            let unavailableContent: TranslationSession.Phase.Content = switch (mode, recognition) {
            case (.localRecognition, .failed): .failed(TranslationSession.screenshotRecognitionFailedMessage)
            case (.localRecognition, _): .failed(TranslationSession.screenshotEmptyTextMessage)
            case (.vision, _): .languageUnrecognized
            }
            return .skip(commit: { [weak session] in
                session?.recordUnavailableScreenshotRecognition(image: image, level: level, content: unavailableContent)
            })
        }

        let initialPlan = basePlan.applying(recognizedLanguage: rawDetected)
        let characterCount = mode == .localRecognition ? rawText.count : nil
        let (resolvedPlan, dictionaryHit) = resolvePlanAndDictionary(
            text: mode == .localRecognition ? rawText : nil,
            action: .translate, plan: initialPlan, dictionary: dictionary
        )
        let nextContent = resolvedPlan.content(characterCount: characterCount)
        let applyRecognizedState: @MainActor (TranslationSession) -> Void = { target in
            target.recordRecognizedScreenshot(
                image: image, text: rawText, detectedLanguage: rawDetected,
                resolvedDetectedLanguage: resolvedPlan.detectedLanguage,
                targetLanguage: resolvedPlan.targetLanguage, characterCount: characterCount, level: level
            )
        }
        func commitWithRecognized(_ apply: @escaping @MainActor (TranslationSession) -> Void) -> @MainActor () -> Void {
            { [weak session] in
                guard let session else { return }
                applyRecognizedState(session)
                apply(session)
            }
        }

        if nextContent == .tooLong {
            return .skip(commit: commitWithRecognized { $0.applyTerminalContent(.tooLong) })
        }

        let input = RouteInput(
            original: rawText, action: .translate, plan: resolvedPlan, dictionaryHit: dictionaryHit,
            selectionContext: nil, mode: executionMode, isVisionMode: mode == .vision
        )
        switch resolveTextRoute(
            input, systemEngine: systemEngine, cache: cache,
            isCloudConfigured: cloud.isServiceConfigured(resolvedPlan.settings)
        ) {
        case .localDictionary(let entry):
            return .skip(commit: commitWithRecognized { $0.applyPureLocalDictionary(entry, requestStart: requestStart) })
        case .memoryCache(let cached):
            return .skip(commit: commitWithRecognized { $0.applyCachedTranslation(cached, requestStart: requestStart) })
        case .systemTranslation(let pair, let systemKey):
            let request = SystemRunRequest(
                input: input, pair: pair, systemCacheKey: systemKey, inFlightTask: nil,
                systemEngine: systemEngine, cloud: cloud, cache: cache, requestStart: requestStart
            )
            return try await executeSystemTranslation(request, session: session, beforeCommit: applyRecognizedState)
        case .cloudLLM(let precomputedCacheKey):
            let allowDictionary = mode == .localRecognition
            let settings = resolvedPlan.settings
            return prepareCloudStream(
                input: input,
                unconfiguredDictionaryHit: allowDictionary ? dictionaryHit : nil,
                attachDictionary: allowDictionary,
                nextContent: nextContent,
                cacheKey: allowDictionary ? precomputedCacheKey : nil,
                cloud: cloud,
                requestStart: requestStart,
                makeStream: { attached in
                    switch mode {
                    case .localRecognition:
                        try cloud.stream(
                            text: rawText, action: .translate, settings: settings,
                            dictionaryEntry: attached, selectionContext: nil
                        )
                    case .vision:
                        try cloud.stream(image: image, settings: settings)
                    }
                },
                commit: commitWithRecognized
            )
        }
    }

    private nonisolated static func executeSystemTranslation(
        _ request: SystemRunRequest,
        session: TranslationSession?,
        beforeCommit: (@MainActor (TranslationSession) -> Void)?
    ) async throws -> StreamExecution.Preparation {
        func skip(_ apply: @escaping @MainActor (TranslationSession) -> Void) -> StreamExecution.Preparation {
            .skip(commit: { [weak session] in
                guard let session else { return }
                beforeCommit?(session)
                apply(session)
            })
        }
        do {
            let result: SystemTranslationResult = if let inFlightTask = request.inFlightTask {
                try await withTaskCancellationHandler {
                    try await inFlightTask.value
                } onCancel: {
                    inFlightTask.cancel()
                }
            } else {
                try await request.systemEngine.translate(request.input.original, pair: request.pair, protectMarkdownCode: true)
            }
            guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return skip { $0.applySystemTranslationFailure(LLMError(.emptyTranslation), apiKey: request.input.plan.settings.apiKey) }
            }
            let cacheKey = request.input.mode.writesCache ? request.systemCacheKey : nil
            return skip {
                $0.completeSystemTranslation(
                    text: result.text, cacheKey: cacheKey, cache: request.cache, requestStart: request.requestStart
                )
            }
        } catch SystemTranslationError.cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch SystemTranslationError.notInstalled, SystemTranslationError.unsupportedPairing {
            return fallbackToCloud(request, session: session, beforeCommit: beforeCommit)
        } catch {
            let apiKey = request.input.plan.settings.apiKey
            return skip { $0.applySystemTranslationFailure(error, apiKey: apiKey) }
        }
    }

    private nonisolated static func fallbackToCloud(
        _ request: SystemRunRequest,
        session: TranslationSession?,
        beforeCommit: (@MainActor (TranslationSession) -> Void)?
    ) -> StreamExecution.Preparation {
        func commit(_ apply: @escaping @MainActor (TranslationSession) -> Void) -> @MainActor () -> Void {
            { [weak session] in
                guard let session else { return }
                session.engine.availabilityStore.syncCachedStatus(for: request.pair)
                beforeCommit?(session)
                apply(session)
            }
        }
        let input = request.input
        let settings = input.plan.settings
        let cloudKey = request.cloud.isServiceConfigured(settings)
            ? cloudCacheKey(
                text: input.original, action: input.action, settings: settings,
                hasDictionaryEntry: false, selectionContext: nil, executionMode: input.mode,
                precomputedMatchedGlossary: []
            )
            : nil
        if input.mode.readsCache, let cloudKey, let cached = request.cache.lookup(cloudKey) {
            return .skip(commit: commit { $0.applyCachedTranslation(cached, requestStart: request.requestStart) })
        }
        return prepareCloudStream(
            input: input,
            unconfiguredDictionaryHit: input.dictionaryHit,
            attachDictionary: false,
            nextContent: .streaming,
            cacheKey: cloudKey,
            cloud: request.cloud,
            requestStart: request.requestStart,
            makeStream: { _ in
                try request.cloud.stream(
                    text: input.original, action: input.action, settings: settings,
                    dictionaryEntry: nil, selectionContext: nil
                )
            },
            commit: commit
        )
    }

    private nonisolated static func prepareCloudStream(
        input: RouteInput,
        unconfiguredDictionaryHit: LocalDictionary.Entry?,
        attachDictionary: Bool,
        nextContent: TranslationSession.Phase.Content,
        cacheKey: TranslationCacheKey?,
        cloud: any TranslationPort,
        requestStart: ContinuousClock.Instant,
        makeStream: @escaping @Sendable (LocalDictionary.Entry?) throws -> LLMStream,
        commit: (@escaping @MainActor (TranslationSession) -> Void) -> @MainActor () -> Void
    ) -> StreamExecution.Preparation {
        let settings = input.plan.settings
        guard cloud.isServiceConfigured(settings) else {
            let missReason: LocalDictionary.UnconfiguredMissReason = input.isVisionMode
                ? .unsupportedInput
                : unconfiguredMissReason(
                    for: input.original, action: input.action,
                    sourceLanguage: input.plan.sourceLanguage, detectedLanguage: input.plan.detectedLanguage
                )
            return .skip(commit: commit {
                $0.applyUnconfiguredOutcome(
                    dictionaryHit: unconfiguredDictionaryHit, missReason: missReason, requestStart: requestStart
                )
            })
        }
        let attached = (attachDictionary && shouldAttachDictionaryToCloud(action: input.action, mode: input.mode))
            ? input.dictionaryHit : nil
        guard nextContent == .streaming else {
            return .skip(commit: commit { $0.applyDictionaryAndContent(attached, content: nextContent) })
        }
        let keyToStore = input.mode.writesCache ? cacheKey : nil
        return .send(
            commit: commit { $0.prepareForCloudStream(settings: settings, dictionaryEntry: attached, cacheKey: keyToStore) },
            makeStream: { try makeStream(attached) }
        )
    }

    nonisolated static let englishDictionaryDetectedLanguage = DetectedLanguage(
        languageCode: SourceLanguage.english.rawValue, confidence: 1.0, isLowConfidence: false
    )

    nonisolated static func shouldAttachDictionaryToCloud(
        action: HintAction, mode: TranslationExecutionMode
    ) -> Bool {
        action == .explain || mode.isContextualDictionaryExplain
    }

    nonisolated static func systemCacheKey(
        text: String, sourceLanguage: SourceLanguage?, targetLanguage: TargetLanguage,
        pair: SystemLanguagePair, glossary: [GlossaryEntry],
        precomputedMatchedGlossary: [GlossaryEntry]? = nil
    ) -> TranslationCacheKey {
        TranslationCacheKey(
            text: text, action: .translate, sourceLanguage: sourceLanguage, targetLanguage: targetLanguage,
            engine: .systemTranslation(sourceCode: pair.sourceCode, targetCode: pair.targetCode),
            glossary: glossary, hasDictionaryEntry: false, selectionContext: nil,
            precomputedMatchedGlossary: precomputedMatchedGlossary
        )
    }

    nonisolated static func cloudCacheKey(
        text: String, action: HintAction, settings: LLMSettings,
        hasDictionaryEntry: Bool, selectionContext: String?, executionMode: TranslationExecutionMode,
        precomputedMatchedGlossary: [GlossaryEntry]? = nil
    ) -> TranslationCacheKey? {
        guard executionMode.readsCache || executionMode.writesCache else { return nil }
        return TranslationCacheKey(
            text: text, action: action, sourceLanguage: settings.sourceLanguage, targetLanguage: settings.targetLanguage,
            engine: .cloudProvider(
                profileID: settings.providerProfileID,
                baseURL: settings.trimmedBaseURL,
                model: settings.trimmedModel,
                apiProtocol: settings.apiProtocol
            ),
            glossary: settings.glossary, hasDictionaryEntry: hasDictionaryEntry,
            selectionContext: selectionContext, precomputedMatchedGlossary: precomputedMatchedGlossary
        )
    }

    nonisolated static func resolvePlanAndDictionary(
        text: String?, action: HintAction, plan: TargetResolution.Plan,
        dictionary: LocalDictionary, preservesExistingEnglishDetection: Bool = true
    ) -> (plan: TargetResolution.Plan, dictionaryHit: LocalDictionary.Entry?) {
        if case .custom = action { return (plan, nil) }
        if let sourceLanguage = plan.sourceLanguage, sourceLanguage != .english { return (plan, nil) }
        guard let text, text.count <= TranslationSession.maxCharacters,
              let dictionaryHit = dictionary.lookup(text) else {
            return (plan, nil)
        }
        let shouldApplyEnglish = action == .translate
            && (!preservesExistingEnglishDetection || plan.detectedLanguage?.languageCode != SourceLanguage.english.rawValue)
        let resolvedPlan = shouldApplyEnglish ? plan.applying(recognizedLanguage: englishDictionaryDetectedLanguage) : plan
        return (resolvedPlan, dictionaryHit)
    }

    nonisolated static func unconfiguredMissReason(
        for text: String, action: HintAction, sourceLanguage: SourceLanguage?, detectedLanguage: DetectedLanguage?
    ) -> LocalDictionary.UnconfiguredMissReason {
        if let sourceLanguage {
            guard sourceLanguage == .english else { return .unsupportedInput }
            return LocalDictionary.unconfiguredMissReason(for: text, action: action)
        }
        let detected = detectedLanguage ?? LocalLanguageDetector.detect(text)
        if let detected, detected.languageCode != SourceLanguage.english.rawValue, !detected.isLowConfidence {
            return .unsupportedInput
        }
        return LocalDictionary.unconfiguredMissReason(for: text, action: action)
    }

    nonisolated static func applyPureLocalDictionaryOutcome(
        to phase: inout TranslationSession.Phase, entry: LocalDictionary.Entry
    ) {
        phase.dictionaryEntry = entry
        phase.translation = ""
        phase.engineSource = .localDictionary
        phase.detectedLanguage = englishDictionaryDetectedLanguage
        phase.targetLanguage = .simplifiedChinese
        phase.failureOffersSettings = false
        phase.content = .done
    }

    nonisolated static func applyUnconfiguredLocalDictionaryOutcome(
        to phase: inout TranslationSession.Phase,
        dictionaryHit: LocalDictionary.Entry?,
        missReason: @autoclosure () -> LocalDictionary.UnconfiguredMissReason
    ) {
        if let entry = dictionaryHit {
            applyPureLocalDictionaryOutcome(to: &phase, entry: entry)
        } else {
            phase.failureOffersSettings = true
            phase.content = .failed(missReason().message)
        }
    }
}
