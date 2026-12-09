import AppKit
import Foundation
import os
import XCTest
@testable import Glance

@MainActor
final class TranslationEngineTests: XCTestCase {
    func testOfflineDictionaryShortCircuitsTranslateToSimplifiedChineseAndDoesNotLeakChineseCardToOtherTargets() async throws {
        let cloud = MockTranslationPort()
        cloud.requiresConfiguredAPIKey = true
        let system = MockSystemTranslationPort(statuses: [
            SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans"): .installed,
            SystemLanguagePair(sourceCode: "en", targetCode: "ja"): .installed,
        ])
        system.handler = { text, pair in
            SystemTranslationResult(
                text: "[\(pair.targetCode)] \(text)",
                sourceCode: pair.sourceCode,
                targetCode: pair.targetCode,
                elapsedMilliseconds: 3.2
            )
        }

        var settings = LLMSettings()
        settings.apiKey = "sk-configured"
        settings.providerProfileName = "OpenAI"
        settings.targetLanguage = .simplifiedChinese

        let engine = TranslationEngine(
            cloud: cloud,
            dictionary: .shared,
            systemEngine: system,
            cache: SessionTranslationCache()
        )
        let session = TranslationSession(engine: engine, settings: { settings }, deltaFlushInterval: 0)

        session.translate(
            "apple",
            action: .translate,
            origin: .capturedText,
            selectionContext: "She ate an apple after lunch."
        )
        let zhPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(zhPhase.content, .done)
        XCTAssertEqual(zhPhase.engineSource, .localDictionary)
        XCTAssertTrue(zhPhase.isPureLocalDictionaryResult)
        XCTAssertEqual(zhPhase.dictionaryEntry?.headword.lowercased(), "apple")
        XCTAssertEqual(zhPhase.selectionContext, "She ate an apple after lunch.")
        XCTAssertTrue(cloud.calls.isEmpty)
        XCTAssertEqual(system.translateCallCount, 0)

        settings.targetLanguage = .japanese
        session.translate("apple", action: .translate)
        await waitUntil { session.phase?.content == .done }
        let jaSystemPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(jaSystemPhase.engineSource, .systemTranslation)
        XCTAssertNil(jaSystemPhase.dictionaryEntry)
        XCTAssertEqual(jaSystemPhase.translation, "[ja] apple")
        XCTAssertTrue(cloud.calls.isEmpty)

        system.setStatus(.supportedNotInstalled, for: SystemLanguagePair(sourceCode: "en", targetCode: "ja"))
        cloud.enqueue(.deltas(["りんご"]))
        session.translate("apple", action: .translate, mode: .bypassCache)
        await waitUntil { cloud.calls.count == 1 && session.phase?.content == .done }
        let jaCloudPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(jaCloudPhase.engineSource, .cloudProvider(id: nil, name: "OpenAI"))
        XCTAssertNil(jaCloudPhase.dictionaryEntry)
        XCTAssertEqual(jaCloudPhase.translation, "りんご")
        XCTAssertNil(cloud.calls.last?.dictionaryEntry)
    }

    func testExplainAndExplainDictionaryInContextPreserveCardAndSendSelectionContextToCloud() async throws {
        let cloud = MockTranslationPort()
        cloud.requiresConfiguredAPIKey = true
        let system = MockSystemTranslationPort(statuses: [
            SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans"): .installed,
        ])
        var settings = LLMSettings()
        settings.apiKey = "sk-configured"
        settings.providerProfileName = "OpenAI"
        settings.targetLanguage = .simplifiedChinese

        let engine = TranslationEngine(
            cloud: cloud,
            dictionary: .shared,
            systemEngine: system,
            cache: SessionTranslationCache()
        )
        let session = TranslationSession(engine: engine, settings: { settings }, deltaFlushInterval: 0)

        session.translate(
            "bank",
            action: .translate,
            origin: .capturedText,
            selectionContext: "We sat along the river bank."
        )
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertEqual(session.phase?.engineSource, .localDictionary)
        XCTAssertTrue(cloud.calls.isEmpty)

        cloud.enqueue(.deltas(["在此句中指“河岸”。"]))
        session.explainDictionaryInContext()
        await waitUntil { cloud.calls.count == 1 && session.phase?.content == .done }

        let contextPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(contextPhase.engineSource, .cloudProvider(id: nil, name: "OpenAI"))
        XCTAssertEqual(contextPhase.dictionaryEntry?.headword.lowercased(), "bank")
        XCTAssertEqual(contextPhase.translation, "在此句中指“河岸”。")
        XCTAssertEqual(cloud.calls.first?.dictionaryEntry?.headword.lowercased(), "bank")
        XCTAssertEqual(cloud.calls.first?.selectionContext, "We sat along the river bank.")
        XCTAssertEqual(system.translateCallCount, 0)

        cloud.enqueue(.deltas(["通俗解释：bank 常见义项为银行或河岸。"]))
        session.translate(
            "bank",
            action: .explain,
            origin: .capturedText,
            selectionContext: "We sat along the river bank."
        )
        await waitUntil { cloud.calls.count == 2 && session.phase?.content == .done }
        XCTAssertEqual(session.phase?.dictionaryEntry?.headword.lowercased(), "bank")
        XCTAssertEqual(session.phase?.translation, "通俗解释：bank 常见义项为银行或河岸。")
        XCTAssertEqual(cloud.calls.last?.action, .explain)
        XCTAssertEqual(cloud.calls.last?.dictionaryEntry?.headword.lowercased(), "bank")
        XCTAssertEqual(cloud.calls.last?.selectionContext, "We sat along the river bank.")
    }

