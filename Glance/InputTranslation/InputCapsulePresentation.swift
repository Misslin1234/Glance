import AppKit
import Foundation

enum InputCapsuleSplitPreference: Equatable, Sendable {
    case automatic
    case forcedSplit
    case forcedCompact
}

enum InputCapsuleLayoutMode: Equatable, Sendable {
    case compact
    case verticalExpanded
    case wideSplit

    var isWideSplit: Bool { self == .wideSplit }
}

enum InputCapsuleLayout {
    static let screenMargin: CGFloat = ScreenAnchor.screenInset
    static let initialTopEdgeFraction: CGFloat = 0.76

    static func exceedsAutoSplitThreshold(_ text: String) -> Bool {
        if text.count > DesignTokens.Input.autoSplitCharacterThreshold { return true }
        var lineCount = 1
        for character in text where character.isNewline {
            lineCount += 1
            if lineCount > DesignTokens.Input.autoSplitLineThreshold { return true }
        }
        return false
    }

    static func resolveMode(
        hasResult: Bool,
        isPureDictionary: Bool,
        draft: String,
        splitPreference: InputCapsuleSplitPreference
    ) -> InputCapsuleLayoutMode {
        switch splitPreference {
        case .forcedSplit: .wideSplit
        case .forcedCompact: hasResult ? .verticalExpanded : .compact
        case .automatic:
            if !isPureDictionary && exceedsAutoSplitThreshold(draft) { .wideSplit }
            else { hasResult ? .verticalExpanded : .compact }
        }
    }

    static func width(for mode: InputCapsuleLayoutMode) -> CGFloat {
        mode.isWideSplit ? DesignTokens.Input.splitWidth : DesignTokens.Input.compactWidth
    }

    static func heightRange(for mode: InputCapsuleLayoutMode) -> ClosedRange<CGFloat> {
        switch mode {
        case .compact: DesignTokens.Input.idleMinHeight...DesignTokens.Input.idleMaxHeight
        case .verticalExpanded: DesignTokens.Input.expandedMinHeight...DesignTokens.Input.expandedMaxHeight
        case .wideSplit: DesignTokens.Input.splitMinHeight...DesignTokens.Input.splitMaxHeight
        }
    }

    static func targetSize(
        mode: InputCapsuleLayoutMode,
        measuredContentHeight: CGFloat,
        visibleFrame: CGRect
    ) -> CGSize {
        let safe = ScreenAnchor.insetVisibleFrame(from: visibleFrame, inset: screenMargin)
        let targetWidth = ceil(min(width(for: mode), max(1, safe.width)))
        let range = heightRange(for: mode)
        let maxHeight = min(range.upperBound, max(1, safe.height))
        let minHeight = min(range.lowerBound, maxHeight)
        let desiredHeight = measuredContentHeight > 0 ? measuredContentHeight : minHeight
        return CGSize(width: targetWidth, height: ceil(min(max(desiredHeight, minHeight), maxHeight)))
    }

    static func targetFrame(size: CGSize, previousFrame: CGRect?, visibleFrame: CGRect) -> CGRect {
        let safe = ScreenAnchor.insetVisibleFrame(from: visibleFrame, inset: screenMargin)
        let width = min(size.width, max(1, safe.width))
        let height = min(size.height, max(1, safe.height))

        let proposedX: CGFloat
        let proposedTopY: CGFloat
        if let previous = previousFrame, !previous.isNull, !previous.isEmpty {
            proposedX = round(previous.midX - width / 2)
            proposedTopY = round(previous.maxY)
        } else {
            proposedX = round(visibleFrame.midX - width / 2)
            proposedTopY = round(visibleFrame.minY + visibleFrame.height * initialTopEdgeFraction)
        }

        let x = min(max(proposedX, safe.minX), max(safe.minX, safe.maxX - width))
        let minTopY = safe.minY + height
        let clampedTopY = min(max(proposedTopY, minTopY), max(minTopY, safe.maxY))
        return CGRect(x: x, y: clampedTopY - height, width: width, height: height)
    }
}

enum InputCapsuleKeyRouting {
    static let sKeyCode: UInt16 = 1
    static let cKeyCode: UInt16 = 8
    static let wKeyCode: UInt16 = 13
    static let eKeyCode: UInt16 = 14
    static let rKeyCode: UInt16 = 15
    static let returnKeyCode: UInt16 = 36
    static let lKeyCode: UInt16 = 37
    static let backslashKeyCode: UInt16 = 42
    static let escapeKeyCode: UInt16 = 53
    static let keypadEnterKeyCode: UInt16 = 76

    struct Input: Equatable, Sendable {
        var keyCode: UInt16
        var modifiers: NSEvent.ModifierFlags = []
        var character: String? = nil
        var isEditorFirstResponder: Bool = false
        var editorHasSelection: Bool = false
        var hasMarkedText: Bool = false
        var isStreaming: Bool = false
        var hasResult: Bool = false
        var canCopyResult: Bool = false
    }

