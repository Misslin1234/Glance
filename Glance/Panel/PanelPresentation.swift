import Foundation

enum PanelReplacementStatus: Equatable, Sendable {
    case idle
    case working
    case replaced(showsSuccess: Bool, verified: Bool = true)
}

struct PanelPresentationInput {
    var phase: TranslationSession.Phase
    var customActions: [CustomActionConfig] = []
    var providerProfiles: [ProviderProfile] = []
    var isCopied: Bool = false
    var isOriginalCopied: Bool = false
    var isPinned: Bool = false
    var isFavorited: Bool = false
    var speakingID: String? = nil
    var replacement: PanelReplacementStatus = .idle
    var replacementBusyMessage: String? = nil
    var replacementErrorMessage: String? = nil
    var favoriteErrorMessage: String? = nil
    var canReplaceOriginal: Bool = false
    var originalExpanded: Bool = false
    var englishDefinitionsExpanded: Bool = false
    var systemTranslationStatus: SystemTranslationPairStatus? = nil
    var systemLanguagePair: SystemLanguagePair? = nil
    var hasUsableCloudService: Bool? = nil

    var hasConfiguredCloudProvider: Bool {
        hasUsableCloudService ?? !providerProfiles.isEmpty
    }

    var hasAlternativeTranslationBackend: Bool {
        hasConfiguredCloudProvider || systemTranslationStatus == .installed
    }
}

enum PanelPrimaryAction: Equatable, Sendable {
    case replace(PanelPresentation.ResultActions.ReplaceButton)
    case followUp
    case refineWithCloud
    case contextualExplain
    case copyPrimary
}

@MainActor
struct PanelPresentation: Equatable {
    nonisolated static let originalSpeechID = "original"
    nonisolated static let translationSpeechID = "translation"

    var actionTitle: String
    var providerProfileName: String
    var isPinned: Bool
    var resendingBlocked: Bool
    var showsStopButton: Bool
    var isFailed: Bool
    var providerSubmenuTitle: String?
    var providerItems: [ProviderItem]
    var downloadLocalPackPair: SystemLanguagePair?
    var configuredCustomActions: [CustomActionConfig]
    var canChangeScreenshotMode: Bool
    var directionArea: DirectionArea?
    var showsOriginalArea: Bool
    var isOriginalSpeaking: Bool
    var isOriginalCopied: Bool
    var isOriginalSpeechEnabled: Bool
    var originalSpeechLanguageCode: String?
    var isEnglishDefinitionsExpanded: Bool
    var translationArea: TranslationArea
    var resultActions: ResultActions
    var statusMessages: [StatusMessage]

    init(input: PanelPresentationInput) {
        let phase = input.phase
        let failed: Bool = if case .failed = phase.content { true } else { false }
        let stoppable = Self.canStop(phase: phase)
        let originalLangCode = phase.sourceLanguage?.speechLanguageCode
            ?? phase.detectedLanguage?.speechLanguageCode

        actionTitle = switch phase.action {
        case .translate: "翻译"
        case .explain: "通俗解释"
        case .custom(let config): config.name
        }
        providerProfileName = phase.providerProfileName
        isPinned = input.isPinned
        resendingBlocked = !Self.canResend(phase: phase, replacement: input.replacement)
        showsStopButton = stoppable
        isFailed = failed

        if input.providerProfiles.contains(where: { $0.id != phase.providerProfileID }) {
            providerSubmenuTitle = failed ? "换服务重试" : "换服务重译"
            providerItems = input.providerProfiles.map {
                ProviderItem(id: $0.id, name: $0.name, isCurrent: $0.id == phase.providerProfileID)
            }
        } else {
            providerSubmenuTitle = nil
            providerItems = []
        }

        if phase.action == .translate,
           !(phase.isScreenshot && phase.screenshotMode == .vision),
           input.systemTranslationStatus == .supportedNotInstalled,
           let pair = input.systemLanguagePair {
            downloadLocalPackPair = pair
        }

        configuredCustomActions = phase.isScreenshot ? [] : input.customActions.filter(\.isConfigured)
        canChangeScreenshotMode = phase.isScreenshot && input.replacement != .working
        directionArea = phase.action.usesTargetLanguage ? DirectionArea(input: input) : nil
        showsOriginalArea = !phase.isScreenshot && phase.dictionaryEntry == nil
        isOriginalSpeaking = input.speakingID == Self.originalSpeechID
        isOriginalCopied = input.isOriginalCopied
        isOriginalSpeechEnabled = !phase.original.isEmpty && !stoppable
        originalSpeechLanguageCode = originalLangCode
        isEnglishDefinitionsExpanded = input.englishDefinitionsExpanded
            && !(phase.dictionaryEntry?.englishDefinitions.isEmpty ?? true)
        translationArea = TranslationArea(phase: phase)
        resultActions = ResultActions(input: input)
        statusMessages = Self.makeStatusMessages(input: input)
    }

