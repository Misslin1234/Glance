import CryptoKit
import Foundation
import Observation
import os

@MainActor
@Observable
final class LocalDictionaryCoordinator {
    static let shared = LocalDictionaryCoordinator()
    static let defaultDownloadURL = URL(
        string: "https://github.com/skywind3000/ECDICT/releases/download/1.0.28/ecdict-sqlite-28.zip"
    )!
    /// 可选固定 SHA-256（小写十六进制）；配置后在解压前强制校验下载包完整性。
    static let defaultExpectedSHA256: String? = nil
    static let maxDownloadBytes: Int64 = 300 * 1024 * 1024
    static let maxExtractedBytes: UInt64 = 1024 * 1024 * 1024

    enum State: Equatable, Sendable {
        case bundledCoreReady
        case downloading(progress: Double?)
        case installed(fileSizeBytes: Int64)
        case failed(String)
    }

    struct CardPresentation: Equatable, Sendable {
        let statusTitle: String
        let detailText: String
        var progress: Double? = nil
        var isDownloading: Bool = false
        var errorMessage: String? = nil
        var primaryActionTitle: String? = nil
        var isPrimaryActionDestructive: Bool = false
        var cancelActionTitle: String? = nil
    }

    enum DownloadError: LocalizedError, Equatable, Sendable {
        case httpStatus(Int)
        case downloadTooLarge
        case checksumMismatch
        case invalidDatabase
        case extractionFailed
        case storageUnavailable

        var errorDescription: String? {
            switch self {
            case .httpStatus(let status):
                "下载完整词典失败（HTTP \(status)），请稍后重试。"
            case .downloadTooLarge:
                "下载的词典文件超出安全大小限制，已中止。"
            case .checksumMismatch:
                "下载的词典文件完整性校验未通过，请重试。"
            case .invalidDatabase:
                "下载的词典文件校验未通过，请重试。"
            case .extractionFailed:
                "解压完整词典失败，请重试。"
            case .storageUnavailable:
                "无法访问应用支持目录，请检查磁盘权限后重试。"
            }
        }
    }

    let fullDatabaseURL: URL?
    private let directoryURL: URL?
    private let downloadURL: URL
    private let expectedSHA256: String?
    private let maxDownloadBytes: Int64
    private let maxExtractedBytes: UInt64
    private let session: URLSession
    private let onDictionaryDidChange: () -> Void
    private(set) var state: State = .bundledCoreReady

    private var activeDownloadID: UUID?
    private var activeTask: Task<Void, Never>?

    init(
        directoryURL: URL? = LocalDictionary.defaultStorageDirectoryURL(),
        downloadURL: URL = LocalDictionaryCoordinator.defaultDownloadURL,
        expectedSHA256: String? = LocalDictionaryCoordinator.defaultExpectedSHA256,
        maxDownloadBytes: Int64 = LocalDictionaryCoordinator.maxDownloadBytes,
        maxExtractedBytes: UInt64 = LocalDictionaryCoordinator.maxExtractedBytes,
        session: URLSession = SharedNetworkSession.downloadSession,
        onDictionaryDidChange: @escaping () -> Void = { SessionTranslationCache.shared.removeAll() }
    ) {
        self.directoryURL = directoryURL
        self.downloadURL = downloadURL
        self.expectedSHA256 = expectedSHA256
        self.maxDownloadBytes = maxDownloadBytes
        self.maxExtractedBytes = maxExtractedBytes
        self.session = session
        self.onDictionaryDidChange = onDictionaryDidChange
        self.fullDatabaseURL = directoryURL?.appendingPathComponent(LocalDictionary.fullDatabaseFilename, isDirectory: false)
        refresh()
    }

