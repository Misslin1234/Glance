import Foundation

enum PanelExecutionIntent: Equatable, Sendable {
    case resend
    case changeAction(HintAction)
    case changeProvider(UUID)
    case changeScreenshotMode(ScreenshotTranslationMode)
    case correctSource(SourceLanguage)
    case detectSource
    case targetLanguage(TargetLanguage)
    case automaticTarget
    case stop
    case replaceOriginal
    case followUp
    case refineWithCloudLLM
    case explainDictionaryInContext
}

@MainActor
final class PanelExecutionModule {
    private var isActive = true
    private let session: TranslationSession
    private let replacement: PanelReplacementModule
    private let replacementState: PanelReplacementState
    private let hasConfiguredCloudProvider: () -> Bool
    private let stopSpeech: () -> Void
    private let openFollowUp: (FollowUpSeed) -> Void

    init(
        session: TranslationSession,
        replacement: PanelReplacementModule,
        replacementState: PanelReplacementState,
        hasConfiguredCloudProvider: @escaping () -> Bool = { true },
        stopSpeech: @escaping () -> Void,
        openFollowUp: @escaping (FollowUpSeed) -> Void = { _ in }
    ) {
        self.session = session
        self.replacement = replacement
        self.replacementState = replacementState
        self.hasConfiguredCloudProvider = hasConfiguredCloudProvider
        self.stopSpeech = stopSpeech
        self.openFollowUp = openFollowUp
    }

    @discardableResult
    func execute(_ intent: PanelExecutionIntent) -> Bool {
        guard isActive, let phase = session.phase else { return false }
        let hasCloud = hasConfiguredCloudProvider()
        let hasAlternativeBackend = hasCloud
            || (phase.isPureLocalDictionaryResult && session.currentSystemPairStatus == .installed)
        guard PanelPresentation.canExecute(
            intent,
            phase: phase,
            replacement: replacementState.status,
            canReplaceSource: replacementState.canReplaceOriginal,
            hasConfiguredCloudProvider: hasCloud,
            hasAlternativeTranslationBackend: hasAlternativeBackend
        ) else { return false }

        if case .replaceOriginal = intent {
            guard replacement.replace(phase: phase, state: replacementState) else { return false }
            stopSpeech()
            return true
        }

        stopSpeech()
        switch intent {
        case .stop:
            session.cancel()
        case .followUp:
            openFollowUp(FollowUpSeed(phase: phase))
        default:
            replacement.clearError(replacementState)
            switch intent {
            case .resend: session.resend()
            case .changeAction(let action): session.resend(action: action)
            case .changeProvider(let id): session.resend(providerProfileID: id)
            case .changeScreenshotMode(let mode): session.setScreenshotMode(mode)
            case .correctSource(let language): session.resend(sourceIntent: .corrected(language))
            case .detectSource: session.resend(sourceIntent: .automatic)
            case .targetLanguage(let language): session.resend(intent: .target(language))
            case .automaticTarget: session.resend(intent: .automatic)
            case .refineWithCloudLLM: session.refineWithCloudLLM()
            case .explainDictionaryInContext: session.explainDictionaryInContext()
            case .stop, .replaceOriginal, .followUp: break
            }
        }
        return true
    }

    func invalidate() {
        isActive = false
        replacement.dismiss(replacementState)
    }
}
