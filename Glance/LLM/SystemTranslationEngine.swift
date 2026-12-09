import Foundation
import Observation
import os
import Translation

// SwiftUI transitively imports ApplicationServices.Translation, which shadows the Translation module name.
typealias AppleTranslationSession = Translation.TranslationSession

enum SystemTranslationPairStatus: Equatable, Hashable, Sendable {
    case installed
    case supportedNotInstalled
    case unsupported
}

struct SystemLanguagePair: Equatable, Hashable, Identifiable, Sendable {
    let sourceCode: String
    let targetCode: String

    var id: String { "\(sourceCode)->\(targetCode)" }

    var displayTitle: String {
        let sourceTitle = SourceLanguage(rawValue: sourceCode)?.displayName
            ?? Locale(identifier: "zh_Hans").localizedString(forLanguageCode: sourceCode)
            ?? sourceCode
        let targetTitle = TargetLanguage(rawValue: targetCode)?.displayName ?? targetCode
        return "\(sourceTitle) → \(targetTitle)"
    }

    static let corePairs: [(title: String, pair: SystemLanguagePair)] = [
        ("英语 ↔ 简体中文", SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")),
        ("日语 ↔ 简体中文", SystemLanguagePair(sourceCode: "ja", targetCode: "zh-Hans")),
        ("韩语 ↔ 简体中文", SystemLanguagePair(sourceCode: "ko", targetCode: "zh-Hans")),
        ("繁体中文 ↔ 英语", SystemLanguagePair(sourceCode: "zh-Hant", targetCode: "en")),
    ]

    static let allSupportedQueryPairs: [SystemLanguagePair] = SourceLanguage.allCases.flatMap { source in
        TargetLanguage.allCases.compactMap { pair(sourceCode: source.rawValue, target: $0) }
    }

    static func normalizedSourceCode(from rawCode: String) -> String? {
        let parts = rawCode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
            .split(separator: "-")
        guard let primary = parts.first.map(String.init),
              !primary.isEmpty,
              primary.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return nil
        }
        if primary == "zh" {
            let traditional: Set<Substring> = ["hant", "tw", "hk", "mo"]
            return parts.dropFirst().first.map(traditional.contains) == true ? "zh-Hant" : "zh-Hans"
        }
        return primary
    }

    static func pair(sourceCode: String, target: TargetLanguage) -> SystemLanguagePair? {
        guard let normalized = normalizedSourceCode(from: sourceCode), normalized != target.rawValue else { return nil }
        return SystemLanguagePair(sourceCode: normalized, targetCode: target.rawValue)
    }

    static func pair(sourceCode: String?, target: TargetLanguage) -> SystemLanguagePair? {
        sourceCode.flatMap { pair(sourceCode: $0, target: target) }
    }

    static func pair(
        sourceLanguage: SourceLanguage?,
        detectedLanguage: DetectedLanguage?,
        target: TargetLanguage
    ) -> SystemLanguagePair? {
        pair(sourceCode: sourceLanguage?.rawValue ?? detectedLanguage?.languageCode, target: target)
    }
}

struct SystemTranslationResult: Equatable, Sendable {
    let text: String
    let sourceCode: String
    let targetCode: String
    let elapsedMilliseconds: Double
}

enum SystemTranslationError: LocalizedError, Equatable, Sendable {
    case notInstalled(SystemLanguagePair)
    case unsupportedPairing(SystemLanguagePair)
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let pair): "本地翻译语言包未安装（\(pair.displayTitle)）"
        case .unsupportedPairing(let pair): "系统暂不支持该语向的本地翻译（\(pair.displayTitle)）"
        case .cancelled: "本地翻译已取消"
        case .failed(let message): message.isEmpty ? "本地翻译失败" : message
        }
    }
}

protocol SystemTranslationPort: Sendable {
    func cachedStatus(for pair: SystemLanguagePair) -> SystemTranslationPairStatus?
    func warmAvailabilityCache() async
    func refreshPair(_ pair: SystemLanguagePair) async -> SystemTranslationPairStatus
    func translate(
        _ text: String,
        pair: SystemLanguagePair,
        protectMarkdownCode: Bool
    ) async throws -> SystemTranslationResult
}

