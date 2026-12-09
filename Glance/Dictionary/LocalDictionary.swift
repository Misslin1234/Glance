import Darwin
import Foundation
import os
import SQLite3

struct LocalDictionary: Sendable {
    static let providerDisplayName = "本地词典"
    static let fullDatabaseFilename = "ecdict-full.sqlite"
    static let shared = LocalDictionary()

    struct Inflection: Equatable, Sendable {
        let lemma: String
        let relation: String
        let note: String
    }

    struct Entry: Equatable, Sendable {
        let headword: String
        let phonetic: String?
        let tags: [String]
        let chineseDefinitions: [String]
        let englishDefinitions: [String]
        let inflection: Inflection?

        var formattedSummary: String {
            var lines = [phonetic.flatMap { $0.isEmpty ? nil : "\(headword) /\($0)/" } ?? headword]
            if let inflection { lines.append(inflection.note) }
            lines.append(contentsOf: chineseDefinitions)
            return lines.joined(separator: "\n")
        }
    }

    enum UnconfiguredMissReason: Equatable, Sendable {
        case unrecordedWord
        case unsupportedInput

        var message: String {
            switch self {
            case .unrecordedWord:
                "本地词典未收录该词，可在设置中下载完整词典或配置翻译服务"
            case .unsupportedInput:
                "本地词典仅支持英文单词与短语查询；翻译长句或解释代码请配置翻译服务"
            }
        }
    }

    static var bundledCoreDatabaseURL: URL? {
        Bundle.main.url(forResource: "ecdict-core", withExtension: "gdict")
            ?? Bundle.main.url(forResource: "ecdict-core", withExtension: "sqlite")
    }