    func testSystemTranslationCompletesCachesRepeatsAndRefinesWithCloudLLM() async throws {
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let cloud = MockTranslationPort()
        cloud.requiresConfiguredAPIKey = true
        let system = MockSystemTranslationPort(statuses: [pair: .installed])
        system.handler = { text, resolvedPair in
            SystemTranslationResult(
                text: "本地译文：\(text)",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 6.4
            )
        }
        let cache = SessionTranslationCache()
        let profileID = UUID()
        var settings = LLMSettings()
        settings.apiKey = "sk-configured"
        settings.providerProfileID = profileID
        settings.providerProfileName = "主力模型"
        settings.targetLanguage = .simplifiedChinese

        let engine = TranslationEngine(cloud: cloud, dictionary: .shared, systemEngine: system, cache: cache)
        let session = TranslationSession(engine: engine, settings: { settings }, deltaFlushInterval: 0)

        session.translate("Good morning, everyone in the studio.")
        await waitUntil { session.phase?.content == .done }

        let localPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(localPhase.engineSource, .systemTranslation)
        XCTAssertEqual(localPhase.translation, "本地译文：Good morning, everyone in the studio.")
        XCTAssertEqual(session.currentSystemLanguagePair, pair)
        XCTAssertEqual(session.currentSystemPairStatus, .installed)
        XCTAssertEqual(system.translateCallCount, 1)
        XCTAssertTrue(cloud.calls.isEmpty)
        XCTAssertEqual(cache.count, 1)

        let secondSession = TranslationSession(engine: engine, settings: { settings }, deltaFlushInterval: 0)
        secondSession.translate("  Good morning, everyone in the studio. \n")
        XCTAssertEqual(secondSession.phase?.content, .done)
        XCTAssertEqual(secondSession.phase?.engineSource, .systemTranslation)
        XCTAssertEqual(secondSession.phase?.translation, "本地译文：Good morning, everyone in the studio.")
        XCTAssertEqual(system.translateCallCount, 1)
        XCTAssertTrue(cloud.calls.isEmpty)

        cloud.enqueue(.deltas(["演播室的各位早安。"]))
        secondSession.refineWithCloudLLM()
        await waitUntil { cloud.calls.count == 1 && secondSession.phase?.content == .done }
        XCTAssertEqual(secondSession.phase?.engineSource, .cloudProvider(id: profileID, name: "主力模型"))
        XCTAssertEqual(secondSession.phase?.translation, "演播室的各位早安。")
        XCTAssertEqual(system.translateCallCount, 1)

        cloud.enqueue(.deltas(["演播室里的朋友们早上好。"]))
        secondSession.resend()
        await waitUntil { cloud.calls.count == 2 && secondSession.phase?.content == .done }
        XCTAssertEqual(secondSession.phase?.engineSource, .cloudProvider(id: profileID, name: "主力模型"))
        XCTAssertEqual(secondSession.phase?.translation, "演播室里的朋友们早上好。")
        XCTAssertEqual(system.translateCallCount, 1)
    }

    func testAutoBypassRulesCoverGlossaryCodeSpansUninstalledPacksAndRuntimeNotInstalledFallback() async throws {
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let cloud = MockTranslationPort()
        cloud.requiresConfiguredAPIKey = true
        let system = MockSystemTranslationPort(statuses: [pair: .installed])
        system.handler = { text, resolvedPair in
            SystemTranslationResult(
                text: "端侧：\(text)",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 4.0
            )
        }
        var settings = LLMSettings()
        settings.apiKey = "sk-configured"
        settings.providerProfileName = "云端"
        settings.targetLanguage = .simplifiedChinese
        settings.glossary = [
            GlossaryEntry(source: "hotkey", translation: "快捷键", target: .language(.simplifiedChinese)),
            GlossaryEntry(source: "sidebar", translation: "侧边栏", target: .language(.simplifiedChinese)),
        ]

        let engine = TranslationEngine(
            cloud: cloud,
            dictionary: .shared,
            systemEngine: system,
            cache: SessionTranslationCache()
        )
        let session = TranslationSession(engine: engine, settings: { settings }, deltaFlushInterval: 0)

        cloud.enqueue(.deltas(["按下快捷键打开窗口。"]))
        session.translate("Press the hotkey to open the window.")
        await waitUntil { cloud.calls.count == 1 && session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .cloudProvider(id: nil, name: "云端"))
        XCTAssertEqual(system.translateCallCount, 0)

        session.translate("Open the window without matching terms.")
        await waitUntil { session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .systemTranslation)
        XCTAssertEqual(system.translateCallCount, 1)
        XCTAssertEqual(cloud.calls.count, 1)

        session.translate("Invoke `hotkey` directly in code.")
        await waitUntil { session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .systemTranslation)
        XCTAssertEqual(system.translateCallCount, 2)
        XCTAssertEqual(cloud.calls.count, 1)

        system.setStatus(.supportedNotInstalled, for: pair)
        cloud.enqueue(.deltas(["未装包时静默走云端。"]))
        session.translate("Silent cloud fallback when language pack is missing.")
        await waitUntil { cloud.calls.count == 2 && session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .cloudProvider(id: nil, name: "云端"))
        XCTAssertEqual(session.currentSystemPairStatus, .supportedNotInstalled)

        system.setStatus(.unsupported, for: pair)
        cloud.enqueue(.deltas(["不支持语向时静默走云端。"]))
        session.translate("Silent cloud fallback when language pairing is unsupported.")
        await waitUntil { cloud.calls.count == 3 && session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .cloudProvider(id: nil, name: "云端"))

        system.setStatus(.installed, for: pair)
        system.handler = { _, resolvedPair in
            throw SystemTranslationError.notInstalled(resolvedPair)
        }
        cloud.enqueue(.deltas(["运行时语言包缺失后静默回退云端。"]))
        session.translate("Runtime notInstalled throws fall back silently to cloud.")
        await waitUntil { cloud.calls.count == 4 && session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .cloudProvider(id: nil, name: "云端"))
        XCTAssertEqual(session.phase?.translation, "运行时语言包缺失后静默回退云端。")
    }

