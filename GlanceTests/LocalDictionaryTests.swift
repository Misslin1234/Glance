import SQLite3
import XCTest
@testable import Glance

final class LocalDictionaryTests: XCTestCase {
    override func tearDown() {
        URLProtocolStub.reset()
        super.tearDown()
    }

    func testBundledCoreDatabaseExistsAndStaysUnderTenMegabytes() throws {
        let url = try XCTUnwrap(LocalDictionary.bundledCoreDatabaseURL, "App bundle 应内置 ecdict-core.gdict")
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        let fileSize = try XCTUnwrap(values.fileSize)
        XCTAssertGreaterThan(fileSize, 100_000)
        XCTAssertLessThan(fileSize, 5 * 1024 * 1024, "内置压缩核心词库体积必须小于 5 MB")

        let rowCount = try XCTUnwrap(LocalDictionary.compressedEntryCount(at: url))
        XCTAssertTrue(
            (80_000...95_000).contains(rowCount),
            "内置核心词库应包含 80,000–95,000 条高频词条与词形变化还原记录，实际：\(rowCount)"
        )
    }

    func testExactLookupNormalizesCaseWhitespaceAndEdgePunctuation() throws {
        let dictionary = LocalDictionary.shared

        let entry = try XCTUnwrap(dictionary.lookup("  APPLE! "))
        XCTAssertEqual(entry.headword.lowercased(), "apple")
        XCTAssertNotNil(entry.phonetic)
        XCTAssertFalse(entry.chineseDefinitions.isEmpty)
        XCTAssertTrue(entry.chineseDefinitions.joined(separator: "\n").contains("苹果"))
        XCTAssertFalse(entry.englishDefinitions.isEmpty)
        XCTAssertTrue(entry.tags.contains("中考"))
        XCTAssertNil(entry.inflection)
    }

    func testPhraseLookupSupportsMultiWordExpressions() throws {
        let dictionary = LocalDictionary.shared

        let runOut = try XCTUnwrap(dictionary.lookup("run out"))
        XCTAssertEqual(runOut.headword.lowercased(), "run out")
        XCTAssertFalse(runOut.chineseDefinitions.isEmpty)

        let takeOff = try XCTUnwrap(dictionary.lookup("Take off"))
        XCTAssertEqual(takeOff.headword.lowercased(), "take off")
        XCTAssertFalse(takeOff.chineseDefinitions.isEmpty)

        XCTAssertNil(dictionary.lookup("ran out"), "多词短语仅匹配精确词条，不对首词做变形拼接回退")
    }

    func testInflectionLookupResolvesLemmaDefinitionsAndRelationNote() throws {
        let dictionary = LocalDictionary.shared

        let went = try XCTUnwrap(dictionary.lookup("went"))
        XCTAssertEqual(went.inflection?.lemma, "go")
        XCTAssertEqual(went.inflection?.relation, "过去式")
        XCTAssertEqual(went.inflection?.note, "went 是 go 的过去式")
        XCTAssertFalse(went.chineseDefinitions.isEmpty)
        XCTAssertFalse(went.tags.isEmpty)

        let running = try XCTUnwrap(dictionary.lookup("running"))
        XCTAssertEqual(running.inflection?.lemma, "run")
        XCTAssertEqual(running.inflection?.relation, "现在分词")
        XCTAssertEqual(running.inflection?.note, "running 是 run 的现在分词")
        XCTAssertFalse(running.chineseDefinitions.isEmpty)

        let children = try XCTUnwrap(dictionary.lookup("children"))
        XCTAssertEqual(children.inflection?.lemma, "child")
        XCTAssertEqual(children.inflection?.relation, "复数")
        XCTAssertEqual(children.inflection?.note, "children 是 child 的复数")
        XCTAssertFalse(children.chineseDefinitions.isEmpty)

        let better = try XCTUnwrap(dictionary.lookup("better"))
        XCTAssertEqual(better.inflection?.lemma, "good")
        XCTAssertTrue(better.inflection?.relation.contains("比较级") == true)

        let best = try XCTUnwrap(dictionary.lookup("best"))
        XCTAssertEqual(best.inflection?.lemma, "good")
        XCTAssertTrue(best.inflection?.relation.contains("最高级") == true)

        let goes = try XCTUnwrap(dictionary.lookup("goes"))
        XCTAssertEqual(goes.inflection?.lemma, "go")
        XCTAssertEqual(goes.inflection?.relation, "第三人称单数")
        XCTAssertEqual(goes.inflection?.note, "goes 是 go 的第三人称单数")

        let perceived = try XCTUnwrap(dictionary.lookup("perceived"))
        XCTAssertEqual(perceived.inflection?.lemma, "perceive")
        XCTAssertEqual(perceived.inflection?.relation, "过去式、过去分词")
        XCTAssertEqual(perceived.inflection?.note, "perceived 是 perceive 的过去式、过去分词")
        XCTAssertFalse(perceived.chineseDefinitions.isEmpty)

        for (inflected, expectedLemma) in [
            ("learnt", "learn"),
            ("dreamt", "dream"),
            ("spilt", "spill"),
            ("spoilt", "spoil"),
        ] {
            let entry = try XCTUnwrap(dictionary.lookup(inflected), "内置核心词库应包含 0:<lemma> 变形词 \(inflected)")
            XCTAssertEqual(entry.inflection?.lemma, expectedLemma)
            XCTAssertFalse(entry.chineseDefinitions.isEmpty)
        }

        let leaves = try XCTUnwrap(dictionary.lookup("leaves"))
        XCTAssertEqual(leaves.inflection?.lemma, "leaf")
        XCTAssertEqual(leaves.inflection?.relation, "复数")
        XCTAssertEqual(leaves.inflection?.note, "leaves 是 leaf 的复数")

        for (pastWord, expectedLemma) in [
            ("ate", "eat"),
            ("broke", "break"),
            ("fell", "fall"),
            ("froze", "freeze"),
            ("stole", "steal"),
        ] {
            let entry = try XCTUnwrap(dictionary.lookup(pastWord))
            XCTAssertEqual(entry.inflection?.lemma, expectedLemma)
            XCTAssertEqual(entry.inflection?.relation, "过去式", "\(pastWord) 仅是 \(expectedLemma) 的过去式，不应误标为过去分词")
            XCTAssertEqual(entry.inflection?.note, "\(pastWord) 是 \(expectedLemma) 的过去式")
        }

        for (participialWord, expectedLemma) in [
            ("amazed", "amaze"),
            ("annoyed", "annoy"),
            ("bored", "bore"),
            ("astonished", "astonish"),
        ] {
            let entry = try XCTUnwrap(dictionary.lookup(participialWord))
            XCTAssertEqual(entry.inflection?.lemma, expectedLemma, "\(participialWord) 应还原到动词词头 \(expectedLemma)")
            XCTAssertEqual(entry.inflection?.relation, "过去式、过去分词")
        }
    }

