import Foundation

enum TargetIntent: Equatable {
    case `default`
    case inherit
    case retry
    case target(TargetLanguage)
    case automatic
}

enum TargetResolution {
    struct PreviousState: Equatable {
        var action: HintAction = .translate
        var automaticallySelectTargetLanguage: Bool = false
        var targetLanguage: TargetLanguage
        var sourceLanguage: SourceLanguage? = nil
        var preservesUnsentSourceCorrection: Bool = false
    }

    struct Plan: Equatable, Sendable {
        let baseTargetLanguage: TargetLanguage
        let usesAutomatic: Bool
        let correctedLanguage: DetectedLanguage?
        private(set) var detectedLanguage: DetectedLanguage?
        private(set) var settings: LLMSettings

        var targetLanguage: TargetLanguage { settings.targetLanguage }
        var sourceLanguage: SourceLanguage? { settings.sourceLanguage }
        var isLanguageUnrecognized: Bool { usesAutomatic && detectedLanguage == nil }

        init(
            baseTargetLanguage: TargetLanguage,
            usesAutomatic: Bool,
            correctedLanguage: DetectedLanguage?,
            detectedLanguage: DetectedLanguage?,
            settings: LLMSettings
        ) {
            self.baseTargetLanguage = baseTargetLanguage
            self.usesAutomatic = usesAutomatic
            self.correctedLanguage = correctedLanguage
            let effectiveDetected = correctedLanguage ?? detectedLanguage
            self.detectedLanguage = effectiveDetected
            var resolvedSettings = settings
            resolvedSettings.targetLanguage = (usesAutomatic && effectiveDetected != nil)
                ? TargetResolution.automaticTarget(for: effectiveDetected!)
                : baseTargetLanguage
            self.settings = resolvedSettings
        }

        func applying(recognizedLanguage: DetectedLanguage?) -> Plan {
            Plan(
                baseTargetLanguage: baseTargetLanguage,
                usesAutomatic: usesAutomatic,
                correctedLanguage: correctedLanguage,
                detectedLanguage: recognizedLanguage,
                settings: settings
            )
        }

        func content(
            characterCount: Int? = nil,
            maxCharacters: Int = TranslationSession.maxCharacters
        ) -> TranslationSession.Phase.Content {
            if let characterCount, characterCount > maxCharacters { return .tooLong }
            return isLanguageUnrecognized ? .languageUnrecognized : .streaming
        }

        func makeTextPhase(
            original: String,
            action: HintAction,
            origin: TranslationSession.Origin,
            maxCharacters: Int = TranslationSession.maxCharacters
        ) -> TranslationSession.Phase {
            makePhase(
                original: original, image: nil, action: action, origin: origin,
                screenshotMode: .localRecognition, recognizedCharacterCount: nil,
                content: content(characterCount: original.count, maxCharacters: maxCharacters)
            )
        }

        func makeScreenshotPhase(
            image: CapturedImage,
            mode: ScreenshotTranslationMode,
            recognizedCharacterCount: Int? = nil,
            content: TranslationSession.Phase.Content
        ) -> TranslationSession.Phase {
            makePhase(
                original: "", image: image, action: .translate, origin: .screenshot,
                screenshotMode: mode, recognizedCharacterCount: recognizedCharacterCount,
                content: content
            )
        }

        private func makePhase(
            original: String,
            image: CapturedImage?,
            action: HintAction,
            origin: TranslationSession.Origin,
            screenshotMode: ScreenshotTranslationMode,
            recognizedCharacterCount: Int?,
            content: TranslationSession.Phase.Content
        ) -> TranslationSession.Phase {
            TranslationSession.Phase(
                original: original,
                image: image,
                action: action,
                targetLanguage: settings.targetLanguage,
                engineSource: .cloudProvider(id: settings.providerProfileID, name: settings.providerProfileName),
                sourceLanguage: settings.sourceLanguage,
                detectedLanguage: detectedLanguage,
                automaticallySelectTargetLanguage: usesAutomatic,
                origin: origin,
                screenshotMode: screenshotMode,
                recognizedCharacterCount: recognizedCharacterCount,
                content: content,
                translation: "",
                glossary: settings.glossary
            )
        }
    }

    struct ResendPlan: Equatable {
        var action: HintAction
        var intent: TargetIntent
        var sourceLanguage: SourceLanguage?
        var providerProfileID: UUID?
        var screenshotMode: ScreenshotTranslationMode
    }

    static func automaticTarget(for detectedLanguage: DetectedLanguage) -> TargetLanguage {
        detectedLanguage.isChinese ? .english : .simplifiedChinese
    }