    func testScreenshotLocalRecognitionUsesSystemTranslationAndRefinesWhileVisionStaysCloud() async throws {
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let cloud = MockTranslationPort()
        cloud.requiresConfiguredAPIKey = true
        let system = MockSystemTranslationPort(statuses: [pair: .installed])
        system.handler = { text, resolvedPair in
            SystemTranslationResult(
                text: "截图端侧：\(text)",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 5.0
            )
        }
        var settings = LLMSettings()
        settings.apiKey = "sk-configured"
        settings.providerProfileName = "云端"
        settings.targetLanguage = .simplifiedChinese

        let engine = TranslationEngine(
            cloud: cloud,
            dictionary: .shared,
            systemEngine: system,
            cache: SessionTranslationCache()
        )
        let session = TranslationSession(
            engine: engine,
            settings: { settings },
            recognizeImageText: { _ in .text("Recognized screenshot sentence.") },
            deltaFlushInterval: 0
        )

        let image = makeTestImage()
        session.translate(image: image, screenshotMode: .localRecognition)
        await waitUntil { session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .systemTranslation)
        XCTAssertEqual(session.phase?.translation, "截图端侧：Recognized screenshot sentence.")
        XCTAssertEqual(system.translateCallCount, 1)
        XCTAssertTrue(cloud.calls.isEmpty)

        cloud.enqueue(.deltas(["截图云端精译结果"]))
        session.refineWithCloudLLM()
        await waitUntil { cloud.calls.count == 1 && session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .cloudProvider(id: nil, name: "云端"))
        XCTAssertEqual(session.phase?.translation, "截图云端精译结果")

        cloud.enqueue(.deltas(["看图模式云端译文"]))
        session.translate(image: image, screenshotMode: .vision)
        await waitUntil { cloud.imageCalls.count == 1 && session.phase?.content == .done }
        XCTAssertEqual(session.phase?.engineSource, .cloudProvider(id: nil, name: "云端"))
        XCTAssertNil(session.currentSystemLanguagePair)
        XCTAssertEqual(system.translateCallCount, 1)
    }