    nonisolated static func canCopy(phase: TranslationSession.Phase) -> Bool {
        guard !phase.copyableText.isEmpty else { return false }
        switch phase.content {
        case .done, .cancelled, .failed: return true
        case .streaming, .detectingLanguage, .languageUnrecognized, .tooLong: return false
        }
    }

    nonisolated static func canResend(
        phase: TranslationSession.Phase,
        replacement: PanelReplacementStatus = .idle
    ) -> Bool {
        guard replacement != .working else { return false }
        switch phase.content {
        case .done, .failed, .cancelled: return true
        case .streaming, .detectingLanguage, .languageUnrecognized, .tooLong: return false
        }
    }

    nonisolated static func canChangeDirection(
        phase: TranslationSession.Phase,
        replacement: PanelReplacementStatus = .idle,
        hasAlternativeTranslationBackend: Bool = false
    ) -> Bool {
        (!phase.isPureLocalDictionaryResult || hasAlternativeTranslationBackend)
            && phase.action.usesTargetLanguage
            && !canStop(phase: phase)
            && phase.content != .tooLong
            && replacement != .working
    }

    nonisolated static func refineIntent(
        for phase: TranslationSession.Phase,
        hasConfiguredCloudProvider: Bool = true
    ) -> PanelExecutionIntent? {
        guard hasConfiguredCloudProvider, phase.content == .done else { return nil }
        switch phase.engineSource {
        case .systemTranslation: return .refineWithCloudLLM
        case .localDictionary: return .explainDictionaryInContext
        case .cloudProvider: return nil
        }
    }

    nonisolated static func canStop(phase: TranslationSession.Phase) -> Bool {
        phase.content == .streaming || phase.content == .detectingLanguage
    }

    nonisolated static func showsReplaceOriginal(
        phase: TranslationSession.Phase,
        canReplaceSource: Bool = true
    ) -> Bool {
        canReplaceSource
            && !phase.hasDictionaryResult
            && phase.origin == .capturedText
            && phase.action == .translate
    }