    static func defaultStorageDirectoryURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Glance", isDirectory: true)
    }

    static func defaultFullDatabaseURL() -> URL? {
        defaultStorageDirectoryURL()?.appendingPathComponent(fullDatabaseFilename, isDirectory: false)
    }

    private struct DatabaseFingerprint: Equatable, Sendable {
        let path: String
        let inode: UInt64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let fileSize: Int64
    }

    static let residentCacheCapacity = 128
    private static let idleReleaseDelay: TimeInterval = 60

    private static let exactLookupSQL = """
    SELECT word, phonetic, definition, translation, collins, oxford, tag, exchange
    FROM stardict
    WHERE word = ?1 COLLATE NOCASE
    LIMIT 1;
    """

    private enum Backend {
        case sqlite(db: OpaquePointer, stmt: OpaquePointer)
        case compressed(CompressedCoreDictionary)
    }

    private final class ResidentStore: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var activeFingerprint: DatabaseFingerprint?
        private var backend: Backend?
        private var cache = LRUCache<String, Entry?>(capacity: LocalDictionary.residentCacheCapacity)
        private var idleGeneration: UInt64 = 0

        deinit { closeLocked() }

        func invalidate(path: String) {
            lock.withLock {
                if activeFingerprint?.path == path { closeLocked() }
            }
        }

        func invalidateAll() {
            lock.withLock { closeLocked() }
        }

        func lookup(query: String, fingerprint: DatabaseFingerprint) throws -> Entry? {
            let cacheKey = query.lowercased()
            let (result, generation): (Entry?, UInt64) = try lock.withLock {
                if activeFingerprint != fingerprint || backend == nil {
                    closeLocked()
                    guard openLocked(fingerprint: fingerprint) else { throw SQLiteError() }
                }
                idleGeneration &+= 1
                let gen = idleGeneration
                if let cached = cache.get(cacheKey) { return (cached, gen) }
                guard let backend else {
                    closeLocked()
                    throw SQLiteError()
                }
                do {
                    let entry: Entry? = switch backend {
                    case .sqlite(_, let stmt):
                        try LocalDictionary.executeLookup(query: query) { word in
                            try LocalDictionary.fetchSQLiteRow(for: word, using: stmt)
                        }
                    case .compressed(let archive):
                        try LocalDictionary.executeLookup(query: query) { word in
                            try archive.fetchRow(for: word)
                        }
                    }
                    cache.put(entry, for: cacheKey)
                    return (entry, gen)
                } catch {
                    closeLocked()
                    throw error
                }
            }
            scheduleIdleRelease(expectedGeneration: generation)
            return result
        }

        private func scheduleIdleRelease(expectedGeneration: UInt64) {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + LocalDictionary.idleReleaseDelay) { [weak self] in
                guard let self else { return }
                self.lock.withLock {
                    if self.idleGeneration == expectedGeneration {
                        self.closeLocked()
                    }
                }
            }
        }

        private func openLocked(fingerprint: DatabaseFingerprint) -> Bool {
            if let archive = CompressedCoreDictionary(path: fingerprint.path) {
                self.backend = .compressed(archive)
                self.activeFingerprint = fingerprint
                return true
            }
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
            guard sqlite3_open_v2(fingerprint.path, &handle, flags, nil) == SQLITE_OK, let handle else {
                if let handle { sqlite3_close(handle) }
                return false
            }
            _ = sqlite3_exec(handle, "PRAGMA cache_size = -512;", nil, nil, nil)
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, LocalDictionary.exactLookupSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                if let stmt { sqlite3_finalize(stmt) }
                sqlite3_close(handle)
                return false
            }
            self.backend = .sqlite(db: handle, stmt: stmt)
            self.activeFingerprint = fingerprint
            return true
        }

        private func closeLocked() {
            switch backend {
            case .sqlite(let handle, let stmt):
                sqlite3_finalize(stmt)
                sqlite3_close(handle)
            case .compressed(let archive):
                archive.close()
            case nil:
                break
            }
            backend = nil
            activeFingerprint = nil
            cache.removeAll()
        }
    }

    static func compressedEntryCount(at url: URL) -> Int? {
        CompressedCoreDictionary(path: url.standardizedFileURL.path)?.entryCount
    }

    private static let sqliteMagicHeader = Data("SQLite format 3\0".utf8)
    private static let validationCache = OSAllocatedUnfairLock(
        initialState: [String: (fingerprint: DatabaseFingerprint, isValid: Bool)]()
    )

    private static func fingerprint(for url: URL) -> DatabaseFingerprint? {
        let standardizedPath = url.standardizedFileURL.path
        var info = stat()
        guard stat(standardizedPath, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            validationCache.withLock { _ = $0.removeValue(forKey: standardizedPath) }
            return nil
        }
        return DatabaseFingerprint(
            path: standardizedPath,
            inode: UInt64(info.st_ino),
            modifiedSeconds: info.st_mtimespec.tv_sec,
            modifiedNanoseconds: info.st_mtimespec.tv_nsec,
            fileSize: Int64(info.st_size)
        )
    }

    private static func validatedFingerprint(at url: URL) -> DatabaseFingerprint? {
        guard let fingerprint = fingerprint(for: url) else { return nil }
        let cached = validationCache.withLock { entries -> Bool? in
            guard let entry = entries[fingerprint.path], entry.fingerprint == fingerprint else { return nil }
            return entry.isValid
        }
        if let cached { return cached ? fingerprint : nil }
        let isValid = validateDatabase(at: url)
        validationCache.withLock { $0[fingerprint.path] = (fingerprint, isValid) }
        return isValid ? fingerprint : nil
    }

    static func isValidDatabaseCached(at url: URL) -> Bool {
        validatedFingerprint(at: url) != nil
    }

    static func invalidateValidationCache(for url: URL) {
        let standardizedPath = url.standardizedFileURL.path
        validationCache.withLock { _ = $0.removeValue(forKey: standardizedPath) }
        shared.residentStore.invalidate(path: standardizedPath)
    }

    static func validateDatabase(at url: URL, deepCheck: Bool = false) -> Bool {
        let standardizedPath = url.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: standardizedPath),
              let handle = try? FileHandle(forReadingFrom: url) else {
            validationCache.withLock { _ = $0.removeValue(forKey: standardizedPath) }
            return false
        }
        defer { try? handle.close() }

        func record(_ isValid: Bool) -> Bool {
            if let fp = fingerprint(for: url) {
                validationCache.withLock { $0[fp.path] = (fp, isValid) }
            }
            return isValid
        }

        guard let header = try? handle.read(upToCount: sqliteMagicHeader.count),
              header == sqliteMagicHeader else {
            return record(false)
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(standardizedPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return record(false)
        }
        defer { sqlite3_close(db) }

        if deepCheck {
            var checkStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "PRAGMA quick_check(1);", -1, &checkStmt, nil) == SQLITE_OK,
                  let checkStmt else {
                return record(false)
            }
            defer { sqlite3_finalize(checkStmt) }
            guard sqlite3_step(checkStmt) == SQLITE_ROW,
                  columnText(checkStmt, 0).lowercased() == "ok" else {
                return record(false)
            }
        }

        let sql = "SELECT word, phonetic, definition, translation, collins, oxford, tag, exchange FROM stardict LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return record(false)
        }
        defer { sqlite3_finalize(stmt) }
        return record(sqlite3_step(stmt) == SQLITE_ROW)
    }

    private let coreDatabaseURL: URL?
    private let fullDatabaseURLProvider: @Sendable () -> URL?
    private let residentStore = ResidentStore()

    init(
        coreDatabaseURL: URL? = LocalDictionary.bundledCoreDatabaseURL,
        fullDatabaseURLProvider: @escaping @Sendable () -> URL? = { LocalDictionary.defaultFullDatabaseURL() }
    ) {
        self.coreDatabaseURL = coreDatabaseURL
        self.fullDatabaseURLProvider = fullDatabaseURLProvider
    }

    func lookup(_ rawInput: String) -> Entry? {
        guard let query = Self.normalizeQuery(rawInput) else { return nil }
        if let fullURL = fullDatabaseURLProvider(),
           let fullFingerprint = Self.validatedFingerprint(at: fullURL) {
            do {
                return try residentStore.lookup(query: query, fingerprint: fullFingerprint)
            } catch {
                Self.invalidateValidationCache(for: fullURL)
            }
        }
        guard let coreURL = coreDatabaseURL,
              let coreFingerprint = Self.fingerprint(for: coreURL) else {
            residentStore.invalidateAll()
            return nil
        }
        return try? residentStore.lookup(query: query, fingerprint: coreFingerprint)
    }
}