    func testDwellSpeculationDeliversImmediateDoneReusesInFlightCancelsOnDismissOrExplainAndNeverCallsCloud() async throws {
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let cloud = MockTranslationPort()
        cloud.requiresConfiguredAPIKey = true
        let system = MockSystemTranslationPort(statuses: [pair: .installed])
        system.handler = { text, resolvedPair in
            SystemTranslationResult(
                text: "预译完成：\(text)",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 2.0
            )
        }
        var settings = LLMSettings()
        settings.apiKey = "sk-configured"
        settings.targetLanguage = .simplifiedChinese
        let cache = SessionTranslationCache()
        let engine = TranslationEngine(cloud: cloud, dictionary: .shared, systemEngine: system, cache: cache)

        let sharedArbiter = IntentArbiter()
        let ax = SpeculationMockAX()
        let bar = SpeculationMockHintBar()
        var presented: [(CapturedText, HintAction)] = []
        let capture = CaptureCoordinator(
            accessibility: ax,
            forced: SpeculationMockForced(),
            arbiter: sharedArbiter,
            isEnabled: { true },
            present: { outcome, action, _ in
                if case .captured(let text) = outcome {
                    presented.append((text, action))
                }
            }
        )
        let coordinator = HintBarCoordinator(
            accessibility: ax,
            capture: capture,
            hintBar: bar,
            monitor: MouseGestureMonitor(),
            arbiter: sharedArbiter,
            preWarm: SpeculationMockPreWarm(),
            speculator: engine,
            settings: { settings },
            isEnabled: { true }
        )

        ax.selection = CapturedSelection(text: "Instant translation on hover.", frame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: true)
        coordinator.globalMouseUp(at: CGPoint(x: 41, y: 61))
        await coordinator.awaitSettled()
        await engine.awaitSpeculationSettled()
        XCTAssertEqual(system.completedCallCount, 1)
        XCTAssertTrue(cloud.calls.isEmpty)

        coordinator.perform(.translate)
        let firstCaptured = try XCTUnwrap(presented.last?.0)
        let session = TranslationSession(engine: engine, settings: { settings }, deltaFlushInterval: 0)
        session.translate(firstCaptured.text, action: .translate)
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertEqual(session.phase?.engineSource, .systemTranslation)
        XCTAssertEqual(session.phase?.translation, "预译完成：Instant translation on hover.")
        XCTAssertEqual(system.translateCallCount, 1)
        XCTAssertTrue(cloud.calls.isEmpty)

        let gate = AsyncGate()
        system.handler = { text, resolvedPair in
            try await gate.wait()
            return SystemTranslationResult(
                text: "在途预译复用：\(text)",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 8.0
            )
        }
        ax.selection = CapturedSelection(text: "In-flight hover sentence.", frame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: true)
        coordinator.globalMouseUp(at: CGPoint(x: 41, y: 61))
        await coordinator.awaitSettled()
        await waitUntil { system.translateCallCount == 2 }

        coordinator.perform(.translate)
        let secondCaptured = try XCTUnwrap(presented.last?.0)
        session.translate(secondCaptured.text, action: .translate)
        XCTAssertEqual(session.phase?.content, .streaming)
        XCTAssertEqual(system.translateCallCount, 2)

        gate.open()
        await waitUntil { session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "在途预译复用：In-flight hover sentence.")
        XCTAssertEqual(system.translateCallCount, 2)
        XCTAssertTrue(cloud.calls.isEmpty)

        let dismissGate = AsyncGate()
        system.handler = { _, resolvedPair in
            try await dismissGate.wait()
            return SystemTranslationResult(
                text: "unused",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 1.0
            )
        }
        let dismissText = "Cancel when hint bar scrolls away."
        ax.selection = CapturedSelection(text: dismissText, frame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: true)
        coordinator.globalMouseUp(at: CGPoint(x: 41, y: 61))
        await coordinator.awaitSettled()
        await waitUntil { system.translateCallCount == 3 }

        coordinator.scrolled()
        await waitUntil { system.cancelledTexts.contains(dismissText) }
        XCTAssertTrue(cloud.calls.isEmpty)

        let explainGate = AsyncGate()
        system.handler = { _, resolvedPair in
            try await explainGate.wait()
            return SystemTranslationResult(
                text: "unused",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 1.0
            )
        }
        let explainText = "Cancel when explain is clicked."
        ax.selection = CapturedSelection(text: explainText, frame: nil)
        coordinator.globalMouseDown(at: CGPoint(x: 40, y: 60), clickCount: 1, shiftModified: true)
        coordinator.globalMouseUp(at: CGPoint(x: 41, y: 61))
        await coordinator.awaitSettled()
        await waitUntil { system.translateCallCount == 4 }

        coordinator.perform(.explain)
        await waitUntil { system.cancelledTexts.contains(explainText) }
        XCTAssertTrue(cloud.calls.isEmpty)

        system.setStatus(.supportedNotInstalled, for: pair)
        engine.beginSpeculation(
            for: CapturedText(text: "Pack not installed sentence.", method: .accessibility),
            settings: settings
        )
        XCTAssertEqual(system.translateCallCount, 4)
        XCTAssertTrue(cloud.calls.isEmpty)
    }

    func testSystemLanguagePairNormalizationDisabledEngineAndMarkdownCodeSkipAttributes() async throws {
        XCTAssertEqual(SystemLanguagePair.pair(sourceCode: "en-US", target: .simplifiedChinese), SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans"))
        XCTAssertEqual(SystemLanguagePair.pair(sourceCode: "zh-Hans-CN", target: .english), SystemLanguagePair(sourceCode: "zh-Hans", targetCode: "en"))
        XCTAssertEqual(SystemLanguagePair.pair(sourceCode: "zh-Hant-TW", target: .english), SystemLanguagePair(sourceCode: "zh-Hant", targetCode: "en"))
        XCTAssertEqual(SystemLanguagePair.pair(sourceCode: "zh-HK", target: .simplifiedChinese), SystemLanguagePair(sourceCode: "zh-Hant", targetCode: "zh-Hans"))
        XCTAssertEqual(SystemLanguagePair.pair(sourceCode: "ja-JP", target: .simplifiedChinese), SystemLanguagePair(sourceCode: "ja", targetCode: "zh-Hans"))
        XCTAssertEqual(SystemLanguagePair.pair(sourceCode: "ko-KR", target: .simplifiedChinese), SystemLanguagePair(sourceCode: "ko", targetCode: "zh-Hans"))
        XCTAssertNil(SystemLanguagePair.pair(sourceCode: "en-GB", target: .english))
        XCTAssertNil(SystemLanguagePair.pair(sourceCode: "zh-Hans", target: .simplifiedChinese))
        XCTAssertNil(SystemLanguagePair.pair(sourceCode: "ja-JP", target: .japanese))
        XCTAssertNil(SystemLanguagePair.pair(sourceCode: "   ", target: .english))

        XCTAssertEqual(
            SystemLanguagePair.corePairs.map(\.title),
            ["英语 ↔ 简体中文", "日语 ↔ 简体中文", "韩语 ↔ 简体中文", "繁体中文 ↔ 英语"]
        )
        XCTAssertTrue(SystemLanguagePair.allSupportedQueryPairs.contains(SystemLanguagePair(sourceCode: "zh-Hans", targetCode: "en")))
        for (_, corePair) in SystemLanguagePair.corePairs {
            XCTAssertTrue(SystemLanguagePair.allSupportedQueryPairs.contains(corePair))
        }
        XCTAssertFalse(
            SystemLanguagePair.allSupportedQueryPairs.contains { $0.sourceCode == $0.targetCode }
        )

        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let disabled = SystemTranslationEngine.disabled
        XCTAssertEqual(disabled.cachedStatus(for: pair), .unsupported)
        let refreshed = await disabled.refreshPair(pair)
        XCTAssertEqual(refreshed, .unsupported)
        do {
            _ = try await disabled.translate("Hello world", pair: pair, protectMarkdownCode: true)
            XCTFail("disabled engine must reject translation")
        } catch let error as SystemTranslationError {
            XCTAssertEqual(error, .unsupportedPairing(pair))
        }

        if #available(macOS 26.4, *) {
            let markdown = [
                "    Indented paragraph with `swift test` inside.",
                "\tTab indented sentence.",
                "```swift",
                "let value = 42",
                "```",
            ].joined(separator: "\n")
            let attributed = SystemTranslationEngine.buildProtectedAttributedString(for: markdown)
            let skippedPieces = attributed.runs
                .filter { $0.skipsTranslation == true }
                .map { String(attributed[$0.range].characters) }
            let prosePieces = attributed.runs
                .filter { $0.skipsTranslation != true }
                .map { String(attributed[$0.range].characters) }
            XCTAssertTrue(skippedPieces.contains("`swift test`"))
            XCTAssertTrue(skippedPieces.contains { $0.contains("let value = 42") })
            XCTAssertTrue(prosePieces.joined().contains("Indented paragraph with "))
            XCTAssertTrue(prosePieces.joined().contains("Tab indented sentence."))
        }
    }