    var presentation: CardPresentation {
        switch state {
        case .bundledCoreReady:
            return CardPresentation(
                statusTitle: "内置高频词典（已就绪）",
                detailText: "随包内置约 8.5 万高频英文词条与词形变化识别，无需联网即可离线查词；下载完整词典（约 77 万词，约 207 MB）可覆盖生僻词与长尾词组。",
                primaryActionTitle: "下载完整词典"
            )
        case .downloading(let progress):
            let clamped = progress.map { min(max($0, 0.0), 1.0) }
            let title = if let clamped, clamped > 0 {
                "正在下载完整词典（\(Int((clamped * 100).rounded()))%）"
            } else {
                "正在下载完整词典…"
            }
            return CardPresentation(
                statusTitle: title,
                detailText: "下载期间内置高频词典仍可正常查词。",
                progress: clamped,
                isDownloading: true,
                cancelActionTitle: "取消下载"
            )
        case .installed(let fileSizeBytes):
            let sizeText = ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
            return CardPresentation(
                statusTitle: "已安装完整词典（77 万词）",
                detailText: "已占用 \(sizeText)。查词当前优先使用完整词典；删除后将自动回退至内置高频词典。",
                primaryActionTitle: "删除完整词典",
                isPrimaryActionDestructive: true
            )
        case .failed(let message):
            return CardPresentation(
                statusTitle: "内置高频词典（已就绪）",
                detailText: "完整词典尚未安装，当前继续使用内置高频词典。",
                errorMessage: message,
                primaryActionTitle: "重试下载"
            )
        }
    }