    static func resolve(
        intent: TargetIntent,
        action: HintAction = .translate,
        previous: PreviousState? = nil,
        snapshot: LLMSettings,
        sourceLanguage: SourceLanguage? = nil,
        detectedLanguage: DetectedLanguage? = nil
    ) -> Plan {
        var configuredSnapshot = snapshot
        configuredSnapshot.sourceLanguage = action.usesTargetLanguage ? sourceLanguage : nil

        let actionIsTranslate = action == .translate
        let baseTargetLanguage: TargetLanguage
        let usesAutomatic: Bool

        if !actionIsTranslate {
            usesAutomatic = false
            switch intent {
            case .target(let language): baseTargetLanguage = language
            case .retry: baseTargetLanguage = previous?.targetLanguage ?? snapshot.targetLanguage
            case .default, .inherit, .automatic: baseTargetLanguage = snapshot.targetLanguage
            }
        } else {
            switch intent {
            case .default:
                baseTargetLanguage = snapshot.targetLanguage
                usesAutomatic = snapshot.automaticallySelectTargetLanguage
            case .target(let language):
                baseTargetLanguage = language
                usesAutomatic = false
            case .automatic:
                baseTargetLanguage = snapshot.targetLanguage
                usesAutomatic = true
            case .inherit, .retry:
                if let previous, previous.action == .translate {
                    usesAutomatic = previous.automaticallySelectTargetLanguage
                    baseTargetLanguage = previous.automaticallySelectTargetLanguage
                        ? snapshot.targetLanguage : previous.targetLanguage
                } else {
                    baseTargetLanguage = snapshot.targetLanguage
                    usesAutomatic = snapshot.automaticallySelectTargetLanguage
                }
            }
        }

        return Plan(
            baseTargetLanguage: baseTargetLanguage,
            usesAutomatic: usesAutomatic,
            correctedLanguage: actionIsTranslate ? sourceLanguage.map(DetectedLanguage.corrected) : nil,
            detectedLanguage: actionIsTranslate ? detectedLanguage : nil,
            settings: configuredSnapshot
        )
    }

    static func resolveText(
        _ original: String,
        action: HintAction = .translate,
        intent: TargetIntent = .default,
        previous: PreviousState? = nil,
        snapshot: LLMSettings,
        sourceLanguage: SourceLanguage? = nil
    ) -> Plan {
        let detected = (action == .translate && sourceLanguage == nil && original.count <= TranslationSession.maxCharacters)
            ? LocalLanguageDetector.detect(original)
            : nil
        return resolve(
            intent: intent, action: action, previous: previous,
            snapshot: snapshot, sourceLanguage: sourceLanguage, detectedLanguage: detected
        )
    }

    static func resolveScreenshot(
        intent: TargetIntent = .default,
        previous: PreviousState? = nil,
        snapshot: LLMSettings,
        sourceLanguage: SourceLanguage? = nil,
        cachedLanguage: DetectedLanguage? = nil
    ) -> Plan {
        let screenshotPrevious = previous.map { state in
            var adjusted = state
            adjusted.action = .translate
            return adjusted
        }
        return resolve(
            intent: intent, action: .translate, previous: screenshotPrevious,
            snapshot: snapshot, sourceLanguage: sourceLanguage, detectedLanguage: cachedLanguage
        )
    }

    static func prepareResend(
        from phase: TranslationSession.Phase,
        intent: TargetIntent = .inherit,
        action: HintAction? = nil,
        providerProfileID: UUID? = nil,
        sourceIntent: SourceLanguageIntent = .inherit,
        screenshotMode: ScreenshotTranslationMode? = nil
    ) -> ResendPlan? {
        if let screenshotMode, phase.origin == .screenshot, screenshotMode == phase.screenshotMode,
           intent == .inherit, action == nil, providerProfileID == nil, sourceIntent == .inherit {
            return nil
        }
        let preserveIncomplete = PreviousState(phase: phase)?.preservesUnsentSourceCorrection ?? false
        let nextSourceLanguage: SourceLanguage? = switch sourceIntent {
        case .inherit: phase.sourceLanguage
        case .automatic: nil
        case .corrected(let language): language
        }
        return ResendPlan(
            action: action ?? phase.action,
            intent: (preserveIncomplete && intent == .inherit && action == nil) ? .retry : intent,
            sourceLanguage: nextSourceLanguage,
            providerProfileID: providerProfileID ?? phase.providerProfileID,
            screenshotMode: screenshotMode ?? phase.screenshotMode
        )
    }
}

extension TargetResolution.PreviousState {
    init?(phase: TranslationSession.Phase?) {
        guard let phase else { return nil }
        let preserves: Bool = switch phase.content {
        case .failed, .tooLong, .detectingLanguage: true
        default: false
        }
        self.init(
            action: phase.action,
            automaticallySelectTargetLanguage: phase.automaticallySelectTargetLanguage,
            targetLanguage: phase.targetLanguage,
            sourceLanguage: phase.sourceLanguage,
            preservesUnsentSourceCorrection: preserves
        )
    }
}