    func testLookupSupportsCurlyApostrophesPossessivePhrasesAndPluralAcronyms() throws {
        let dictionary = LocalDictionary.shared

        let dont = try XCTUnwrap(dictionary.lookup("don’t"))
        XCTAssertEqual(dont.headword.lowercased(), "don't")
        XCTAssertFalse(dont.chineseDefinitions.isEmpty)

        let achillesStraight = try XCTUnwrap(dictionary.lookup("Achilles' heel"))
        XCTAssertEqual(achillesStraight.headword.lowercased(), "achilles' heel")
        let achillesCurly = try XCTUnwrap(dictionary.lookup("Achilles’ heel"))
        XCTAssertEqual(achillesCurly.headword.lowercased(), "achilles' heel")

        let buyersMarket = try XCTUnwrap(dictionary.lookup("buyers' market"))
        XCTAssertEqual(buyersMarket.headword.lowercased(), "buyers' market")

        for acronymPlural in ["TVs", "CDs", "VIPs", "CEOs"] {
            let entry = try XCTUnwrap(dictionary.lookup(acronymPlural), "\(acronymPlural) 不应被误判为代码标识符而拒查")
            XCTAssertFalse(entry.chineseDefinitions.isEmpty)
        }
    }

    func testDanglingExchangeLemmaPointerIsIgnoredWithoutEmittingBogusInflectionNote() throws {
        let dictionary = LocalDictionary.shared

        let banter = try XCTUnwrap(dictionary.lookup("banter"))
        XCTAssertEqual(banter.headword, "banter")
        XCTAssertNil(banter.inflection, "banter 上指向不存在词头 bant 的 0:bant 悬空指针不得产出错误变形说明")
        XCTAssertFalse(banter.chineseDefinitions.isEmpty)
    }

    func testTagsMapExamLabelsOxfordAndCollinsStars() throws {
        let dictionary = LocalDictionary.shared
        let absorb = try XCTUnwrap(dictionary.lookup("absorb"))
        XCTAssertTrue(absorb.tags.contains("牛津核心"))
        XCTAssertTrue(absorb.tags.contains("柯林斯 ★★"))
        XCTAssertTrue(absorb.tags.contains("高考"))
        XCTAssertTrue(absorb.tags.contains("四级"))
        XCTAssertTrue(absorb.tags.contains("六级"))
        XCTAssertTrue(absorb.tags.contains("考研"))
        XCTAssertTrue(absorb.tags.contains("托福"))
        XCTAssertTrue(absorb.tags.contains("雅思"))
        XCTAssertTrue(absorb.tags.contains("GRE"))
    }