    nonisolated static func canReplaceOriginal(
        phase: TranslationSession.Phase,
        canReplaceSource: Bool = true
    ) -> Bool {
        showsReplaceOriginal(phase: phase, canReplaceSource: canReplaceSource)
            && phase.content == .done
            && !phase.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    nonisolated static func canFollowUp(phase: TranslationSession.Phase) -> Bool {
        !phase.isPureLocalDictionaryResult
            && phase.action == .explain
            && phase.image == nil
            && phase.content == .done
            && (phase.origin == .capturedText || phase.origin == .input)
            && !phase.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    nonisolated static func canExecute(
        _ intent: PanelExecutionIntent,
        phase: TranslationSession.Phase,
        replacement: PanelReplacementStatus = .idle,
        canReplaceSource: Bool = false,
        hasConfiguredCloudProvider: Bool = true,
        hasAlternativeTranslationBackend: Bool = false
    ) -> Bool {
        switch intent {
        case .resend:
            return canResend(phase: phase, replacement: replacement)
        case .changeAction(let action):
            guard !phase.isScreenshot,
                  canResend(phase: phase, replacement: replacement),
                  phase.action != action else { return false }
            if case .custom(let config) = action { return config.isConfigured }
            return true
        case .changeProvider(let id):
            return canResend(phase: phase, replacement: replacement) && phase.providerProfileID != id
        case .changeScreenshotMode(let mode):
            return phase.isScreenshot && replacement != .working && phase.screenshotMode != mode
        case .correctSource, .detectSource, .targetLanguage:
            return canChangeDirection(
                phase: phase, replacement: replacement,
                hasAlternativeTranslationBackend: hasAlternativeTranslationBackend
            )
        case .automaticTarget:
            return phase.action == .translate && canChangeDirection(
                phase: phase, replacement: replacement,
                hasAlternativeTranslationBackend: hasAlternativeTranslationBackend
            )
        case .stop:
            return canStop(phase: phase)
        case .replaceOriginal:
            return replacement == .idle && canReplaceOriginal(phase: phase, canReplaceSource: canReplaceSource)
        case .followUp:
            return canFollowUp(phase: phase)
        case .refineWithCloudLLM:
            return refineIntent(for: phase, hasConfiguredCloudProvider: hasConfiguredCloudProvider) == .refineWithCloudLLM
                && replacement != .working
        case .explainDictionaryInContext:
            return refineIntent(for: phase, hasConfiguredCloudProvider: hasConfiguredCloudProvider) == .explainDictionaryInContext
                && replacement != .working
        }
    }

    private static func makeStatusMessages(input: PanelPresentationInput) -> [StatusMessage] {
        let phase = input.phase
        var messages: [StatusMessage] = []
        switch phase.content {
        case .detectingLanguage:
            let text = phase.screenshotMode == .vision ? "正在本地识别截图中的文字语言…" : "正在本地识别截图文字…"
            messages.append(.init(kind: .detectingLanguage, text: text, iconName: "text.magnifyingglass", isWarning: false))
        case .languageUnrecognized:
            messages.append(.init(kind: .languageUnrecognized, text: "未能识别语言，请手动选择目标语言"))
        case .tooLong:
            let count = phase.recognizedCharacterCount ?? phase.original.count
            let text = phase.isScreenshot
                ? "截图识别文字过长（\(count) 字符，上限 \(TranslationSession.maxCharacters)），未发送翻译；可切换为「模型看图」"
                : "文本过长（\(count) 字符，上限 \(TranslationSession.maxCharacters)），未发送翻译"
            messages.append(.init(kind: .tooLong, text: text))
        case .failed(let message):
            messages.append(.init(kind: .failed, text: message, offersSettings: phase.failureOffersSettings))
        case .cancelled:
            messages.append(.init(kind: .cancelled, text: "已停止，保留已生成内容", iconName: "stop.circle", isWarning: false))
        case .streaming, .done:
            break
        }
        if let message = input.replacementErrorMessage {
            messages.append(.init(kind: .replacementError, text: message))
        }
        if let message = input.favoriteErrorMessage {
            messages.append(.init(kind: .favoriteError, text: message))
        }
        return messages
    }
}

extension PanelPresentation {
    struct ProviderItem: Equatable, Identifiable {
        var id: UUID
        var name: String
        var isCurrent: Bool
    }

    struct TranslationArea: Equatable {
        var showsLowerSection: Bool
        var sectionTitle: String?
        var streamingState: StreamingRenderState
        var placeholderText: String?
        var isTextSelectionEnabled: Bool

        init(phase: TranslationSession.Phase) {
            showsLowerSection = !phase.isPureLocalDictionaryResult
                && (phase.dictionaryEntry != nil || phase.content == .streaming || !phase.translation.isEmpty)
            sectionTitle = (phase.dictionaryEntry != nil && showsLowerSection) ? "语境解释" : nil
            streamingState = phase.content == .streaming ? .streaming : .settled
            if phase.translation.isEmpty, phase.content == .streaming {
                placeholderText = phase.isThinking
                    ? "正在思考…"
                    : (phase.dictionaryEntry != nil ? "正在结合语境解释…" : phase.action.streamingPlaceholder)
            } else {
                placeholderText = nil
            }
            isTextSelectionEnabled = (!phase.translation.isEmpty && PanelPresentation.canCopy(phase: phase))
                || phase.content == .done
                || phase.content == .cancelled
        }
    }

    struct StatusMessage: Equatable, Identifiable {
        enum Kind: Equatable {
            case detectingLanguage, languageUnrecognized, tooLong, failed, replacementError, favoriteError, cancelled
        }

        var kind: Kind
        var text: String
        var iconName: String = "exclamationmark.triangle.fill"
        var isWarning: Bool = true
        var offersSettings: Bool = false
        var id: Kind { kind }
    }

    struct DirectionArea: Equatable {
        var canChangeDirection: Bool
        var showsLowConfidenceWarning: Bool
        var recognitionSummary: String
        var sourceMenuLabel: String
        var targetMenuLabel: String
        var showsTargetAutoItem: Bool
        var targetMenuHelp: String

        init(input: PanelPresentationInput) {
            let phase = input.phase
            canChangeDirection = PanelPresentation.canChangeDirection(
                phase: phase,
                replacement: input.replacement,
                hasAlternativeTranslationBackend: input.hasAlternativeTranslationBackend
            )
            if phase.content == .detectingLanguage {
                showsLowConfidenceWarning = false
                recognitionSummary = "正在识别原文语言"
            } else if let detected = phase.detectedLanguage {
                let low = detected.isLowConfidence && !phase.isPureLocalDictionaryResult
                showsLowConfidenceWarning = low
                recognitionSummary = "\(detected.wasManuallyCorrected ? "已指定为" : "识别为")\(detected.displayName)\(low ? "，置信度较低" : "")"
            } else {
                showsLowConfidenceWarning = false
                recognitionSummary = "无法识别原文语言"
            }
            sourceMenuLabel = phase.sourceLanguage?.displayName ?? phase.detectedLanguage?.displayName ?? "自动检测"
            targetMenuLabel = phase.targetLanguage.displayName
            showsTargetAutoItem = phase.action == .translate
            targetMenuHelp = phase.action == .explain ? "解释使用的语言" : "译文语言"
        }
    }

    struct ResultActions: Equatable {
        struct FollowUpButton: Equatable, Sendable {
            var title = "继续问"
            var accessibilityLabel = "继续问"
        }

        struct ReplaceButton: Equatable, Sendable {
            var title: String
            var isDisabled: Bool
            var accessibilityLabel: String

            init(status: PanelReplacementStatus, busyMessage: String? = nil, isReady: Bool = true) {
                switch status {
                case .idle:
                    title = "替换"
                    isDisabled = !isReady || busyMessage != nil
                    accessibilityLabel = busyMessage ?? "替换原文"
                case .working:
                    title = "替换"
                    isDisabled = true
                    accessibilityLabel = "替换原文"
                case .replaced(let showsSuccess, let verified):
                    title = showsSuccess ? (verified ? "已替换" : "已粘贴") : "✓"
                    isDisabled = true
                    accessibilityLabel = verified ? "已替换" : "已发送粘贴"
                }
            }
        }

        var isEnabled: Bool
        var isFavoriteEnabled: Bool
        var isCopied: Bool
        var isSpeaking: Bool
        var isFavorited: Bool
        var copyTitle: String
        var speakLanguageCode: String?
        var speakHelp: String
        var speakAccessibilityLabel: String { isSpeaking ? "停止\(speakHelp)" : speakHelp }
        var canRefineWithCloud: Bool
        var canContextualExplain: Bool
        var followUp: FollowUpButton?
        var replace: ReplaceButton?
        var primaryAction: PanelPrimaryAction

        init(input: PanelPresentationInput) {
            let phase = input.phase
            isEnabled = PanelPresentation.canCopy(phase: phase)
            isFavoriteEnabled = FavoriteEligibility.allows(phase: phase)
            isCopied = input.isCopied
            isSpeaking = input.speakingID == PanelPresentation.translationSpeechID
            isFavorited = input.isFavorited
            copyTitle = phase.action.copyButtonTitle
            speakLanguageCode = phase.speakableOutputLanguageCode
            speakHelp = phase.action == .translate ? "朗读译文" : "朗读内容"

            let refine = PanelPresentation.refineIntent(for: phase, hasConfiguredCloudProvider: input.hasConfiguredCloudProvider)
            canRefineWithCloud = refine == .refineWithCloudLLM
            canContextualExplain = refine == .explainDictionaryInContext
            followUp = PanelPresentation.canFollowUp(phase: phase) ? FollowUpButton() : nil
            if PanelPresentation.showsReplaceOriginal(phase: phase, canReplaceSource: input.canReplaceOriginal) {
                replace = ReplaceButton(
                    status: input.replacement,
                    busyMessage: input.replacementBusyMessage,
                    isReady: PanelPresentation.canReplaceOriginal(phase: phase, canReplaceSource: input.canReplaceOriginal)
                )
            }
            if let replace { primaryAction = .replace(replace) }
            else if followUp != nil { primaryAction = .followUp }
            else if canRefineWithCloud { primaryAction = .refineWithCloud }
            else if canContextualExplain { primaryAction = .contextualExplain }
            else { primaryAction = .copyPrimary }
        }
    }
}