    func testAvailabilityStoreRefreshAfterDownloadUpdatesReversePairAndLazyProbesNonCorePair() async {
        let enToZh = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let zhToEn = SystemLanguagePair(sourceCode: "zh-Hans", targetCode: "en")
        let frToZh = SystemLanguagePair(sourceCode: "fr", targetCode: "zh-Hans")
        let system = MockSystemTranslationPort(statuses: [
            enToZh: .supportedNotInstalled,
            zhToEn: .supportedNotInstalled,
        ])
        let store = SystemTranslationAvailabilityStore(port: system)
        await store.warmAll()
        XCTAssertEqual(store.statuses[enToZh], .supportedNotInstalled)
        XCTAssertEqual(store.statuses[zhToEn], .supportedNotInstalled)

        system.setStatus(.installed, for: enToZh)
        system.setStatus(.installed, for: zhToEn)
        await store.refreshAfterDownload(of: enToZh)
        XCTAssertEqual(store.statuses[enToZh], .installed)
        XCTAssertEqual(store.statuses[zhToEn], .installed)

        let probeGate = AsyncGate()
        system.refreshHandler = { pair in
            if pair == frToZh {
                try? await probeGate.wait()
                return .supportedNotInstalled
            }
            return .unsupported
        }

        XCTAssertNil(store.status(for: frToZh))
        XCTAssertNil(store.status(for: frToZh))
        await waitUntil { system.refreshCallCount(for: frToZh) == 1 }
        XCTAssertEqual(system.refreshCallCount(for: frToZh), 1)

        probeGate.open()
        await waitUntil { store.statuses[frToZh] == .supportedNotInstalled }
        XCTAssertEqual(store.status(for: frToZh), .supportedNotInstalled)
        XCTAssertEqual(system.refreshCallCount(for: frToZh), 1)
    }

    func testScreenshotSystemTranslationFailurePreservesAccurateRecognitionForRetry() async throws {
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let cloud = MockTranslationPort()
        let system = MockSystemTranslationPort(statuses: [pair: .installed])
        let attempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        system.handler = { text, resolvedPair in
            let currentAttempt = attempts.withLock { count -> Int in
                count += 1
                return count
            }
            if currentAttempt == 1 {
                throw SystemTranslationError.failed("temporary failure")
            }
            return SystemTranslationResult(
                text: "恢复成功：\(text)",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 3.0
            )
        }

        var settings = LLMSettings()
        settings.targetLanguage = .simplifiedChinese
        let engine = TranslationEngine(cloud: cloud, dictionary: .shared, systemEngine: system, cache: SessionTranslationCache())
        var recognitionCalls = 0
        let session = TranslationSession(
            engine: engine,
            settings: { settings },
            recognizeImageText: { _ in
                recognitionCalls += 1
                return .recognized(
                    text: "Recognized before transient failure.",
                    detectedLanguage: DetectedLanguage(languageCode: "en", confidence: 0.99, isLowConfidence: false)
                )
            },
            deltaFlushInterval: 0
        )

        let image = makeTestImage()
        session.translate(image: image, screenshotMode: .localRecognition)
        await waitUntil { session.phase?.content == .failed("temporary failure") }
        XCTAssertEqual(recognitionCalls, 1)
        XCTAssertEqual(session.phase?.detectedLanguage?.languageCode, "en")
        XCTAssertEqual(session.phase?.recognizedCharacterCount, "Recognized before transient failure.".count)

        session.resend()
        await waitUntil { session.phase?.content == .done }
        XCTAssertEqual(recognitionCalls, 1)
        XCTAssertEqual(session.phase?.translation, "恢复成功：Recognized before transient failure.")
    }

