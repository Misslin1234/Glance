import AppKit
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class TranslationPanelScreenshotTests: TranslationPanelTestCase {
    override func setUp() async throws {
        try await super.setUp()
        await requireSoleGlanceInstance()
    }

    func testScreenshotPanelOmitsOriginalControlsAndSwitchesModeWithoutMutatingGlobalDefault() async throws {
        let suiteName = "GlanceTests.ScreenshotPanel.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(defaults: defaults, keychainService: suiteName, keychain: .inMemory())
        XCTAssertEqual(store.screenshotTranslationMode, ScreenshotTranslationMode.localRecognition)
        let favoriteStore = FavoriteStore(inMemory: true)

        let port = LifecycleStubPort(behavior: .deltas(["识字译文结果"]))
        var currentSession: TranslationSession?
        controller = TranslationPanelController(
            settings: { store.settings },
            makeSession: {
                let next = TranslationSession(
                    service: port,
                    settings: { store.settings },
                    recognizeImageText: { _ in .text("Recognized screenshot text") }
                )
                currentSession = next
                return next
            },
            favoriteStore: favoriteStore
        )
        controller.show(image: makeTestImage(), selectionFrame: nil)
        let session = try XCTUnwrap(currentSession)
        await waitUntil { session.phase?.content == .done }
        let window = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.panelWindowNumber)))
        let host = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> }.first)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        await waitUntil { self.nativeAccessibleElement(containing: "更多操作", in: window) != nil }

        XCTAssertNotNil(nativeAccessibleElement(containing: "更多操作", in: window), "截图模式与服务切换统一收进更多菜单")
        XCTAssertNil(nativeAccessibleElement(containing: "截图翻译方式：本地识字", in: window), "单行顶栏不再堆叠独立截图模式下拉")
        XCTAssertNotNil(nativeAccessibleElement(containing: "朗读译文", in: window), "截图面板保留朗读译文")
        XCTAssertNil(nativeAccessibleElement(containing: "复制原文", in: window), "截图面板不显示复制原文")
        XCTAssertNil(nativeAccessibleElement(containing: "朗读原文", in: window), "截图面板不显示朗读原文")
        XCTAssertNil(nativeAccessibleElement(containing: "展开原文", in: window), "截图面板不显示展开原文")
        XCTAssertNil(nativeAccessibleElement(containing: "替换原文", in: window), "截图面板不显示替换原文")
        let headerHeight = (controller.sizingModuleForTesting?.resultHeaderHeight ?? 0) - PanelSizing.regularSpacing
        XCTAssertLessThanOrEqual(headerHeight, 36, "截图面板顶栏锁定单行高度")

        host.rootView.actions.onFavorite(try XCTUnwrap(session.phase))
        XCTAssertEqual(favoriteStore.favorites.count, 1)
        XCTAssertNil(favoriteStore.favorites.first?.original, "截图收藏不存识别原文")
        XCTAssertEqual(favoriteStore.favorites.first?.fromScreenshot, true, "截图收藏标记截图来源")
        XCTAssertEqual(favoriteStore.favorites.first?.translation, "识字译文结果")

        let execution = try XCTUnwrap(controller.execution)
        XCTAssertTrue(execution.execute(.changeScreenshotMode(.vision)))
        await waitUntil { session.phase?.content == .done && session.phase?.screenshotMode == .vision }
        let updatedPhase = try XCTUnwrap(session.phase)
        let updatedPresentation = PanelPresentation(input: PanelPresentationInput(phase: updatedPhase))
        XCTAssertEqual(updatedPhase.screenshotMode, .vision)
        XCTAssertTrue(updatedPresentation.canChangeScreenshotMode)
        XCTAssertEqual(store.screenshotTranslationMode, ScreenshotTranslationMode.localRecognition, "面板内单次切换不改动全局默认设置")
    }

    func testScreenshotPanelDisplaysIncompleteReasonRetainsCopyablePartialTranslationAndSupportsManualRetryAcrossModes() async throws {
        var settings = LLMSettings()
        settings.apiProtocol = .openAI
        settings.baseURL = "https://unit.test/v4"
        settings.model = "glm-4.6"
        settings.apiKey = "sk-test"
        let favoriteStore = FavoriteStore(inMemory: true)
        let service = TranslationService(session: URLProtocolStub.makeSession())

        var currentSession: TranslationSession?
        controller = TranslationPanelController(
            settings: { settings },
            makeSession: {
                let next = TranslationSession(
                    service: service,
                    settings: { settings },
                    recognizeImageText: { _ in .text("Screenshot source text") },
                    deltaFlushInterval: 0
                )
                currentSession = next
                return next
            },
            favoriteStore: favoriteStore
        )

        URLProtocolStub.install(.init(status: 200, chunks: [
            Data("data: {\"choices\":[{\"delta\":{\"content\":\"半截本地识字译文\"},\"finish_reason\":\"length\"}]}\n\ndata: [DONE]\n\n".utf8),
        ]))
        controller.show(image: makeTestImage(), selectionFrame: nil)
        let session = try XCTUnwrap(currentSession)
        await waitUntil {
            if case .failed = session.phase?.content { return true }
            return false
        }

        let window = try XCTUnwrap(NSApp.window(withWindowNumber: try XCTUnwrap(controller.panelWindowNumber)))
        let host = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> }.first)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        await waitUntil {
            self.nativeAccessibleElement(containing: "半截本地识字译文", in: window) != nil
                && self.nativeAccessibleElement(containing: "输出长度上限", in: window) != nil
        }

        let partialPhase = try XCTUnwrap(session.phase)
        XCTAssertEqual(partialPhase.translation, "半截本地识字译文")
        XCTAssertTrue(PanelPresentation.canCopy(phase: partialPhase), "半截失败译文在窗口中仍可复制")
        host.rootView.actions.onCopy(partialPhase.translation)
        await waitUntil { self.nativeAccessibleElement(containing: "已复制", in: window) != nil }
        host.rootView.actions.onFavorite(partialPhase)
        XCTAssertTrue(favoriteStore.favorites.isEmpty, "未完成译文不可收藏")

        URLProtocolStub.install(.init(status: 200, chunks: [
            Data("data: {\"choices\":[{\"delta\":{\"content\":\"重试后完整识字译文\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8),
        ]))
        let execution = try XCTUnwrap(controller.execution)
        XCTAssertTrue(execution.execute(.resend))
        await waitUntil { session.phase?.content == .done }
        host.layoutSubtreeIfNeeded()
        await waitUntil { self.nativeAccessibleElement(containing: "重试后完整识字译文", in: window) != nil }
        XCTAssertEqual(session.phase?.translation, "重试后完整识字译文")
        XCTAssertNil(nativeAccessibleElement(containing: "输出长度上限", in: window), "手动重试成功后清除未完成提示")

        settings.apiProtocol = .anthropic
        settings.anthropicMaxOutputTokens = 65_536
        URLProtocolStub.install(.init(status: 200, chunks: [
            Data("""
            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"半截模型看图译文"}}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"refusal"}}

            event: message_stop
            data: {"type":"message_stop"}

            """.utf8),
        ]))
        XCTAssertTrue(execution.execute(.changeScreenshotMode(.vision)))
        await waitUntil {
            if case .failed = session.phase?.content, session.phase?.screenshotMode == .vision { return true }
            return false
        }
        host.layoutSubtreeIfNeeded()
        await waitUntil {
            self.nativeAccessibleElement(containing: "半截模型看图译文", in: window) != nil
                && self.nativeAccessibleElement(containing: "拒绝", in: window) != nil
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            Data("""
            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"模型看图重试完整译文"}}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}

            event: message_stop
            data: {"type":"message_stop"}

            """.utf8),
        ]))
        XCTAssertTrue(execution.execute(.resend))
        await waitUntil { session.phase?.content == .done }
        host.layoutSubtreeIfNeeded()
        await waitUntil { self.nativeAccessibleElement(containing: "模型看图重试完整译文", in: window) != nil }
        XCTAssertEqual(session.phase?.translation, "模型看图重试完整译文")
    }

    func testVisionModeNeverCachesWhileLocalRecognitionCachesAcrossPanelPresentations() async throws {
        let sharedCache = SessionTranslationCache()
        let port = MockTranslationPort()
        var settings = LLMSettings()
        settings.screenshotTranslationMode = .vision
        settings.automaticallySelectTargetLanguage = true

        let recognizer = LevelProbeTextRecognizer { level in
            level == .fast ? .text("Fast English preview") : .text("Accurate English sentence")
        }
        var currentSession: TranslationSession?
        controller = TranslationPanelController(
            settings: { settings },
            makeSession: {
                let next = TranslationSession(
                    service: port,
                    settings: { settings },
                    cache: sharedCache,
                    textRecognizer: recognizer,
                    deltaFlushInterval: 0
                )
                currentSession = next
                return next
            },
            reduceMotion: { true }
        )

        port.enqueue(.deltas(["首次看图译文"]))
        controller.show(image: makeTestImage(), selectionFrame: nil)
        let firstSession = try XCTUnwrap(currentSession)
        await waitUntil { firstSession.phase?.content == .done }
        XCTAssertEqual(recognizer.levels, [.fast])
        XCTAssertEqual(port.imageCalls.count, 1)
        XCTAssertEqual(sharedCache.count, 0, "模型看图结果绝不写入会话缓存")

        port.enqueue(.deltas(["二次看图译文"]))
        controller.show(image: makeTestImage(), selectionFrame: nil)
        let secondSession = try XCTUnwrap(currentSession)
        await waitUntil { secondSession.phase?.content == .done }
        XCTAssertEqual(port.imageCalls.count, 2, "模型看图结果不命中缓存")

        port.enqueue(.deltas(["首次精识译文"]))
        let execution = try XCTUnwrap(controller.execution)
        XCTAssertTrue(execution.execute(.changeScreenshotMode(.localRecognition)))
        await waitUntil { secondSession.phase?.content == .done && secondSession.phase?.screenshotMode == .localRecognition }
        XCTAssertEqual(recognizer.levels, [.fast, .fast, .accurate])
        XCTAssertEqual(port.calls.map(\.text), ["Accurate English sentence"])
        XCTAssertEqual(sharedCache.count, 1)

        settings.screenshotTranslationMode = .localRecognition
        controller.show(image: makeTestImage(), selectionFrame: nil)
        let thirdSession = try XCTUnwrap(currentSession)
        await waitUntil { thirdSession.phase?.content == .done }
        XCTAssertEqual(thirdSession.phase?.translation, "首次精识译文")
        XCTAssertEqual(port.calls.count, 1, "本地识字截图命中会话缓存后不再发云端请求")
    }
}