    enum Action: Equatable, Sendable {
        case passThrough, stopStreaming, dismiss, submitOrResend, focusAndSelectSource
        case copyResultIfUnselected, resend, toggleFavorite, toggleSplit, refine
    }

    static func action(for input: Input) -> Action {
        let relevant = input.modifiers.intersection([.command, .shift, .option, .control])
        let noModifiers = relevant.isEmpty
        let commandOnly = relevant == .command

        if input.keyCode == escapeKeyCode {
            guard noModifiers, !(input.isEditorFirstResponder && input.hasMarkedText) else { return .passThrough }
            return input.isStreaming ? .stopStreaming : .dismiss
        }
        if input.keyCode == returnKeyCode || input.keyCode == keypadEnterKeyCode {
            if commandOnly { return input.hasMarkedText ? .passThrough : .submitOrResend }
            if noModifiers && !input.isEditorFirstResponder && !input.hasMarkedText && input.hasResult {
                return .submitOrResend
            }
            return .passThrough
        }

        guard commandOnly else { return .passThrough }
        if let char = PanelKeyRouting.asciiShortcutCharacter(from: input.character) {
            switch char {
            case "l": return .focusAndSelectSource
            case "\\": return .toggleSplit
            case "w": return .dismiss
            case "r": return (input.hasResult && !input.isStreaming) ? .resend : .passThrough
            case "e": return (input.hasResult && !input.isStreaming) ? .refine : .passThrough
            case "s": return input.hasResult ? .toggleFavorite : .passThrough
            case "c":
                guard !(input.isEditorFirstResponder && input.editorHasSelection) else { return .passThrough }
                return (!input.isEditorFirstResponder || input.canCopyResult) ? .copyResultIfUnselected : .passThrough
            default:
                return .passThrough
            }
        }

        switch input.keyCode {
        case lKeyCode: return .focusAndSelectSource
        case backslashKeyCode: return .toggleSplit
        case wKeyCode: return .dismiss
        case rKeyCode: return (input.hasResult && !input.isStreaming) ? .resend : .passThrough
        case eKeyCode: return (input.hasResult && !input.isStreaming) ? .refine : .passThrough
        case sKeyCode: return input.hasResult ? .toggleFavorite : .passThrough
        case cKeyCode:
            guard !(input.isEditorFirstResponder && input.editorHasSelection) else { return .passThrough }
            return (!input.isEditorFirstResponder || input.canCopyResult) ? .copyResultIfUnselected : .passThrough
        default:
            return .passThrough
        }
    }
}

struct InputCapsulePresentationInput {
    var draft: String
    var selectedAction: HintAction
    var targetMode: TranslationTargetMode
    var sourceLanguage: SourceLanguage?
    var selectedProviderProfileID: UUID?
    var splitPreference: InputCapsuleSplitPreference
    var inlineMessage: String?
    var phase: TranslationSession.Phase?
    var customActions: [CustomActionConfig] = []
    var providerProfiles: [ProviderProfile] = []
    var defaultProviderProfileID: UUID? = nil
    var defaultTargetLanguage: TargetLanguage = .simplifiedChinese
    var isCopied: Bool = false
    var isFavorited: Bool = false
    var speakingID: String? = nil
    var favoriteErrorMessage: String? = nil
    var englishDefinitionsExpanded: Bool = false
    var systemTranslationStatus: SystemTranslationPairStatus? = nil
    var systemLanguagePair: SystemLanguagePair? = nil
    var hasUsableCloudService: Bool? = nil
}

@MainActor
struct InputCapsulePresentation: Equatable {
    struct ActionPill: Equatable, Identifiable, Sendable {
        let id: String
        let action: HintAction
        let title: String
        let accessibilityLabel: String
        let isSelected: Bool
        let isDisabled: Bool
    }

    static let compactVisibleCustomActionLimit = 2

    let panelPresentation: PanelPresentation?
    let layoutMode: InputCapsuleLayoutMode
    let hasResult: Bool
    let isStreaming: Bool
    let isDraftDirty: Bool
    let isOverLimit: Bool
    let showsCharacterCounter: Bool
    let characterCount: Int
    let canSubmit: Bool
    let actionPills: [ActionPill]
    let showsDirectionBar: Bool
    let idleSourceLabel: String
    let idleDirectionLabel: String
    let providerName: String
    let providerItems: [PanelPresentation.ProviderItem]
    let validationMessage: String?
    let submitCTATitle: String

    var visibleActionPills: [ActionPill] {
        layoutMode.isWideSplit ? actionPills : Array(actionPills.prefix(2 + Self.compactVisibleCustomActionLimit))
    }