private func batchQueryStatuses(
    for pairs: some Sequence<SystemLanguagePair>,
    query: @escaping @Sendable (SystemLanguagePair) async -> SystemTranslationPairStatus
) async -> [SystemLanguagePair: SystemTranslationPairStatus] {
    await withTaskGroup(of: (SystemLanguagePair, SystemTranslationPairStatus).self) { group in
        for pair in pairs {
            group.addTask { (pair, await query(pair)) }
        }
        var collected: [SystemLanguagePair: SystemTranslationPairStatus] = [:]
        for await (pair, status) in group { collected[pair] = status }
        return collected
    }
}

@MainActor
@Observable
final class SystemTranslationAvailabilityStore {
    static let immediateReturnBackgroundThresholdMilliseconds: Double = 250

    private(set) var statuses: [SystemLanguagePair: SystemTranslationPairStatus] = [:]
    private(set) var downloadingInBackground: Set<SystemLanguagePair> = []
    @ObservationIgnored private let port: any SystemTranslationPort
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let maxPollAttempts: Int
    @ObservationIgnored private var inFlightPairProbes: Set<SystemLanguagePair> = []
    @ObservationIgnored private var backgroundPollTasks: [Set<SystemLanguagePair>: (id: UUID, targetPair: SystemLanguagePair, task: Task<Void, Never>)] = [:]

    isolated deinit {
        for entry in backgroundPollTasks.values { entry.task.cancel() }
        backgroundPollTasks.removeAll()
    }

    init(
        port: any SystemTranslationPort,
        pollInterval: Duration = .seconds(3),
        maxPollAttempts: Int = 120
    ) {
        self.port = port
        self.pollInterval = pollInterval
        self.maxPollAttempts = max(0, maxPollAttempts)
    }

    func isDownloadingInBackground(_ pair: SystemLanguagePair) -> Bool {
        downloadingInBackground.contains(pair)
    }

    func status(for pair: SystemLanguagePair) -> SystemTranslationPairStatus? {
        let observed = statuses[pair]
        if let live = port.cachedStatus(for: pair) { return live }
        if let observed { return observed }
        probePairIfNeeded(pair)
        return nil
    }

    func syncCachedStatus(for pair: SystemLanguagePair) {
        guard let live = port.cachedStatus(for: pair), statuses[pair] != live else { return }
        statuses[pair] = live
        reconcileBackgroundDownloads(with: [pair: live])
    }

    func warmAll() async {
        await port.warmAvailabilityCache()
        var updated = statuses
        for pair in Set(SystemLanguagePair.allSupportedQueryPairs).union(statuses.keys) {
            if let status = port.cachedStatus(for: pair) { updated[pair] = status }
        }
        statuses = updated
        reconcileBackgroundDownloads(with: updated)
    }

    func handleDownloadCompletion(_ completion: SystemTranslationDownloadCompletion) async {
        await refreshAfterDownload(of: completion.pair)
        let related = relatedPairs(for: completion.pair)
        switch status(for: completion.pair) {
        case .installed, .unsupported, nil:
            downloadingInBackground.subtract(related)
            backgroundPollTasks.removeValue(forKey: related)?.task.cancel()
        case .supportedNotInstalled:
            guard completion.succeeded else {
                downloadingInBackground.subtract(related)
                backgroundPollTasks.removeValue(forKey: related)?.task.cancel()
                return
            }
            if completion.elapsedMilliseconds < Self.immediateReturnBackgroundThresholdMilliseconds {
                downloadingInBackground.formUnion(related.filter { status(for: $0) == .supportedNotInstalled })
            }
            startBackgroundPoll(for: completion.pair, related: related)
        }
    }

    func stopBackgroundDownloadTracking(for pair: SystemLanguagePair) {
        var targets = relatedPairs(for: pair)
        targets.insert(SystemLanguagePair(sourceCode: pair.targetCode, targetCode: pair.sourceCode))
        downloadingInBackground.subtract(targets)
        for key in backgroundPollTasks.keys.filter({ !$0.isDisjoint(with: targets) }) {
            downloadingInBackground.subtract(key)
            backgroundPollTasks.removeValue(forKey: key)?.task.cancel()
        }
    }

    func refreshAfterDownload(of pair: SystemLanguagePair) async {
        let codes: Set = [pair.sourceCode, pair.targetCode]
        var affected = Set(
            (SystemLanguagePair.allSupportedQueryPairs + Array(statuses.keys)).filter {
                codes.contains($0.sourceCode) || codes.contains($0.targetCode)
            }
        )
        affected.formUnion(relatedPairs(for: pair))

        let port = self.port
        let refreshed = await batchQueryStatuses(for: affected) { await port.refreshPair($0) }
        var updated = statuses
        for (candidate, status) in refreshed { updated[candidate] = status }
        statuses = updated
        reconcileBackgroundDownloads(with: refreshed)
    }

