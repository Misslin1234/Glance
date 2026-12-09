import Foundation
import Observation
import SwiftData

enum FavoriteEligibility {
    static func allows(phase: TranslationSession.Phase) -> Bool {
        phase.content == .done
            && !phase.copyableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

@Model
final class TranslationFavorite {
    @Attribute(.unique) var id: UUID
    var original: String?
    var translation: String
    var actionName: String?
    var targetLanguage: String
    var sourceLanguage: String?
    var providerName: String
    var createdAt: Date
    var fromScreenshot: Bool

    init(
        id: UUID = UUID(), original: String?, translation: String, actionName: String?,
        targetLanguage: String, sourceLanguage: String?, providerName: String,
        createdAt: Date = .now, fromScreenshot: Bool
    ) {
        self.id = id; self.original = original; self.translation = translation
        self.actionName = actionName; self.targetLanguage = targetLanguage
        self.sourceLanguage = sourceLanguage; self.providerName = providerName
        self.createdAt = createdAt; self.fromScreenshot = fromScreenshot
    }
}

struct DeletedFavorite: Equatable, Sendable {
    let id: UUID
    let original: String?
    let translation: String
    let actionName: String?
    let targetLanguage: String
    let sourceLanguage: String?
    let providerName: String
    let createdAt: Date
    let fromScreenshot: Bool

    init(from item: TranslationFavorite) {
        id = item.id; original = item.original; translation = item.translation
        actionName = item.actionName; targetLanguage = item.targetLanguage
        sourceLanguage = item.sourceLanguage; providerName = item.providerName
        createdAt = item.createdAt; fromScreenshot = item.fromScreenshot
    }

    func makeModel() -> TranslationFavorite {
        TranslationFavorite(
            id: id, original: original, translation: translation, actionName: actionName,
            targetLanguage: targetLanguage, sourceLanguage: sourceLanguage,
            providerName: providerName, createdAt: createdAt, fromScreenshot: fromScreenshot
        )
    }
}

enum FavoritesSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [TranslationFavorite.self] }
}

enum FavoritesMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [FavoritesSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

@MainActor
@Observable
final class FavoriteStore {
    @ObservationIgnored private let inMemory: Bool
    @ObservationIgnored private var _container: ModelContainer?
    @ObservationIgnored private var persistenceWarning: String?
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var _favorites: [TranslationFavorite] = []
    private(set) var revision = 0
    private(set) var recentlyDeleted: DeletedFavorite?
    private(set) var errorMessage: String?

    var favorites: [TranslationFavorite] {
        _ = revision
        ensureLoaded()
        return _favorites
    }

    init(inMemory: Bool = false) {
        self.inMemory = inMemory
    }

    private func ensureContext() -> ModelContext? {
        if let existing = _container { return existing.mainContext }
        let schema = Schema(versionedSchema: FavoritesSchemaV1.self)
        let configuration = ModelConfiguration("GlanceFavorites", isStoredInMemoryOnly: inMemory)
        do {
            let created = try ModelContainer(
                for: schema,
                migrationPlan: FavoritesMigrationPlan.self,
                configurations: configuration
            )
            _container = created
            persistenceWarning = nil
            return created.mainContext
        } catch {
            GlanceLog.storage.error("收藏数据库打开失败，降级为内存存储：\(error.localizedDescription, privacy: .public)")
            do {
                let fallback = try ModelContainer(
                    for: schema,
                    migrationPlan: FavoritesMigrationPlan.self,
                    configurations: ModelConfiguration(isStoredInMemoryOnly: true)
                )
                _container = fallback
                persistenceWarning = "收藏数据暂时无法打开；本次运行中的收藏不会永久保存"
                errorMessage = persistenceWarning
                return fallback.mainContext
            } catch {
                GlanceLog.storage.fault("收藏内存降级容器创建失败：\(error.localizedDescription, privacy: .public)")
                persistenceWarning = "收藏存储不可用，请重启 Glance 后重试"
                errorMessage = persistenceWarning
                return nil
            }
        }
    }

    private func ensureLoaded() {
        guard !hasLoaded else { return }
        hasLoaded = true
        fetchFavorites()
    }

    @discardableResult
    func add(phase: TranslationSession.Phase) -> UUID? {
        guard FavoriteEligibility.allows(phase: phase) else { return nil }
        ensureLoaded()
        guard let context = ensureContext() else { return nil }
        let screenshot = phase.origin == .screenshot
        let record = TranslationFavorite(
            original: screenshot ? nil : phase.original,
            translation: phase.copyableText,
            actionName: screenshot ? nil : phase.action.title,
            targetLanguage: phase.targetLanguage.rawValue,
            sourceLanguage: phase.sourceLanguage?.rawValue,
            providerName: phase.providerProfileName,
            fromScreenshot: screenshot
        )
        context.insert(record)
        return commit(failureMessage: "收藏保存失败，请稍后重试") ? record.id : nil
    }

    func contains(_ id: UUID) -> Bool {
        favorites.contains { $0.id == id }
    }

    @discardableResult
    func remove(_ id: UUID, allowsUndo: Bool = false) -> Bool {
        ensureLoaded()
        guard let item = _favorites.first(where: { $0.id == id }),
              let context = ensureContext() else { return false }
        let undoSnapshot = allowsUndo ? DeletedFavorite(from: item) : nil
        context.delete(item)
        return commit(failureMessage: "删除收藏失败，请稍后重试") {
            if let undoSnapshot { recentlyDeleted = undoSnapshot }
        }
    }

    func undoDelete() {
        guard let snapshot = recentlyDeleted else { return }
        ensureLoaded()
        guard let context = ensureContext() else { return }
        context.insert(snapshot.makeModel())
        commit(failureMessage: "撤销删除失败，请稍后重试") { recentlyDeleted = nil }
    }

    func dismissUndo() { recentlyDeleted = nil }

    func clearAll() {
        ensureLoaded()
        guard let context = ensureContext() else { return }
        for item in _favorites { context.delete(item) }
        commit(failureMessage: "清空收藏失败，请稍后重试") { recentlyDeleted = nil }
    }

    @discardableResult
    private func commit(failureMessage: String, onSuccess: () -> Void = {}) -> Bool {
        guard let context = ensureContext() else { return false }
        do {
            try context.save()
            errorMessage = persistenceWarning
            onSuccess()
            reload()
            return true
        } catch {
            GlanceLog.storage.error("收藏数据提交失败：\(error.localizedDescription, privacy: .public)")
            context.rollback()
            errorMessage = failureMessage
            reload()
            return false
        }
    }

    private func fetchFavorites() {
        guard let context = ensureContext() else {
            _favorites = []
            return
        }
        var descriptor = FetchDescriptor<TranslationFavorite>()
        descriptor.sortBy = [SortDescriptor(\.createdAt, order: .reverse)]
        do {
            _favorites = try context.fetch(descriptor)
        } catch {
            GlanceLog.storage.error("读取收藏数据失败：\(error.localizedDescription, privacy: .public)")
            _favorites = []
            if errorMessage == nil { errorMessage = "读取收藏失败，请稍后重试" }
        }
    }

    private func reload() {
        hasLoaded = true
        fetchFavorites()
        revision &+= 1
    }
}
