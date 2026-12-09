import Foundation

@MainActor
protocol ConnectionPreWarmPort {
    func preWarm()
}

@MainActor
final class ConnectionPreWarmer: ConnectionPreWarmPort {
    static let throttleWindow: TimeInterval = 30

    let session: URLSession
    private let settings: () -> LLMSettings
    private var lastWarmedAt: [String: ContinuousClock.Instant] = [:]

    init(session: URLSession = SharedNetworkSession.shared, settings: @escaping () -> LLMSettings) {
        self.session = session
        self.settings = settings
    }

    func preWarm() {
        let snapshot = settings()
        guard snapshot.hasUsableService,
              let root = Self.hostRoot(of: snapshot.trimmedBaseURL) else { return }
        let key = root.absoluteString
        let now = ContinuousClock.now
        if let last = lastWarmedAt[key], now < last + .seconds(Self.throttleWindow) { return }
        lastWarmedAt[key] = now
        var request = URLRequest(url: root)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        let session = session
        Task.detached(priority: .utility) { _ = try? await session.data(for: request) }
    }

    private static func hostRoot(of baseURL: String) -> URL? {
        guard let origin = ProviderOrigin(baseURL: baseURL),
              let parsed = URLComponents(string: baseURL) else { return nil }
        var components = URLComponents()
        components.scheme = origin.scheme
        components.host = origin.host
        components.port = parsed.port
        return components.url
    }
}