    private func relatedPairs(for pair: SystemLanguagePair) -> Set<SystemLanguagePair> {
        var related: Set<SystemLanguagePair> = [pair]
        if let reverseTarget = TargetLanguage(rawValue: pair.sourceCode),
           let reverse = SystemLanguagePair.pair(sourceCode: pair.targetCode, target: reverseTarget) {
            related.insert(reverse)
        }
        return related
    }

    private func reconcileBackgroundDownloads(with updated: [SystemLanguagePair: SystemTranslationPairStatus]) {
        for (pair, status) in updated where status != .supportedNotInstalled {
            downloadingInBackground.remove(pair)
        }
        let finishedKeys = backgroundPollTasks.compactMap { key, entry -> Set<SystemLanguagePair>? in
            guard let status = updated[entry.targetPair], status != .supportedNotInstalled else { return nil }
            return key
        }
        for key in finishedKeys {
            downloadingInBackground.subtract(key)
            backgroundPollTasks.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func startBackgroundPoll(for pair: SystemLanguagePair, related: Set<SystemLanguagePair>) {
        backgroundPollTasks.removeValue(forKey: related)?.task.cancel()
        guard maxPollAttempts > 0 else {
            downloadingInBackground.subtract(related)
            return
        }
        let pollID = UUID()
        let interval = pollInterval
        let maxAttempts = maxPollAttempts
        let task = Task { @MainActor [weak self] in
            for _ in 0..<maxAttempts {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, !Task.isCancelled, self.backgroundPollTasks[related]?.id == pollID else { return }
                await self.refreshAfterDownload(of: pair)
                guard !Task.isCancelled, self.backgroundPollTasks[related]?.id == pollID else { return }
            }
            guard let self, !Task.isCancelled, self.backgroundPollTasks[related]?.id == pollID else { return }
            self.downloadingInBackground.subtract(related)
            self.backgroundPollTasks.removeValue(forKey: related)
        }
        backgroundPollTasks[related] = (pollID, pair, task)
    }

    private func probePairIfNeeded(_ pair: SystemLanguagePair) {
        guard inFlightPairProbes.insert(pair).inserted else { return }
        let port = self.port
        Task { @MainActor [weak self] in
            let status = await port.refreshPair(pair)
            guard let self else { return }
            self.inFlightPairProbes.remove(pair)
            self.statuses[pair] = status
            self.reconcileBackgroundDownloads(with: [pair: status])
        }
    }
}

actor SystemTranslationEngine: SystemTranslationPort {
    static let shared = SystemTranslationEngine()
    static let disabled = SystemTranslationEngine(isEnabled: false)

    private static let maxIdleSessionsPerPair = 2

    private final class SessionBox: @unchecked Sendable {
        let session: AppleTranslationSession
        init(_ session: AppleTranslationSession) { self.session = session }
    }

    private let isEnabled: Bool
    private let statusCache = OSAllocatedUnfairLock<[SystemLanguagePair: SystemTranslationPairStatus]>(initialState: [:])
    private var idlePool: [SystemLanguagePair: [SessionBox]] = [:]

    init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }

    nonisolated func cachedStatus(for pair: SystemLanguagePair) -> SystemTranslationPairStatus? {
        guard isEnabled else { return .unsupported }
        return statusCache.withLock { $0[pair] }
    }

    func warmAvailabilityCache() async {
        guard isEnabled else { return }
        let queried = await batchQueryStatuses(for: SystemLanguagePair.allSupportedQueryPairs) {
            await Self.queryAvailabilityStatus(for: $0)
        }
        statusCache.withLock { cache in
            for (pair, status) in queried { cache[pair] = status }
        }
        for (pair, status) in queried where status != .installed {
            idlePool.removeValue(forKey: pair)
        }
    }

    func refreshPair(_ pair: SystemLanguagePair) async -> SystemTranslationPairStatus {
        guard isEnabled else { return .unsupported }
        let status = await Self.queryAvailabilityStatus(for: pair)
        statusCache.withLock { $0[pair] = status }
        if status != .installed { idlePool.removeValue(forKey: pair) }
        return status
    }

    func translate(
        _ text: String,
        pair: SystemLanguagePair,
        protectMarkdownCode: Bool
    ) async throws -> SystemTranslationResult {
        guard isEnabled else { throw SystemTranslationError.unsupportedPairing(pair) }
        if Task.isCancelled { throw SystemTranslationError.cancelled }

        let box = checkoutSession(for: pair)
        let startedAt = ContinuousClock.now

        do {
            let translated = try await withTaskCancellationHandler {
                try await Self.executeTranslate(text, using: box, protectMarkdownCode: protectMarkdownCode)
            } onCancel: {
                box.session.cancel()
            }
            if Task.isCancelled { throw SystemTranslationError.cancelled }
            var pool = idlePool[pair] ?? []
            if pool.count < Self.maxIdleSessionsPerPair {
                pool.append(box)
                idlePool[pair] = pool
            }
            return SystemTranslationResult(
                text: translated,
                sourceCode: pair.sourceCode,
                targetCode: pair.targetCode,
                elapsedMilliseconds: max(0, (ContinuousClock.now - startedAt).milliseconds)
            )
        } catch let error as SystemTranslationError {
            throw error
        } catch {
            throw mapAndHandleError(error, pair: pair, wasCancelled: Task.isCancelled)
        }
    }

    @available(macOS 26.4, *)
    static func buildProtectedAttributedString(
        for text: String,
        codeRanges: [Range<String.Index>]? = nil
    ) -> AttributedString {
        var attributed = AttributedString(text)
        for range in codeRanges ?? MarkdownProse.codeRanges(in: text, includeIndentedBlocks: false) {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed),
                  lower < upper else { continue }
            attributed[lower..<upper].skipsTranslation = true
        }
        return attributed
    }