    func refresh() {
        guard activeDownloadID == nil else { return }
        if let fullURL = fullDatabaseURL,
           LocalDictionary.isValidDatabaseCached(at: fullURL),
           let fileSize = try? fullURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            state = .installed(fileSizeBytes: Int64(fileSize))
        } else {
            state = .bundledCoreReady
        }
    }

    func startDownload() {
        if case .downloading = state { return }
        guard let directoryURL, let destinationURL = fullDatabaseURL else {
            state = .failed(DownloadError.storageUnavailable.localizedDescription)
            return
        }

        let downloadID = UUID()
        activeDownloadID = downloadID
        state = .downloading(progress: 0)
        Self.sweepStaleStagingDirectories(excluding: downloadID)

        activeTask = Task { [weak self] in
            guard let self else { return }
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("GlanceDictionaryStaging-\(downloadID.uuidString)", isDirectory: true)
            let tempDownloadURL = stagingDir.appendingPathComponent("download.payload", isDirectory: false)
            defer { try? FileManager.default.removeItem(at: stagingDir) }

            let delegate = DownloadProgressDelegate(maxBytes: self.maxDownloadBytes) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.activeDownloadID == downloadID else { return }
                    self.state = .downloading(progress: progress)
                }
            }

            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

                var request = URLRequest(url: self.downloadURL)
                request.httpMethod = "GET"
                let downloadedURL: URL
                let response: URLResponse
                do {
                    (downloadedURL, response) = try await self.session.download(for: request, delegate: delegate)
                } catch {
                    if let httpError = delegate.httpError { throw httpError }
                    throw error
                }
                defer { try? FileManager.default.removeItem(at: downloadedURL) }

                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw DownloadError.httpStatus(http.statusCode)
                }
                let actualSize = (try? downloadedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                if let actualSize, actualSize > self.maxDownloadBytes {
                    throw DownloadError.downloadTooLarge
                }
                if let expectedLength = Self.expectedContentLength(from: response),
                   let actualSize,
                   actualSize < expectedLength {
                    throw URLError(.networkConnectionLost)
                }
                try FileManager.default.moveItem(at: downloadedURL, to: tempDownloadURL)

                guard self.activeDownloadID == downloadID, !Task.isCancelled else { return }
                let candidateSQLiteURL = try await Self.prepareCandidateDatabase(
                    downloadedFileURL: tempDownloadURL,
                    stagingDirectoryURL: stagingDir,
                    expectedSHA256: self.expectedSHA256,
                    maxExtractedBytes: self.maxExtractedBytes
                )

                guard self.activeDownloadID == downloadID, !Task.isCancelled else { return }
                let commitTask = Task.detached(priority: .userInitiated) {
                    try Self.commitCandidateDatabase(
                        from: candidateSQLiteURL,
                        destinationDirectoryURL: directoryURL,
                        destinationFileURL: destinationURL,
                        isCancelled: { Task.isCancelled }
                    )
                }
                let installedSize = try await withTaskCancellationHandler {
                    try await commitTask.value
                } onCancel: {
                    commitTask.cancel()
                }
                guard self.activeDownloadID == downloadID, !Task.isCancelled else {
                    LocalDictionary.invalidateValidationCache(for: destinationURL)
                    return
                }
                LocalDictionary.invalidateValidationCache(for: destinationURL)
                self.activeDownloadID = nil
                self.activeTask = nil
                self.state = .installed(fileSizeBytes: installedSize)
                self.onDictionaryDidChange()
                GlanceLog.dictionary.notice("full dictionary installed bytes=\(installedSize, privacy: .public)")
            } catch {
                guard self.activeDownloadID == downloadID else { return }
                self.activeDownloadID = nil
                self.activeTask = nil
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    self.refresh()
                } else {
                    let message = Self.readableErrorMessage(for: error)
                    GlanceLog.dictionary.error("dictionary download failed: \(message, privacy: .public)")
                    self.state = .failed(message)
                }
            }
        }
    }

    func cancelDownload() {
        guard activeDownloadID != nil else { return }
        activeDownloadID = nil
        activeTask?.cancel()
        activeTask = nil
        refresh()
    }

    func deleteInstalledDictionary() {
        activeDownloadID = nil
        activeTask?.cancel()
        activeTask = nil
        if let fullURL = fullDatabaseURL {
            do {
                try FileManager.default.removeItem(at: fullURL)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
            } catch {
                LocalDictionary.invalidateValidationCache(for: fullURL)
                GlanceLog.dictionary.error("delete dictionary failed: \(error.localizedDescription, privacy: .public)")
                state = .failed("删除完整词典失败：\(error.localizedDescription)")
                return
            }
            LocalDictionary.invalidateValidationCache(for: fullURL)
        }
        state = .bundledCoreReady
        onDictionaryDidChange()
        GlanceLog.dictionary.notice("full dictionary removed; fell back to bundled core")
    }

    func performPrimaryAction() {
        switch state {
        case .bundledCoreReady, .failed:
            startDownload()
        case .installed:
            deleteInstalledDictionary()
        case .downloading:
            break
        }
    }

    private nonisolated static let zipMagicHeader = Data([0x50, 0x4B, 0x03, 0x04])

    fileprivate nonisolated static func expectedContentLength(from response: URLResponse?) -> Int64? {
        if let http = response as? HTTPURLResponse,
           let header = http.value(forHTTPHeaderField: "Content-Length"),
           let parsed = Int64(header),
           parsed > 0 {
            return parsed
        }
        if let response, response.expectedContentLength > 0 {
            return response.expectedContentLength
        }
        return nil
    }

    nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func validateZipBounds(at zipURL: URL, maxExtractedBytes: UInt64) throws {
        let handle = try FileHandle(forReadingFrom: zipURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw DownloadError.extractionFailed }

        let tailSize = min(fileSize, UInt64(65_557))
        try handle.seek(toOffset: fileSize - tailSize)
        guard let tail = try handle.read(upToCount: Int(tailSize)), tail.count >= 22 else {
            throw DownloadError.extractionFailed
        }
        let bytes = Array(tail)
        var eocdIndex: Int?
        for i in stride(from: bytes.count - 22, through: 0, by: -1) {
            if bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
                eocdIndex = i
                break
            }
        }
        guard let eocd = eocdIndex else { throw DownloadError.extractionFailed }
        func readUInt16(_ buf: [UInt8], at idx: Int) -> UInt16 {
            UInt16(buf[idx]) | (UInt16(buf[idx + 1]) << 8)
        }
        func readUInt32(_ buf: [UInt8], at idx: Int) -> UInt32 {
            UInt32(buf[idx]) | (UInt32(buf[idx + 1]) << 8)
                | (UInt32(buf[idx + 2]) << 16) | (UInt32(buf[idx + 3]) << 24)
        }

        let cdSize = UInt64(readUInt32(bytes, at: eocd + 12))
        let cdOffset = UInt64(readUInt32(bytes, at: eocd + 16))
        guard cdSize > 0, cdSize <= 64 * 1024 * 1024, cdOffset <= fileSize, cdSize <= fileSize - cdOffset else {
            throw DownloadError.extractionFailed
        }
        try handle.seek(toOffset: cdOffset)
        guard let cdData = try handle.read(upToCount: Int(cdSize)), UInt64(cdData.count) == cdSize else {
            throw DownloadError.extractionFailed
        }
        let cd = Array(cdData)
        var cursor = 0
        var totalUncompressed: UInt64 = 0
        while cursor < cd.count {
            guard cursor + 46 <= cd.count,
                  cd[cursor] == 0x50, cd[cursor + 1] == 0x4B, cd[cursor + 2] == 0x01, cd[cursor + 3] == 0x02 else {
                throw DownloadError.extractionFailed
            }
            let uncompressed = readUInt32(cd, at: cursor + 24)
            guard uncompressed != 0xFFFF_FFFF else { throw DownloadError.downloadTooLarge }
            let nameLen = Int(readUInt16(cd, at: cursor + 28))
            let extraLen = Int(readUInt16(cd, at: cursor + 30))
            let commentLen = Int(readUInt16(cd, at: cursor + 32))
            let headerEnd = cursor + 46
            guard headerEnd + nameLen + extraLen + commentLen <= cd.count else {
                throw DownloadError.extractionFailed
            }
            let entryName = String(decoding: cd[headerEnd..<(headerEnd + nameLen)], as: UTF8.self)
            if entryName.hasPrefix("/") || entryName.split(separator: "/").contains("..") {
                throw DownloadError.extractionFailed
            }
            let (nextTotal, overflow) = totalUncompressed.addingReportingOverflow(UInt64(uncompressed))
            guard !overflow, nextTotal <= maxExtractedBytes else {
                throw DownloadError.downloadTooLarge
            }
            totalUncompressed = nextTotal
            cursor = headerEnd + nameLen + extraLen + commentLen
        }
    }

    private nonisolated static func prepareCandidateDatabase(
        downloadedFileURL: URL,
        stagingDirectoryURL: URL,
        expectedSHA256: String?,
        maxExtractedBytes: UInt64
    ) async throws -> URL {
        try Task.checkCancellation()
        if let expectedSHA256 = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !expectedSHA256.isEmpty {
            let actual = try sha256Hex(of: downloadedFileURL)
            guard actual == expectedSHA256 else { throw DownloadError.checksumMismatch }
        }
        let candidateSQLiteURL: URL
        if try isZipFile(at: downloadedFileURL) {
            try validateZipBounds(at: downloadedFileURL, maxExtractedBytes: maxExtractedBytes)
            let extractDir = stagingDirectoryURL.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try await extractZipArchive(at: downloadedFileURL, to: extractDir)
            guard let extractedDB = findValidSQLiteFile(in: extractDir) else {
                throw DownloadError.invalidDatabase
            }
            candidateSQLiteURL = extractedDB
        } else {
            guard LocalDictionary.validateDatabase(at: downloadedFileURL, deepCheck: true) else {
                throw DownloadError.invalidDatabase
            }
            candidateSQLiteURL = downloadedFileURL
        }
        try Task.checkCancellation()
        return candidateSQLiteURL
    }

    private nonisolated static func sweepStaleStagingDirectories(excluding activeDownloadID: UUID) {
        let activeName = "GlanceDictionaryStaging-\(activeDownloadID.uuidString)"
        let tempDir = FileManager.default.temporaryDirectory
        Task.detached(priority: .utility) {
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: tempDir,
                includingPropertiesForKeys: nil
            ) else { return }
            for item in items where item.lastPathComponent.hasPrefix("GlanceDictionaryStaging-") && item.lastPathComponent != activeName {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }

    nonisolated static func commitCandidateDatabase(
        from candidateSQLiteURL: URL,
        destinationDirectoryURL: URL,
        destinationFileURL: URL,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> Int64 {
        if isCancelled() { throw CancellationError() }
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectoryURL, withIntermediateDirectories: true)

        let sameVolumeTempURL = destinationDirectoryURL.appendingPathComponent(
            ".\(LocalDictionary.fullDatabaseFilename).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        defer { try? fm.removeItem(at: sameVolumeTempURL) }
        try fm.copyItem(at: candidateSQLiteURL, to: sameVolumeTempURL)

        if isCancelled() { throw CancellationError() }
        if fm.fileExists(atPath: destinationFileURL.path) {
            _ = try fm.replaceItemAt(destinationFileURL, withItemAt: sameVolumeTempURL)
        } else {
            try fm.moveItem(at: sameVolumeTempURL, to: destinationFileURL)
        }

        let values = try destinationFileURL.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values.fileSize ?? 0)
    }

    private nonisolated static func isZipFile(at url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: zipMagicHeader.count) == zipMagicHeader
    }

    private nonisolated static func extractZipArchive(at zipURL: URL, to destinationDir: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zipURL.path, destinationDir.path]
        let gate = OSAllocatedUnfairLock(initialState: (started: false, cancelled: false))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let canStart = gate.withLock { state -> Bool in
                    guard !state.cancelled else { return false }
                    state.started = true
                    return true
                }
                guard canStart else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                process.terminationHandler = { terminated in
                    if gate.withLock({ $0.cancelled }) {
                        continuation.resume(throwing: CancellationError())
                    } else if terminated.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: DownloadError.extractionFailed)
                    }
                }
                do {
                    try process.run()
                    if gate.withLock({ $0.cancelled }), process.isRunning {
                        process.terminate()
                    }
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
            try Task.checkCancellation()
        } onCancel: {
            let shouldTerminate = gate.withLock { state -> Bool in
                state.cancelled = true
                return state.started
            }
            if shouldTerminate, process.isRunning {
                process.terminate()
            }
        }
    }

    private nonisolated static func findValidSQLiteFile(in directoryURL: URL) -> URL? {
        let canonicalRoot = directoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                continue
            }
            let resolvedPath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolvedPath.hasPrefix(rootPrefix) else { continue }
            if LocalDictionary.validateDatabase(at: fileURL, deepCheck: true) {
                return fileURL
            }
        }
        return nil
    }

    private static func readableErrorMessage(for error: Error) -> String {
        if let downloadError = error as? DownloadError, let description = downloadError.errorDescription {
            return description
        }
        if let urlError = error as? URLError {
            return "下载完整词典失败：\(urlError.readableMessage)"
        }
        return "下载完整词典失败：\(error.localizedDescription)"
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct State {
        var lastProgress: Double = -1
        var lastReportedAt: ContinuousClock.Instant?
        var reportedIndeterminate = false
        var httpError: LocalDictionaryCoordinator.DownloadError?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let maxBytes: Int64
    private let onProgress: @Sendable (Double?) -> Void

    init(maxBytes: Int64, onProgress: @escaping @Sendable (Double?) -> Void) {
        self.maxBytes = maxBytes
        self.onProgress = onProgress
    }

    var httpError: LocalDictionaryCoordinator.DownloadError? {
        state.withLock { $0.httpError }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            state.withLock { $0.httpError = .httpStatus(http.statusCode) }
            downloadTask.cancel()
            return
        }
        let expected = totalBytesExpectedToWrite > 0
            ? totalBytesExpectedToWrite
            : LocalDictionaryCoordinator.expectedContentLength(from: downloadTask.response) ?? -1
        if totalBytesWritten > maxBytes || (expected > 0 && expected > maxBytes) {
            state.withLock { $0.httpError = .downloadTooLarge }
            downloadTask.cancel()
            return
        }
        let progress: Double? = expected > 0 ? min(max(Double(totalBytesWritten) / Double(expected), 0), 1) : nil
        let now = ContinuousClock.now
        let shouldEmit = state.withLock { s -> Bool in
            guard let progress else {
                guard !s.reportedIndeterminate else { return false }
                s.reportedIndeterminate = true
                return true
            }
            if progress >= 1 {
                guard s.lastProgress < 1 else { return false }
                s.lastProgress = 1
                s.lastReportedAt = now
                return true
            }
            guard s.lastProgress < 0
                || progress - s.lastProgress >= 0.01
                || (s.lastReportedAt.map { now - $0 >= .milliseconds(50) } ?? true) else {
                return false
            }
            s.lastProgress = progress
            s.lastReportedAt = now
            return true
        }
        if shouldEmit { onProgress(progress) }
    }
}
