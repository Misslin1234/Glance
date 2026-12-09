import Foundation
import Observation

enum PanelAppearOrigin: Equatable, Sendable {
    case standard
    case anchorRect(CGRect)
}

enum PanelEntry {
    case text(CapturedText, action: HintAction)
    case image(CapturedImage, selectionFrame: CGRect?)

    var origin: TranslationSession.Origin {
        switch self {
        case .text: .capturedText
        case .image: .screenshot
        }
    }

    @MainActor
    func start(session: TranslationSession) {
        switch self {
        case .text(let captured, let action):
            session.translate(captured.text, action: action, selectionContext: captured.selectionContext)
        case .image(let image, _):
            session.translate(image: image)
        }
    }

    var placement: TranslationPanelGeometry.Placement {
        switch self {
        case .text(let captured, _): .selection(captured.frame)
        case .image(_, let frame): .selection(frame)
        }
    }

    func replacementPlacement(pinnedFrame: CGRect?) -> TranslationPanelGeometry.Placement {
        pinnedFrame.map(TranslationPanelGeometry.Placement.pinned) ?? placement
    }

    var activatesKeyOnAppear: Bool { false }

    var canReplaceOriginal: Bool {
        switch self {
        case .text(let captured, _): captured.isReplaceable
        case .image: false
        }
    }
}

extension TranslationSession.Origin {
    var canReplaceOriginal: Bool { self == .capturedText }
}

@MainActor
@Observable
final class PanelActionState {
    var isPinned = false
    let copy = PanelCopyState()
    let originalCopy = PanelCopyState()
    let replacement: PanelReplacementState
    let favorite = PanelFavoriteState()

    init(replacement: PanelReplacementState = PanelReplacementState()) {
        self.replacement = replacement
    }
}

struct PanelViewEnvironment {
    var customActions: () -> [CustomActionConfig] = { [] }
    var providerProfiles: () -> [ProviderProfile] = { [] }
    var hasUsableCloudService: () -> Bool? = { nil }
    var readingTextSize: () -> ReadingTextSize = { .standard }
    var isFavoriteSaved: (UUID) -> Bool = { _ in true }
}

struct PanelViewActions {
    var onClose: () -> Void = {}
    var onTogglePin: () -> Void = {}
    var onSelectSizePreset: (PanelSizePreset) -> Void = { _ in }
    var onCopy: (String) -> Void = { _ in }
    var onCopyOriginal: (String) -> Void = { _ in }
    var onFavorite: (TranslationSession.Phase) -> Void = { _ in }
    var onConfigureService: () -> Void = {}
    var onDownloadLocalLanguagePack: (SystemLanguagePair) -> Void = { _ in }
    @MainActor static let empty = PanelViewActions()
}

typealias PanelCopyState = PanelScopedCopyState<Bool>

@MainActor
@Observable
final class PanelScopedCopyState<ID: Hashable> {
    private(set) var copiedID: ID?
    private let duration: Duration
    private var resetTask: Task<Void, Never>?

    init(duration: Duration = .seconds(1.2)) {
        self.duration = duration
    }

    isolated deinit {
        resetTask?.cancel()
    }

    func isCopied(_ id: ID) -> Bool {
        copiedID == id
    }

    func flash(_ id: ID) {
        resetTask?.cancel()
        copiedID = id
        let delay = duration
        resetTask = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil, !Task.isCancelled else { return }
            self?.copiedID = nil
        }
    }

    func clear() {
        resetTask?.cancel()
        resetTask = nil
        copiedID = nil
    }
}

extension PanelScopedCopyState where ID == Bool {
    var isCopied: Bool { copiedID == true }
    func flash() { flash(true) }
}

@MainActor
@Observable
final class PanelFavoriteState {
    private(set) var favoriteID: UUID?
    private(set) var resultID: UUID?
    private(set) var errorMessage: String?

    func set(favoriteID: UUID, resultID: UUID) {
        self.favoriteID = favoriteID
        self.resultID = resultID
        errorMessage = nil
    }

    func clear() {
        favoriteID = nil
        resultID = nil
        errorMessage = nil
    }

    func fail(_ message: String) {
        errorMessage = message
    }

    func matchingFavoriteID(currentResultID: UUID?) -> UUID? {
        guard let favoriteID, resultID == currentResultID else { return nil }
        return favoriteID
    }

    func toggle(phase: TranslationSession.Phase, in store: FavoriteStore?) {
        guard FavoriteEligibility.allows(phase: phase), let store else { return }
        if let favoriteID = matchingFavoriteID(currentResultID: phase.resultID) {
            if store.contains(favoriteID) {
                if store.remove(favoriteID) {
                    clear()
                } else {
                    fail(store.errorMessage ?? "取消收藏失败，请稍后重试")
                }
                return
            }
            clear()
        }
        if let id = store.add(phase: phase) {
            set(favoriteID: id, resultID: phase.resultID)
        } else if let message = store.errorMessage {
            fail(message)
        }
    }
}
