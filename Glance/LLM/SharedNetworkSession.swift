import Foundation

enum SharedNetworkSession {
    private static let llmRedirectDelegate = SameOriginRedirectDelegate()
    private static let httpsDownloadDelegate = HTTPSOnlyRedirectDelegate()

    static func makeEphemeralConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return configuration
    }

    static let shared: URLSession = URLSession(
        configuration: makeEphemeralConfiguration(),
        delegate: llmRedirectDelegate,
        delegateQueue: nil
    )

    static let downloadSession: URLSession = URLSession(
        configuration: makeEphemeralConfiguration(),
        delegate: httpsDownloadDelegate,
        delegateQueue: nil
    )

    static func shouldAllowSameOriginRedirect(originalURL: URL?, nextURL: URL?) -> Bool {
        guard let originalURL, let nextURL,
              let origScheme = originalURL.scheme?.lowercased(),
              let nextScheme = nextURL.scheme?.lowercased(),
              origScheme == nextScheme,
              let origHost = originalURL.host?.lowercased(),
              let nextHost = nextURL.host?.lowercased(),
              origHost == nextHost else {
            return false
        }
        let origPort = originalURL.port ?? (origScheme == "https" ? 443 : 80)
        let nextPort = nextURL.port ?? (nextScheme == "https" ? 443 : 80)
        return origPort == nextPort
    }

    static func shouldAllowHTTPSDownloadRedirect(originalURL: URL?, nextURL: URL?) -> Bool {
        guard let nextURL, let nextScheme = nextURL.scheme?.lowercased() else { return false }
        if originalURL?.scheme?.lowercased() == "https" {
            return nextScheme == "https"
        }
        return nextScheme == "https" || nextScheme == "http"
    }

    static func purgeLegacyDiskCache(
        bundleID: String? = Bundle.main.bundleIdentifier,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        guard let bundleID else { return }
        for path in ["Library/Caches/\(bundleID)", "Library/HTTPStorages/\(bundleID)"] {
            try? FileManager.default.removeItem(at: home.appending(path: path))
        }
    }
}

private final class SameOriginRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let allowed = SharedNetworkSession.shouldAllowSameOriginRedirect(
            originalURL: task.originalRequest?.url,
            nextURL: request.url
        )
        completionHandler(allowed ? request : nil)
    }
}

private final class HTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let allowed = SharedNetworkSession.shouldAllowHTTPSDownloadRedirect(
            originalURL: task.originalRequest?.url,
            nextURL: request.url
        )
        completionHandler(allowed ? request : nil)
    }
}