    func testEarlyDiscardCancelsTransferredInFlightSpeculationBeforePrepareRuns() async {
        let pair = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let gate = AsyncGate()
        let system = MockSystemTranslationPort(statuses: [pair: .installed])
        system.handler = { _, resolvedPair in
            try await gate.wait()
            return SystemTranslationResult(
                text: "unused",
                sourceCode: resolvedPair.sourceCode,
                targetCode: resolvedPair.targetCode,
                elapsedMilliseconds: 1.0
            )
        }
        var settings = LLMSettings()
        settings.targetLanguage = .simplifiedChinese
        let engine = TranslationEngine(
            cloud: MockTranslationPort(),
            dictionary: .shared,
            systemEngine: system,
            cache: SessionTranslationCache()
        )
        let text = "Early discard cancels transferred task."
        engine.beginSpeculation(for: CapturedText(text: text, method: .accessibility), settings: settings)
        await waitUntil { system.translateCallCount == 1 }

        let session = TranslationSession(engine: engine, settings: { settings }, deltaFlushInterval: 0)
        session.translate(text, action: .translate)
        session.stop()

        await waitUntil { system.cancelledTexts.contains(text) }
        XCTAssertEqual(system.translateCallCount, 1)

        var onCancelCount = 0
        let execution = StreamExecution(deltaFlushInterval: 0)
        execution.startOffMain(
            onCancel: { onCancelCount += 1 },
            prepare: { .skip(commit: {}) },
            receive: { _ in }
        )
        execution.discard()
        XCTAssertEqual(onCancelCount, 1)
    }

    func testSystemTranslationDownloadStateRetriggersSamePairAfterCancellationWithStrictlyHigherVersion() {
        let enToZh = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        var state = SystemTranslationDownloadState()

        let first = SystemTranslationDownloadRequest(pair: enToZh)
        state.sync(for: first)
        XCTAssertEqual(state.activeRequest, first)
        XCTAssertEqual(state.configurationVersion, 1)

        XCTAssertTrue(state.finish(first))
        XCTAssertFalse(state.finish(first))
        XCTAssertNil(state.activeRequest)
        XCTAssertEqual(state.configurationVersion, 1)

        state.sync(for: nil)
        XCTAssertNil(state.activeRequest)
        XCTAssertEqual(state.configurationVersion, 1)

        let retry = SystemTranslationDownloadRequest(pair: enToZh)
        state.sync(for: retry)
        XCTAssertEqual(state.activeRequest, retry)
        XCTAssertEqual(state.configurationVersion, 2)
    }

    func testSystemTranslationDownloadStateProducesUniqueVersionsAcrossPairSwitchesAndReturn() {
        let pairA = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let pairB = SystemLanguagePair(sourceCode: "ja", targetCode: "zh-Hans")
        var state = SystemTranslationDownloadState()

        let firstA = SystemTranslationDownloadRequest(pair: pairA)
        state.sync(for: firstA)
        let version1 = state.configurationVersion
        XCTAssertEqual(version1, 1)
        XCTAssertTrue(state.finish(firstA))

        let firstB = SystemTranslationDownloadRequest(pair: pairB)
        state.sync(for: firstB)
        let version2 = state.configurationVersion
        XCTAssertEqual(version2, 2)
        XCTAssertTrue(state.finish(firstB))

        let secondA = SystemTranslationDownloadRequest(pair: pairA)
        state.sync(for: secondA)
        let version3 = state.configurationVersion
        XCTAssertEqual(version3, 3)

        XCTAssertEqual(Set([version1, version2, version3]).count, 3)
        XCTAssertNotEqual(version3, 0)
        XCTAssertNotEqual(version3, version1)
    }

    func testSystemTranslationDownloadStateIdempotentSyncStaleFinishAndResetForDisappear() {
        let pairA = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let pairB = SystemLanguagePair(sourceCode: "ko", targetCode: "zh-Hans")
        var state = SystemTranslationDownloadState()

        let first = SystemTranslationDownloadRequest(pair: pairA)
        state.sync(for: first)
        XCTAssertEqual(state.configurationVersion, 1)

        state.sync(for: first)
        XCTAssertEqual(state.activeRequest, first)
        XCTAssertEqual(state.configurationVersion, 1)

        let second = SystemTranslationDownloadRequest(pair: pairB)
        state.sync(for: second)
        XCTAssertEqual(state.activeRequest, second)
        XCTAssertEqual(state.configurationVersion, 2)

        XCTAssertFalse(state.finish(first))
        XCTAssertEqual(state.activeRequest, second)
        XCTAssertEqual(state.configurationVersion, 2)

        state.resetForDisappear()
        XCTAssertNil(state.activeRequest)
        XCTAssertNil(state.configurationVersion)

        let afterReappear = SystemTranslationDownloadRequest(pair: pairA)
        state.sync(for: afterReappear)
        XCTAssertEqual(state.activeRequest, afterReappear)
        XCTAssertEqual(state.configurationVersion, 3)
    }

    func testHandleDownloadCompletionImmediateReturnMarksReversePairAndAutoFlipsToInstalled() async {
        let enToZh = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let zhToEn = SystemLanguagePair(sourceCode: "zh-Hans", targetCode: "en")
        let system = MockSystemTranslationPort(statuses: [enToZh: .supportedNotInstalled, zhToEn: .supportedNotInstalled])
        let store = SystemTranslationAvailabilityStore(port: system, pollInterval: .milliseconds(15), maxPollAttempts: 20)
        await store.warmAll()
        await store.handleDownloadCompletion(.init(pair: enToZh, elapsedMilliseconds: 10, succeeded: true))
        XCTAssertTrue(store.isDownloadingInBackground(enToZh))
        XCTAssertTrue(store.isDownloadingInBackground(zhToEn))

        system.setStatus(.installed, for: enToZh)
        system.setStatus(.installed, for: zhToEn)
        await waitUntil { store.statuses[enToZh] == .installed && store.statuses[zhToEn] == .installed && !store.isDownloadingInBackground(enToZh) }
        XCTAssertEqual(store.statuses[enToZh], .installed)
        XCTAssertEqual(store.statuses[zhToEn], .installed)
        XCTAssertFalse(store.isDownloadingInBackground(enToZh))
        XCTAssertFalse(store.isDownloadingInBackground(zhToEn))
        let settledRefreshes = system.refreshCallCount(for: enToZh)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(system.refreshCallCount(for: enToZh), settledRefreshes)
    }