    private func checkoutSession(for pair: SystemLanguagePair) -> SessionBox {
        if var pool = idlePool[pair], let reused = pool.popLast() {
            idlePool[pair] = pool.isEmpty ? nil : pool
            return reused
        }
        let source = Locale.Language(identifier: pair.sourceCode)
        let target = Locale.Language(identifier: pair.targetCode)
        if #available(macOS 26.4, *) {
            return SessionBox(AppleTranslationSession(installedSource: source, target: target, preferredStrategy: .lowLatency))
        }
        return SessionBox(AppleTranslationSession(installedSource: source, target: target))
    }

    private func mapAndHandleError(
        _ error: Error,
        pair: SystemLanguagePair,
        wasCancelled: Bool
    ) -> SystemTranslationError {
        if wasCancelled || error is CancellationError { return .cancelled }
        switch error {
        case TranslationError.alreadyCancelled:
            return .cancelled
        case TranslationError.notInstalled:
            statusCache.withLock { $0[pair] = .supportedNotInstalled }
            idlePool.removeValue(forKey: pair)
            return .notInstalled(pair)
        case TranslationError.unsupportedLanguagePairing,
             TranslationError.unsupportedSourceLanguage,
             TranslationError.unsupportedTargetLanguage:
            statusCache.withLock { $0[pair] = .unsupported }
            idlePool.removeValue(forKey: pair)
            return .unsupportedPairing(pair)
        default:
            return .failed(error.localizedDescription)
        }
    }

    private nonisolated static func executeTranslate(
        _ text: String,
        using box: SessionBox,
        protectMarkdownCode: Bool
    ) async throws -> String {
        if #available(macOS 26.4, *), protectMarkdownCode {
            let ranges = MarkdownProse.codeRanges(in: text, includeIndentedBlocks: false)
            if !ranges.isEmpty {
                return try await box.session.translate(buildProtectedAttributedString(for: text, codeRanges: ranges)).targetText
            }
        }
        return try await box.session.translate(text).targetText
    }

    private nonisolated static func queryAvailabilityStatus(for pair: SystemLanguagePair) async -> SystemTranslationPairStatus {
        let availability: LanguageAvailability = if #available(macOS 26.4, *) {
            LanguageAvailability(preferredStrategy: .lowLatency)
        } else {
            LanguageAvailability()
        }
        let status = await availability.status(
            from: Locale.Language(identifier: pair.sourceCode),
            to: Locale.Language(identifier: pair.targetCode)
        )
        switch status {
        case .installed: return .installed
        case .supported: return .supportedNotInstalled
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }
}