    func testUnconfiguredMissReasonDistinguishesUnrecordedWordFromSentenceOrCode() {
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: "zyxwvutsrq"),
            .unrecordedWord
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: "zyxwvutsrq").message,
            "本地词典未收录该词，可在设置中下载完整词典或配置翻译服务"
        )

        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: "Thank you."),
            .unsupportedInput
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: "hello world today"),
            .unsupportedInput
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: "Wait?"),
            .unsupportedInput
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: "useLayoutEffect"),
            .unsupportedInput
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: "This is a full sentence that needs translation."),
            .unsupportedInput
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: "将这段中文翻译成英文"),
            .unsupportedInput
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(
                for: "apple",
                action: .custom(CustomActionConfig(name: "词源", prompt: "解释词源"))
            ),
            .unsupportedInput
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: "useLayoutEffect").message,
            "本地词典仅支持英文单词与短语查询；翻译长句或解释代码请配置翻译服务"
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: String(repeating: "a", count: 40)),
            .unrecordedWord
        )
        XCTAssertEqual(
            LocalDictionary.unconfiguredMissReason(for: String(repeating: "a", count: 41)),
            .unsupportedInput,
            "超过 40 字符的输入不应归为可查词单词"
        )
    }

    func testFullDatabaseTakesPrecedenceAndFallsBackToBundledCoreWhenMissing() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalDictionaryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fullDBURL = tempDir.appendingPathComponent("ecdict-full.sqlite")
        try Self.createCustomDatabase(
            at: fullDBURL,
            word: "hyperquux",
            phonetic: "ˈhaɪpəkwʌks",
            definition: "n. a synthetic test term",
            translation: "n. 超测试词",
            collins: 4,
            oxford: 1,
            tag: "gre",
            exchange: ""
        )

        let dictionaryWithFull = LocalDictionary(
            coreDatabaseURL: LocalDictionary.bundledCoreDatabaseURL,
            fullDatabaseURLProvider: { fullDBURL }
        )
        let customHit = try XCTUnwrap(dictionaryWithFull.lookup("hyperquux"))
        XCTAssertEqual(customHit.headword, "hyperquux")
        XCTAssertEqual(customHit.chineseDefinitions, ["n. 超测试词"])
        XCTAssertTrue(customHit.tags.contains("GRE"))
        XCTAssertNil(
            dictionaryWithFull.lookup("apple"),
            "完整词库有效时作为唯一权威词源，未命中词条不再重复打开内置核心词库"
        )

        // Removing the full database seamlessly falls back to bundled core database
        try FileManager.default.removeItem(at: fullDBURL)
        XCTAssertNil(dictionaryWithFull.lookup("hyperquux"))
        XCTAssertNotNil(dictionaryWithFull.lookup("apple"))
    }

    func testDualTierRoutingValidatesFullDatabaseResolvesInflectionsAndIgnoresCorruptedFile() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalDictionaryTierTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fullDBURL = tempDir.appendingPathComponent(LocalDictionary.fullDatabaseFilename)
        let dictionary = LocalDictionary(fullDatabaseURLProvider: { fullDBURL })

        // 1. Corrupted non-SQLite file is rejected and falls back to bundled core
        try Data("corrupted-not-sqlite".utf8).write(to: fullDBURL)
        XCTAssertFalse(LocalDictionary.validateDatabase(at: fullDBURL))
        XCTAssertNotNil(dictionary.lookup("apple"))

        // 2. SQLite file without `stardict` table is rejected and falls back to bundled core
        try FileManager.default.removeItem(at: fullDBURL)
        try Self.createDatabaseWithoutStardictTable(at: fullDBURL)
        XCTAssertFalse(LocalDictionary.validateDatabase(at: fullDBURL))
        XCTAssertNotNil(dictionary.lookup("apple"))

        // 3. Valid full database takes precedence over bundled core and resolves lemma-only exchange inflections
        try FileManager.default.removeItem(at: fullDBURL)
        try Self.createCustomDatabase(
            at: fullDBURL,
            rows: [
                (
                    word: "apple",
                    phonetic: "ˈæp.əl",
                    definition: "n. full dictionary apple sense",
                    translation: "n. 苹果（完整词库释义）",
                    collins: 5,
                    oxford: 1,
                    tag: "zk gk",
                    exchange: "s:apples"
                ),
                (
                    word: "hyperverb",
                    phonetic: "ˈhaɪpəvɜːb",
                    definition: "v. to perform a hyper action",
                    translation: "v. 执行超动作",
                    collins: 3,
                    oxford: 0,
                    tag: "gre",
                    exchange: "p:hyperverbed/d:hyperverbed/i:hyperverbing/3:hyperverbs"
                ),
            ]
        )

        XCTAssertTrue(LocalDictionary.validateDatabase(at: fullDBURL))

        let appleEntry = try XCTUnwrap(dictionary.lookup("apple"))
        XCTAssertEqual(appleEntry.chineseDefinitions, ["n. 苹果（完整词库释义）"])

        let inflectedEntry = try XCTUnwrap(dictionary.lookup("hyperverbed"))
        XCTAssertEqual(inflectedEntry.inflection?.lemma, "hyperverb")
        XCTAssertEqual(inflectedEntry.inflection?.relation, "过去式、过去分词")
        XCTAssertEqual(inflectedEntry.inflection?.note, "hyperverbed 是 hyperverb 的过去式、过去分词")
        XCTAssertEqual(inflectedEntry.chineseDefinitions, ["v. 执行超动作"])
    }

    @MainActor
    func testDownloadCoordinatorInstallsRawAndZipFullDictionaryReportsProgressAndSupportsDeletion() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalDictionaryDownloadTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceSQLiteURL = tempDir.appendingPathComponent("source-full.sqlite")
        try Self.createCustomDatabase(
            at: sourceSQLiteURL,
            word: "hyperquux",
            phonetic: "ˈhaɪpəkwʌks",
            definition: "n. a synthetic test term",
            translation: "n. 超测试词",
            collins: 4,
            oxford: 1,
            tag: "gre",
            exchange: ""
        )
        let sqliteData = try Data(contentsOf: sourceSQLiteURL)
        try FileManager.default.removeItem(at: sourceSQLiteURL)

        let installDir = tempDir.appendingPathComponent("Glance", isDirectory: true)
        let coordinator = LocalDictionaryCoordinator(
            directoryURL: installDir,
            downloadURL: URL(string: "https://unit.test/ecdict-full.sqlite")!,
            session: URLProtocolStub.makeSession()
        )
        let fullDBURL = coordinator.fullDatabaseURL
        let dictionary = LocalDictionary(fullDatabaseURLProvider: { fullDBURL })

        XCTAssertEqual(coordinator.state, .bundledCoreReady)
        XCTAssertEqual(coordinator.presentation.statusTitle, "内置高频词典（已就绪）")
        XCTAssertEqual(coordinator.presentation.primaryActionTitle, "下载完整词典")
        XCTAssertNil(dictionary.lookup("hyperquux"))
        XCTAssertNotNil(dictionary.lookup("apple"))

        let midpoint = sqliteData.count / 2
        let chunk1 = sqliteData.prefix(midpoint)
        let chunk2 = sqliteData.suffix(from: midpoint)
        let gate = URLProtocolStub.ResponseGate()
        URLProtocolStub.install(
            .init(
                status: 200,
                headers: ["Content-Length": "\(sqliteData.count)"],
                chunks: [Data(chunk1), Data(chunk2)],
                responseGate: gate
            )
        )

        coordinator.startDownload()
        XCTAssertEqual(coordinator.state, .downloading(progress: 0))
        XCTAssertTrue(coordinator.presentation.isDownloading)
        XCTAssertEqual(coordinator.presentation.cancelActionTitle, "取消下载")
        XCTAssertNotNil(dictionary.lookup("apple"))

        await waitUntil { gate.pendingCount == 1 }
        gate.release()

        await waitUntil {
            if case .installed = coordinator.state { return true }
            return false
        }

        XCTAssertEqual(coordinator.state, .installed(fileSizeBytes: Int64(sqliteData.count)))
        XCTAssertEqual(coordinator.presentation.statusTitle, "已安装完整词典（77 万词）")
        XCTAssertEqual(coordinator.presentation.primaryActionTitle, "删除完整词典")
        XCTAssertTrue(coordinator.presentation.isPrimaryActionDestructive)

        let installedHit = try XCTUnwrap(dictionary.lookup("hyperquux"))
        XCTAssertEqual(installedHit.chineseDefinitions, ["n. 超测试词"])

        coordinator.deleteInstalledDictionary()
        XCTAssertEqual(coordinator.state, .bundledCoreReady)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: installDir.appendingPathComponent(LocalDictionary.fullDatabaseFilename).path
            )
        )
        XCTAssertNil(dictionary.lookup("hyperquux"))
        XCTAssertNotNil(dictionary.lookup("apple"))

        let zipArchiveData = try Self.makeZipArchive(containingSQLiteData: sqliteData, entryName: "ecdict.db", in: tempDir)
        URLProtocolStub.install(
            .init(
                status: 200,
                headers: ["Content-Length": "\(zipArchiveData.count)"],
                chunks: [zipArchiveData]
            )
        )
        coordinator.startDownload()
        await waitUntil {
            if case .installed = coordinator.state { return true }
            return false
        }
        XCTAssertNotNil(dictionary.lookup("hyperquux"))
    }

    @MainActor
    func testDownloadCoordinatorSupportsCancellationFailureAndRetryWhilePreservingBundledCoreLookup() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalDictionaryLifecycleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceSQLiteURL = tempDir.appendingPathComponent("valid-full.sqlite")
        try Self.createCustomDatabase(
            at: sourceSQLiteURL,
            word: "retryword",
            phonetic: "rɪˈtraɪ",
            definition: "n. retry test word",
            translation: "n. 重试成功词条",
            collins: 2,
            oxford: 0,
            tag: "cet6",
            exchange: ""
        )
        let validSQLiteData = try Data(contentsOf: sourceSQLiteURL)
        try FileManager.default.removeItem(at: sourceSQLiteURL)

        let installDir = tempDir.appendingPathComponent("Glance", isDirectory: true)
        let coordinator = LocalDictionaryCoordinator(
            directoryURL: installDir,
            downloadURL: URL(string: "https://unit.test/ecdict-full.zip")!,
            session: URLProtocolStub.makeSession()
        )
        let fullDBURL = coordinator.fullDatabaseURL
        let dictionary = LocalDictionary(fullDatabaseURLProvider: { fullDBURL })

        let gate = URLProtocolStub.ResponseGate()
        URLProtocolStub.install(
            .init(
                status: 200,
                headers: ["Content-Length": "\(validSQLiteData.count)"],
                chunks: [validSQLiteData],
                responseGate: gate
            )
        )
        coordinator.startDownload()
        await waitUntil { gate.pendingCount == 1 }
        coordinator.cancelDownload()
        await waitUntil { gate.cancellationCount == 1 }
        XCTAssertEqual(coordinator.state, .bundledCoreReady)
        XCTAssertNotNil(dictionary.lookup("apple"))

        URLProtocolStub.install(
            .init(
                status: 200,
                headers: ["Content-Length": "16"],
                chunks: [Data("invalid-database".utf8)]
            )
        )
        coordinator.startDownload()
        await waitUntil {
            if case .failed = coordinator.state { return true }
            return false
        }
        if case .failed(let message) = coordinator.state {
            XCTAssertFalse(message.isEmpty)
        } else {
            XCTFail("Expected .failed state for invalid payload")
        }
        XCTAssertEqual(coordinator.presentation.primaryActionTitle, "重试下载")
        XCTAssertNotNil(dictionary.lookup("apple"))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: installDir.appendingPathComponent(LocalDictionary.fullDatabaseFilename).path
            )
        )

        URLProtocolStub.install(.init(status: 503))
        coordinator.startDownload()
        await waitUntil {
            if case .failed(let message) = coordinator.state {
                return message.contains("503")
            }
            return false
        }
        XCTAssertNotNil(dictionary.lookup("apple"))

        URLProtocolStub.install(
            .init(
                status: 200,
                headers: ["Content-Length": "\(validSQLiteData.count)"],
                chunks: [validSQLiteData]
            )
        )
        coordinator.performPrimaryAction()
        await waitUntil {
            if case .installed = coordinator.state { return true }
            return false
        }
        let retryHit = try XCTUnwrap(dictionary.lookup("retryword"))
        XCTAssertEqual(retryHit.chineseDefinitions, ["n. 重试成功词条"])

        coordinator.performPrimaryAction()
        XCTAssertEqual(coordinator.state, .bundledCoreReady)
        XCTAssertNil(dictionary.lookup("retryword"))
        XCTAssertNotNil(dictionary.lookup("apple"))
    }

    @MainActor
    func testDownloadCoordinatorAbortsNon2xxAndInstallsFineGrainedChunks() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalDictionaryIntegrityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceSQLiteURL = tempDir.appendingPathComponent("verified-full.sqlite")
        try Self.createCustomDatabase(
            at: sourceSQLiteURL,
            word: "chunkword",
            phonetic: "tʃʌŋk",
            definition: "n. chunked download entry",
            translation: "n. 分片下载词条",
            collins: 3,
            oxford: 1,
            tag: "toefl",
            exchange: ""
        )
        let sqliteData = try Data(contentsOf: sourceSQLiteURL)
        try FileManager.default.removeItem(at: sourceSQLiteURL)

        let installDir = tempDir.appendingPathComponent("Glance", isDirectory: true)

        let errorBodyCoordinator = LocalDictionaryCoordinator(
            directoryURL: installDir,
            downloadURL: URL(string: "https://unit.test/not-found.sqlite")!,
            session: URLProtocolStub.makeSession()
        )
        let htmlErrorBody = Data(repeating: 0x41, count: 64 * 1024)
        URLProtocolStub.install(
            .init(
                status: 404,
                headers: ["Content-Length": "\(htmlErrorBody.count)"],
                chunks: [htmlErrorBody]
            )
        )
        errorBodyCoordinator.startDownload()
        await waitUntil {
            if case .failed(let message) = errorBodyCoordinator.state {
                return message.contains("404")
            }
            return false
        }
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: installDir.appendingPathComponent(LocalDictionary.fullDatabaseFilename).path
            )
        )

        let chunkSize = max(1, sqliteData.count / 500)
        var fineChunks: [Data] = []
        var offset = 0
        while offset < sqliteData.count {
            let end = min(offset + chunkSize, sqliteData.count)
            fineChunks.append(Data(sqliteData[offset..<end]))
            offset = end
        }
        XCTAssertGreaterThan(fineChunks.count, 250)

        let coordinator = LocalDictionaryCoordinator(
            directoryURL: installDir,
            downloadURL: URL(string: "https://unit.test/ecdict-full.sqlite")!,
            session: URLProtocolStub.makeSession()
        )
        let fullDBURL = coordinator.fullDatabaseURL
        let dictionary = LocalDictionary(fullDatabaseURLProvider: { fullDBURL })
        URLProtocolStub.install(
            .init(
                status: 200,
                headers: ["Content-Length": "\(sqliteData.count)"],
                chunks: fineChunks
            )
        )
        coordinator.startDownload()
        await waitUntil {
            if case .installed = coordinator.state { return true }
            return false
        }
        XCTAssertEqual(dictionary.lookup("chunkword")?.chineseDefinitions, ["n. 分片下载词条"])
    }

    @MainActor
    func testDownloadCoordinatorRejectsTruncatedDownloadWhenContentLengthMismatches() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalDictionaryTruncatedTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceSQLiteURL = tempDir.appendingPathComponent("truncated-source.sqlite")
        try Self.createCustomDatabase(
            at: sourceSQLiteURL,
            word: "truncword",
            phonetic: "trʌŋk",
            definition: "n. truncated test",
            translation: "n. 截断测试词条",
            collins: 1,
            oxford: 0,
            tag: "",
            exchange: ""
        )
        let sqliteData = try Data(contentsOf: sourceSQLiteURL)
        try FileManager.default.removeItem(at: sourceSQLiteURL)

        let installDir = tempDir.appendingPathComponent("Glance", isDirectory: true)
        let coordinator = LocalDictionaryCoordinator(
            directoryURL: installDir,
            downloadURL: URL(string: "https://unit.test/truncated.sqlite")!,
            session: URLProtocolStub.makeSession()
        )
        let fullDBURL = coordinator.fullDatabaseURL
        let dictionary = LocalDictionary(fullDatabaseURLProvider: { fullDBURL })
        URLProtocolStub.install(
            .init(
                status: 200,
                headers: ["Content-Length": "\(sqliteData.count + 4096)"],
                chunks: [sqliteData]
            )
        )
        coordinator.startDownload()
        await waitUntil {
            if case .failed = coordinator.state { return true }
            return false
        }
        XCTAssertNil(dictionary.lookup("truncword"))
    }

    func testCommitCandidateDatabaseAbortsWhenCancelledWithoutTouchingDestination() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalDictionaryCommitCancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let candidateURL = tempDir.appendingPathComponent("candidate.sqlite")
        try Self.createCustomDatabase(
            at: candidateURL,
            word: "cancelcommit",
            phonetic: "",
            definition: "n. test",
            translation: "n. 取消提交",
            collins: 0,
            oxford: 0,
            tag: "",
            exchange: ""
        )
        let installDir = tempDir.appendingPathComponent("install", isDirectory: true)
        let destinationURL = installDir.appendingPathComponent(LocalDictionary.fullDatabaseFilename)

        XCTAssertThrowsError(
            try LocalDictionaryCoordinator.commitCandidateDatabase(
                from: candidateURL,
                destinationDirectoryURL: installDir,
                destinationFileURL: destinationURL,
                isCancelled: { true }
            )
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path))

        var checks = 0
        XCTAssertThrowsError(
            try LocalDictionaryCoordinator.commitCandidateDatabase(
                from: candidateURL,
                destinationDirectoryURL: installDir,
                destinationFileURL: destinationURL,
                isCancelled: {
                    checks += 1
                    return checks >= 2
                }
            )
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path))
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: installDir.path)) ?? []
        XCTAssertTrue(remaining.isEmpty, "取消后不得残留同卷临时文件")
    }

    func testResidentStoreCachesHitsMissesLemmasBoundsLRUAndReloadsOnReplacementOrDeletion() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("LocalDictionaryResident-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func row(_ word: String, _ translation: String, exchange: String = "") -> (word: String, phonetic: String, definition: String, translation: String, collins: Int, oxford: Int, tag: String, exchange: String) { (word, "", "n. \(word)", translation, 0, 0, "", exchange) }
        let synthWord: (Int) -> String = { "term\(Character(UnicodeScalar(97 + $0 / 26)!))\(Character(UnicodeScalar(97 + $0 % 26)!))" }
        let fullDBURL = tempDir.appendingPathComponent(LocalDictionary.fullDatabaseFilename)
        try Self.createCustomDatabase(at: fullDBURL, rows: (0..<135).map { row(synthWord($0), "n. 词条\($0)") } + [row("hyperquux", "n. v1释义"), row("hyperverb", "v. 执行超动作", exchange: "p:hyperverbed/d:hyperverbed/i:hyperverbing")])

        let dictionary = LocalDictionary(coreDatabaseURL: LocalDictionary.bundledCoreDatabaseURL, fullDatabaseURLProvider: { fullDBURL })
        XCTAssertEqual(dictionary.lookup("  HYPERQUUX! ")?.chineseDefinitions, ["n. v1释义"])
        XCTAssertEqual(dictionary.lookup("hyperquux")?.chineseDefinitions, ["n. v1释义"])
        XCTAssertNil(dictionary.lookup("absentword"))
        XCTAssertNil(dictionary.lookup("ABSENTWORD"))
        let lemma = try XCTUnwrap(dictionary.lookup("hyperverbed"))
        XCTAssertEqual(lemma, dictionary.lookup("HYPERVERBED"))
        XCTAssertEqual(lemma.inflection?.lemma, "hyperverb")
        XCTAssertEqual(lemma.inflection?.relation, "过去式、过去分词")

        for idx in 0..<135 { XCTAssertEqual(dictionary.lookup(synthWord(idx))?.chineseDefinitions, ["n. 词条\(idx)"]) }
        XCTAssertEqual(dictionary.lookup(synthWord(0))?.chineseDefinitions, ["n. 词条0"])

        await withTaskGroup(of: Bool.self) { group in
            for worker in 0..<16 {
                group.addTask {
                    (0..<25).allSatisfy { step in
                        switch (worker + step) % 4 {
                        case 0: dictionary.lookup("hyperquux")?.chineseDefinitions == ["n. v1释义"]
                        case 1: dictionary.lookup("HYPERQUUX!")?.chineseDefinitions == ["n. v1释义"]
                        case 2: dictionary.lookup("hyperverbing")?.inflection?.lemma == "hyperverb"
                        default: dictionary.lookup("absentword") == nil
                        }
                    }
                }
            }
            for await ok in group { XCTAssertTrue(ok) }
        }

        try FileManager.default.removeItem(at: fullDBURL)
        try Self.createCustomDatabase(at: fullDBURL, rows: [row("hyperquux", "n. v2替换释义"), row("absentword", "n. v2新增释义")])
        XCTAssertEqual(dictionary.lookup("hyperquux")?.chineseDefinitions, ["n. v2替换释义"])
        XCTAssertEqual(dictionary.lookup("absentword")?.chineseDefinitions, ["n. v2新增释义"])

        var editDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(fullDBURL.path, &editDB), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(editDB, "UPDATE stardict SET translation = 'n. v3原地更新' WHERE word = 'hyperquux';", nil, nil, nil), SQLITE_OK)
        sqlite3_close(editDB)
        XCTAssertEqual(dictionary.lookup("hyperquux")?.chineseDefinitions, ["n. v3原地更新"])

        try FileManager.default.removeItem(at: fullDBURL)
        XCTAssertNil(dictionary.lookup("hyperquux"))
        XCTAssertNotNil(dictionary.lookup("apple"))

        XCTAssertNotNil(LocalDictionary.shared.lookup("apple"))
        if let coreURL = LocalDictionary.bundledCoreDatabaseURL {
            LocalDictionary.invalidateValidationCache(for: coreURL)
            XCTAssertNotNil(LocalDictionary.shared.lookup("apple"))
        }
    }

    private static func makeZipArchive(
        containingSQLiteData sqliteData: Data,
        entryName: String,
        in tempDir: URL
    ) throws -> Data {
        let stagingDir = tempDir.appendingPathComponent("zip-staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let entryURL = stagingDir.appendingPathComponent(entryName)
        try sqliteData.write(to: entryURL)

        let zipURL = tempDir.appendingPathComponent("archive-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", entryURL.path, zipURL.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "LocalDictionaryTests", code: 20)
        }
        return try Data(contentsOf: zipURL)
    }

    private static func createDatabaseWithoutStardictTable(at url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            throw NSError(domain: "LocalDictionaryTests", code: 10)
        }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, "CREATE TABLE other_table (id INTEGER PRIMARY KEY);", nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "LocalDictionaryTests", code: 11)
        }
    }

    private static func createCustomDatabase(
        at url: URL,
        word: String,
        phonetic: String,
        definition: String,
        translation: String,
        collins: Int,
        oxford: Int,
        tag: String,
        exchange: String
    ) throws {
        try createCustomDatabase(
            at: url,
            rows: [(word, phonetic, definition, translation, collins, oxford, tag, exchange)]
        )
    }

    private static func createCustomDatabase(
        at url: URL,
        rows: [(
            word: String,
            phonetic: String,
            definition: String,
            translation: String,
            collins: Int,
            oxford: Int,
            tag: String,
            exchange: String
        )]
    ) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            throw NSError(domain: "LocalDictionaryTests", code: 1)
        }
        defer { sqlite3_close(db) }

        let createSQL = """
        CREATE TABLE stardict (
            word TEXT PRIMARY KEY COLLATE NOCASE,
            phonetic TEXT,
            definition TEXT,
            translation TEXT,
            collins INTEGER DEFAULT 0,
            oxford INTEGER DEFAULT 0,
            tag TEXT,
            exchange TEXT
        ) WITHOUT ROWID;
        """
        guard sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "LocalDictionaryTests", code: 2)
        }

        var stmt: OpaquePointer?
        let insertSQL = "INSERT INTO stardict (word, phonetic, definition, translation, collins, oxford, tag, exchange) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8);"
        guard sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK else {
            throw NSError(domain: "LocalDictionaryTests", code: 3)
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_text(stmt, 1, row.word, -1, transient)
            sqlite3_bind_text(stmt, 2, row.phonetic, -1, transient)
            sqlite3_bind_text(stmt, 3, row.definition, -1, transient)
            sqlite3_bind_text(stmt, 4, row.translation, -1, transient)
            sqlite3_bind_int(stmt, 5, Int32(row.collins))
            sqlite3_bind_int(stmt, 6, Int32(row.oxford))
            sqlite3_bind_text(stmt, 7, row.tag, -1, transient)
            sqlite3_bind_text(stmt, 8, row.exchange, -1, transient)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw NSError(domain: "LocalDictionaryTests", code: 4)
            }
        }
    }

    func testCompressedDictionaryRejectsMalformedHeadersAndBoundsWithoutCrashing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdict-fuzz-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func writeGDict(_ bytes: [UInt8], name: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try Data(bytes).write(to: url)
            return url
        }
        func le32(_ v: UInt32) -> [UInt8] {
            [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }

        // 1. 畸形超大 blockCount（远超 indexByteLen / 14）不得触发 OOM
        var badBlockCount: [UInt8] = Array("GDCT".utf8)
        badBlockCount += le32(1) + le32(0x7FFF_FFFF) + le32(32)
        badBlockCount += [UInt8](repeating: 0, count: 32)
        let url1 = try writeGDict(badBlockCount, name: "bad-blocks.gdict")
        XCTAssertNil(LocalDictionary.compressedEntryCount(at: url1))

        // 2. 0 长度 compressedLen / uncompressedLen 必须拒绝
        var zeroBlock: [UInt8] = Array("GDCT".utf8)
        let indexEntry: [UInt8] = [1, 0, UInt8(ascii: "a")] + le32(0) + le32(0) + le32(0)
        zeroBlock += le32(1) + le32(1) + le32(UInt32(indexEntry.count)) + indexEntry
        let url2 = try writeGDict(zeroBlock, name: "zero-block.gdict")
        XCTAssertNil(LocalDictionary.compressedEntryCount(at: url2))

        // 3. 越界数据偏移必须拒绝
        var oobBlock: [UInt8] = Array("GDCT".utf8)
        let oobEntry: [UInt8] = [1, 0, UInt8(ascii: "a")] + le32(9999) + le32(10) + le32(10)
        oobBlock += le32(1) + le32(1) + le32(UInt32(oobEntry.count)) + oobEntry
        let url3 = try writeGDict(oobBlock, name: "oob.gdict")
        XCTAssertNil(LocalDictionary.compressedEntryCount(at: url3))
    }

    func testDictionaryCoordinatorVerifiesSHA256AndRejectsZipBombAndPathTraversal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sample = dir.appendingPathComponent("sample.bin")
        try Data("hello-glance".utf8).write(to: sample)
        let hash = try LocalDictionaryCoordinator.sha256Hex(of: sample)
        XCTAssertEqual(hash.count, 64)
        XCTAssertEqual(hash, try LocalDictionaryCoordinator.sha256Hex(of: sample))

        // 构造极简含中央目录的 ZIP，验证超限解压大小与 ../ 路径穿越拦截
        func makeSyntheticZip(entryName: String, declaredUncompressedSize: UInt32) -> Data {
            func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
            func le32(_ v: UInt32) -> [UInt8] {
                [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
            }
            let nameBytes = Array(entryName.utf8)
            var cd: [UInt8] = [0x50, 0x4B, 0x01, 0x02]
            cd += [UInt8](repeating: 0, count: 20)
            cd += le32(declaredUncompressedSize)
            cd += le16(UInt16(nameBytes.count)) + le16(0) + le16(0)
            cd += [UInt8](repeating: 0, count: 12)
            cd += nameBytes
            var eocd: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
            eocd += [UInt8](repeating: 0, count: 8)
            eocd += le32(UInt32(cd.count)) + le32(0) + le16(0)
            return Data(cd + eocd)
        }

        let bombURL = dir.appendingPathComponent("bomb.zip")
        try makeSyntheticZip(entryName: "stardict.db", declaredUncompressedSize: 2000).write(to: bombURL)
        XCTAssertThrowsError(try LocalDictionaryCoordinator.validateZipBounds(at: bombURL, maxExtractedBytes: 1024))

        let traversalURL = dir.appendingPathComponent("traversal.zip")
        try makeSyntheticZip(entryName: "../evil.db", declaredUncompressedSize: 100).write(to: traversalURL)
        XCTAssertThrowsError(try LocalDictionaryCoordinator.validateZipBounds(at: traversalURL, maxExtractedBytes: 1024))

        let safeURL = dir.appendingPathComponent("safe.zip")
        try makeSyntheticZip(entryName: "stardict.db", declaredUncompressedSize: 512).write(to: safeURL)
        XCTAssertNoThrow(try LocalDictionaryCoordinator.validateZipBounds(at: safeURL, maxExtractedBytes: 1024))
    }

    func testPossessiveLemmatizationResolvesStraightAndCurlyApostropheForms() throws {
        let dictionary = LocalDictionary(
            coreDatabaseURL: LocalDictionary.bundledCoreDatabaseURL,
            fullDatabaseURLProvider: { nil }
        )
        let straight = try XCTUnwrap(dictionary.lookup("apple's"))
        XCTAssertEqual(straight.inflection?.lemma.lowercased(), "apple")
        XCTAssertEqual(straight.inflection?.relation, "所有格")
        XCTAssertTrue(straight.chineseDefinitions.joined(separator: "\n").contains("苹果"))

        let curly = try XCTUnwrap(dictionary.lookup("apple’s"))
        XCTAssertEqual(curly.inflection?.lemma.lowercased(), "apple")

        let pluralPossessive = try XCTUnwrap(dictionary.lookup("users'"))
        XCTAssertEqual(pluralPossessive.inflection?.lemma.lowercased(), "user")
    }
}