    func testHandleDownloadCompletionSlowOrFailedSheetDoesNotLockRowYetStillAutoFlipsOnInstall() async {
        let enToZh = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let zhToEn = SystemLanguagePair(sourceCode: "zh-Hans", targetCode: "en")
        let system = MockSystemTranslationPort(statuses: [enToZh: .supportedNotInstalled, zhToEn: .supportedNotInstalled])
        let store = SystemTranslationAvailabilityStore(port: system, pollInterval: .milliseconds(15), maxPollAttempts: 20)

        await store.handleDownloadCompletion(.init(pair: enToZh, elapsedMilliseconds: 5, succeeded: false))
        XCTAssertFalse(store.isDownloadingInBackground(enToZh))
        await store.handleDownloadCompletion(.init(pair: enToZh, elapsedMilliseconds: 3_000, succeeded: true))
        XCTAssertFalse(store.isDownloadingInBackground(enToZh))
        XCTAssertFalse(store.isDownloadingInBackground(zhToEn))

        system.setStatus(.installed, for: enToZh)
        system.setStatus(.installed, for: zhToEn)
        await waitUntil { store.statuses[enToZh] == .installed && store.statuses[zhToEn] == .installed }
        XCTAssertEqual(store.statuses[enToZh], .installed)
        XCTAssertEqual(store.statuses[zhToEn], .installed)
    }

    func testHandleDownloadCompletionPollExhaustionClearsBackgroundDownloadState() async {
        let enToZh = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let zhToEn = SystemLanguagePair(sourceCode: "zh-Hans", targetCode: "en")
        let system = MockSystemTranslationPort(statuses: [enToZh: .supportedNotInstalled, zhToEn: .supportedNotInstalled])
        let store = SystemTranslationAvailabilityStore(port: system, pollInterval: .milliseconds(10), maxPollAttempts: 2)
        await store.handleDownloadCompletion(.init(pair: enToZh, elapsedMilliseconds: 6, succeeded: true))
        XCTAssertTrue(store.isDownloadingInBackground(enToZh))
        XCTAssertTrue(store.isDownloadingInBackground(zhToEn))

        await waitUntil { !store.isDownloadingInBackground(enToZh) && !store.isDownloadingInBackground(zhToEn) }
        XCTAssertFalse(store.isDownloadingInBackground(enToZh))
        XCTAssertFalse(store.isDownloadingInBackground(zhToEn))
        XCTAssertEqual(system.refreshCallCount(for: enToZh), 3)
    }

    func testStopBackgroundDownloadTrackingCancelsPollingAndClearsBothDirections() async {
        let enToZh = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans")
        let zhToEn = SystemLanguagePair(sourceCode: "zh-Hans", targetCode: "en")
        let zhHantToJa = SystemLanguagePair(sourceCode: "zh-Hant", targetCode: "ja")
        let system = MockSystemTranslationPort(statuses: [
            enToZh: .supportedNotInstalled, zhToEn: .supportedNotInstalled, zhHantToJa: .supportedNotInstalled,
        ])
        let store = SystemTranslationAvailabilityStore(port: system, pollInterval: .milliseconds(15), maxPollAttempts: 40)
        await store.handleDownloadCompletion(.init(pair: enToZh, elapsedMilliseconds: 8, succeeded: true))
        await store.handleDownloadCompletion(.init(pair: zhHantToJa, elapsedMilliseconds: 8, succeeded: true))
        XCTAssertTrue(store.isDownloadingInBackground(enToZh) && store.isDownloadingInBackground(zhToEn))

        store.stopBackgroundDownloadTracking(for: enToZh)
        store.stopBackgroundDownloadTracking(for: enToZh)
        XCTAssertFalse(store.isDownloadingInBackground(enToZh))
        XCTAssertFalse(store.isDownloadingInBackground(zhToEn))
        XCTAssertTrue(store.isDownloadingInBackground(zhHantToJa))

        let countAfterStop = system.refreshCallCount(for: enToZh)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(system.refreshCallCount(for: enToZh), countAfterStop)
        store.stopBackgroundDownloadTracking(for: zhHantToJa)
    }

    private func makeTestImage() -> CapturedImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        )!
        return CapturedImage(cgImage: rep.cgImage!)
    }
}

final class MockSystemTranslationPort: SystemTranslationPort {
    private struct State: Sendable {
        var statuses: [SystemLanguagePair: SystemTranslationPairStatus]
        var translateCallCount = 0
        var completedCallCount = 0
        var cancelledTexts: [String] = []
        var refreshCounts: [SystemLanguagePair: Int] = [:]
        var handler: (@Sendable (String, SystemLanguagePair) async throws -> SystemTranslationResult)?
        var refreshHandler: (@Sendable (SystemLanguagePair) async -> SystemTranslationPairStatus)?
    }

