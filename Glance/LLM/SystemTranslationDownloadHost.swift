import SwiftUI
import Translation

struct SystemTranslationDownloadRequest: Equatable, Identifiable, Sendable {
    let id = UUID()
    let pair: SystemLanguagePair
}

struct SystemTranslationDownloadCompletion: Equatable, Sendable {
    let pair: SystemLanguagePair
    let elapsedMilliseconds: Double
    let succeeded: Bool
}

extension View {
    func systemTranslationDownload(
        request: Binding<SystemTranslationDownloadRequest?>,
        onFinished: @escaping @MainActor (SystemTranslationDownloadCompletion) async -> Void
    ) -> some View {
        modifier(SystemTranslationDownloadModifier(request: request, onFinished: onFinished))
    }
}

struct SystemTranslationDownloadState {
    private(set) var activeRequest: SystemTranslationDownloadRequest?
    private(set) var configuration: AppleTranslationSession.Configuration?
    private var generation = 0

    var configurationVersion: Int? { configuration?.version }

    mutating func sync(for next: SystemTranslationDownloadRequest?) {
        guard let next else {
            activeRequest = nil
            return
        }
        guard activeRequest?.id != next.id else { return }
        activeRequest = next
        generation += 1
        let source = Locale.Language(identifier: next.pair.sourceCode)
        let target = Locale.Language(identifier: next.pair.targetCode)
        var nextConfiguration: AppleTranslationSession.Configuration = if #available(macOS 26.4, *) {
            AppleTranslationSession.Configuration(source: source, target: target, preferredStrategy: .lowLatency)
        } else {
            AppleTranslationSession.Configuration(source: source, target: target)
        }
        for _ in 0..<generation { nextConfiguration.invalidate() }
        configuration = nextConfiguration
    }

    @discardableResult
    mutating func finish(_ completed: SystemTranslationDownloadRequest) -> Bool {
        guard activeRequest?.id == completed.id else { return false }
        activeRequest = nil
        return true
    }

    mutating func resetForDisappear() {
        activeRequest = nil
        configuration = nil
    }
}

private struct SystemTranslationDownloadModifier: ViewModifier {
    @Binding var request: SystemTranslationDownloadRequest?
    let onFinished: @MainActor (SystemTranslationDownloadCompletion) async -> Void

    @State private var state = SystemTranslationDownloadState()

    func body(content: Content) -> some View {
        let action = Self.makePrepareAction(
            fetchCurrent: { state.activeRequest },
            onFinish: { current, completion in
                guard state.finish(current) else { return }
                if request?.id == current.id { request = nil }
                await onFinished(completion)
            }
        )
        content
            .onChange(of: request, initial: true) { _, next in state.sync(for: next) }
            .onDisappear {
                state.resetForDisappear()
                if request != nil { request = nil }
            }
            .translationTask(state.configuration, action: action)
    }

    private nonisolated static func makePrepareAction(
        fetchCurrent: @escaping @MainActor () -> SystemTranslationDownloadRequest?,
        onFinish: @escaping @MainActor (SystemTranslationDownloadRequest, SystemTranslationDownloadCompletion) async -> Void
    ) -> (AppleTranslationSession) async -> Void {
        { session in
            guard let current = await fetchCurrent() else { return }
            let startedAt = ContinuousClock.now
            let succeeded: Bool
            do {
                try await session.prepareTranslation()
                succeeded = true
            } catch {
                GlanceLog.translation.notice("本地语言包下载未完成或被取消：pair=\(current.pair.id, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
                succeeded = false
            }
            let elapsed = max(0, (ContinuousClock.now - startedAt).milliseconds)
            await onFinish(current, SystemTranslationDownloadCompletion(pair: current.pair, elapsedMilliseconds: elapsed, succeeded: succeeded))
        }
    }
}