    var overflowActionPills: [ActionPill] {
        layoutMode.isWideSplit ? [] : Array(actionPills.dropFirst(2 + Self.compactVisibleCustomActionLimit))
    }

    init(input: InputCapsulePresentationInput) {
        let phase = input.phase
        let hasResult = phase != nil
        let isStreaming = phase.map(PanelPresentation.canStop(phase:)) ?? false
        let layoutMode = InputCapsuleLayout.resolveMode(
            hasResult: hasResult,
            isPureDictionary: phase?.isPureLocalDictionaryResult == true,
            draft: input.draft,
            splitPreference: input.splitPreference
        )
        let characterCount = input.draft.count
        let trimmedDraft = input.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let isOverLimit = characterCount > TranslationSession.maxCharacters

        let panelPresentation = phase.map { activePhase in
            PanelPresentation(input: PanelPresentationInput(
                phase: activePhase,
                customActions: input.customActions,
                providerProfiles: input.providerProfiles,
                isCopied: input.isCopied,
                isFavorited: input.isFavorited,
                speakingID: input.speakingID,
                favoriteErrorMessage: input.favoriteErrorMessage,
                originalExpanded: true,
                englishDefinitionsExpanded: input.englishDefinitionsExpanded,
                systemTranslationStatus: input.systemTranslationStatus,
                systemLanguagePair: input.systemLanguagePair,
                hasUsableCloudService: input.hasUsableCloudService
            ))
        }

        var pills: [ActionPill] = [
            ActionPill(id: "translate", action: .translate, title: HintAction.translate.title,
                       accessibilityLabel: "翻译", isSelected: input.selectedAction == .translate, isDisabled: isStreaming),
            ActionPill(id: "explain", action: .explain, title: HintAction.explain.title,
                       accessibilityLabel: "通俗解释", isSelected: input.selectedAction == .explain, isDisabled: isStreaming),
        ]
        for config in input.customActions.filter(\.isConfigured).prefix(3) {
            let custom = HintAction.custom(config)
            pills.append(ActionPill(
                id: "custom-\(config.id.uuidString)", action: custom, title: config.name,
                accessibilityLabel: config.name, isSelected: input.selectedAction == custom, isDisabled: isStreaming
            ))
        }

        let activeProviderID = phase?.providerProfileID
            ?? input.selectedProviderProfileID
            ?? input.defaultProviderProfileID
            ?? input.providerProfiles.first?.id
        let resolvedProviderName = phase?.providerProfileName
            ?? activeProviderID.flatMap { id in input.providerProfiles.first { $0.id == id }?.name }
            ?? input.providerProfiles.first?.name
            ?? "默认"
        let resolvedProviderItems: [PanelPresentation.ProviderItem] =
            !(panelPresentation?.providerItems.isEmpty ?? true)
                ? (panelPresentation?.providerItems ?? [])
                : (input.providerProfiles.count > 1
                    ? input.providerProfiles.map { .init(id: $0.id, name: $0.name, isCurrent: $0.id == activeProviderID) }
                    : [])

        self.panelPresentation = panelPresentation
        self.layoutMode = layoutMode
        self.hasResult = hasResult
        self.isStreaming = isStreaming
        self.isDraftDirty = phase.map { trimmedDraft != $0.original.trimmingCharacters(in: .whitespacesAndNewlines) } ?? false
        self.isOverLimit = isOverLimit
        self.showsCharacterCounter = isOverLimit || layoutMode.isWideSplit || characterCount >= 100
        self.characterCount = characterCount
        self.canSubmit = !trimmedDraft.isEmpty && !isOverLimit
        self.actionPills = pills
        self.showsDirectionBar = input.selectedAction.usesTargetLanguage
        self.idleSourceLabel = input.sourceLanguage?.displayName ?? "自动检测"
        self.idleDirectionLabel = input.selectedAction == .explain
            ? (input.targetMode.targetLanguage ?? input.defaultTargetLanguage).displayName
            : input.targetMode.displayName
        self.providerName = resolvedProviderName
        self.providerItems = resolvedProviderItems
        self.validationMessage = isOverLimit
            ? "超过 \(TranslationSession.maxCharacters.formatted()) 字，请删减后再翻译。草稿会保留。"
            : input.inlineMessage
        self.submitCTATitle = switch input.selectedAction {
        case .translate: "翻译"
        case .explain: "解释"
        case .custom(let config): config.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "翻译" : config.name
        }
    }

    nonisolated static func resolveIntent(
        targetMode: TranslationTargetMode,
        action: HintAction,
        fallbackTarget: TargetLanguage
    ) -> TargetIntent {
        switch action {
        case .custom: .default
        case .translate: targetMode == .automatic ? .automatic : .target(targetMode.targetLanguage ?? fallbackTarget)
        case .explain: .target(targetMode.targetLanguage ?? fallbackTarget)
        }
    }
}