    private let state: OSAllocatedUnfairLock<State>

    init(statuses: [SystemLanguagePair: SystemTranslationPairStatus] = [:]) {
        self.state = OSAllocatedUnfairLock(initialState: State(statuses: statuses))
    }

    var handler: (@Sendable (String, SystemLanguagePair) async throws -> SystemTranslationResult)? {
        get { state.withLock { $0.handler } }
        set { state.withLock { $0.handler = newValue } }
    }

    var refreshHandler: (@Sendable (SystemLanguagePair) async -> SystemTranslationPairStatus)? {
        get { state.withLock { $0.refreshHandler } }
        set { state.withLock { $0.refreshHandler = newValue } }
    }

    var translateCallCount: Int { state.withLock { $0.translateCallCount } }
    var completedCallCount: Int { state.withLock { $0.completedCallCount } }
    var cancelledTexts: [String] { state.withLock { $0.cancelledTexts } }

    func refreshCallCount(for pair: SystemLanguagePair) -> Int {
        state.withLock { $0.refreshCounts[pair, default: 0] }
    }

    func setStatus(_ status: SystemTranslationPairStatus, for pair: SystemLanguagePair) {
        state.withLock { $0.statuses[pair] = status }
    }

    func cachedStatus(for pair: SystemLanguagePair) -> SystemTranslationPairStatus? { state.withLock { $0.statuses[pair] } }

    func warmAvailabilityCache() async {}

    func refreshPair(_ pair: SystemLanguagePair) async -> SystemTranslationPairStatus {
        let customHandler = state.withLock { s -> (@Sendable (SystemLanguagePair) async -> SystemTranslationPairStatus)? in
            s.refreshCounts[pair, default: 0] += 1
            return s.refreshHandler
        }
        if let customHandler {
            let status = await customHandler(pair)
            state.withLock { $0.statuses[pair] = status }
            return status
        }
        return state.withLock { $0.statuses[pair] ?? .unsupported }
    }

    func translate(
        _ text: String,
        pair: SystemLanguagePair,
        protectMarkdownCode: Bool
    ) async throws -> SystemTranslationResult {
        let activeHandler = state.withLock { s -> (@Sendable (String, SystemLanguagePair) async throws -> SystemTranslationResult)? in
            s.translateCallCount += 1
            return s.handler
        }
        guard let activeHandler else {
            throw SystemTranslationError.unsupportedPairing(pair)
        }
        do {
            let result = try await activeHandler(text, pair)
            state.withLock { $0.completedCallCount += 1 }
            return result
        } catch is CancellationError {
            state.withLock { $0.cancelledTexts.append(text) }
            throw SystemTranslationError.cancelled
        } catch SystemTranslationError.cancelled {
            state.withLock { $0.cancelledTexts.append(text) }
            throw SystemTranslationError.cancelled
        }
    }
}

private final class AsyncGate: Sendable {
    private struct GateState: Sendable {
        var opened = false
        var cancelled: Set<UUID> = []
        var continuations: [UUID: CheckedContinuation<Void, Error>] = [:]
    }

    private let state = OSAllocatedUnfairLock<GateState>(initialState: GateState())

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let immediate: Result<Void, Error>? = state.withLock { s in
                    if s.cancelled.remove(id) != nil || Task.isCancelled { return .failure(CancellationError()) }
                    if s.opened { return .success(()) }
                    s.continuations[id] = continuation
                    return nil
                }
                if let immediate { continuation.resume(with: immediate) }
            }
        } onCancel: {
            let continuation = state.withLock { s -> CheckedContinuation<Void, Error>? in
                if let pending = s.continuations.removeValue(forKey: id) { return pending }
                s.cancelled.insert(id)
                return nil
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Error>] in
            s.opened = true
            let all = Array(s.continuations.values)
            s.continuations.removeAll()
            return all
        }
        for waiter in waiters {
            waiter.resume()
        }
    }
}

@MainActor
private final class SpeculationMockAX: TestAccessibilityCaptureAdapter {
    var selection: CapturedSelection?
    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { true }
    func isSecureInputEnabled() -> Bool { false }
    func focusedFieldIsSecure() -> Bool { false }
    func prepareAccessibilityTree() {}
    func readSelectedText() async -> CapturedSelection? { selection }
}

@MainActor
private final class SpeculationMockForced: ForcedCapturePort {
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome { ForcedCaptureOutcome(conclusion: .noText) }
}

@MainActor
private final class SpeculationMockHintBar: HintBarPresenting {
    var isShown = false
    var barFrame: CGRect?
    var currentHotZone: CGRect?
    var onAction: ((HintAction) -> Void)?

    func show(
        selectionFrame: CGRect?,
        mouse: NSPoint,
        customActions: [CustomActionConfig],
        onAction: @escaping (HintAction) -> Void
    ) {
        isShown = true
        barFrame = CGRect(x: mouse.x, y: mouse.y, width: 88, height: 32)
        currentHotZone = barFrame?.insetBy(dx: -40, dy: -40)
        self.onAction = onAction
    }

    func dismiss() {
        dismiss(reason: .standard)
    }

    func dismiss(reason: HintBarDismissReason) {
        isShown = false
        barFrame = nil
        currentHotZone = nil
        onAction = nil
    }
}

@MainActor
private final class SpeculationMockPreWarm: ConnectionPreWarmPort {
    func preWarm() {}
}
