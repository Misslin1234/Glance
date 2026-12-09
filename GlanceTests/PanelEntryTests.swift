import XCTest
@testable import Glance

/// 面板入口（工单 #51）：入口 → 会话发起的映射与差异推导单源。
/// 目标语言的解析是会话内部策略（架构评审候选⑦ 的地盘），既有会话测试已盖，
/// 这里只钉「哪种入口触发哪种发起、透传什么」。
@MainActor
final class PanelEntryTests: XCTestCase {
    /// 文本入口：原文、动作与无障碍选区上下文透传到服务调用（动作各查一遍，不共用默认值）。
    /// 会话单飞（第二次 translate 取消在飞请求），每入口独立会话。
    func testTextEntryPassesTextActionAndSelectionContextThrough() async {
        let cases: [(text: String, action: HintAction, context: String?)] = [
            ("hello world", .translate, "Say hello world to the team."),
            ("world", .explain, "Around the world."),
        ]
        for c in cases {
            let service = RecordingTranslationPort()
            let session = TranslationSession(service: service, settings: { LLMSettings() })
            PanelEntry.text(
                CapturedText(text: c.text, method: .accessibility, selectionContext: c.context),
                action: c.action
            )
            .start(session: session)
            await waitUntil { !service.textCalls.isEmpty }
            XCTAssertEqual(service.textCalls.map(\.text), [c.text])
            XCTAssertEqual(service.textCalls.map(\.action), [c.action])
            XCTAssertEqual(service.textCalls.map(\.selectionContext), [c.context])
            XCTAssertTrue(service.imageCalls.isEmpty)
        }
    }

    /// 截图入口：默认走本机识字后的文本流，显式切「模型看图」走图像流。
    func testImageEntryStartsImageTranslation() async {
        let image = CapturedImage(pngData: Data([0x89, 0x50]), pixelSize: CGSize(width: 2, height: 2))
        let localService = RecordingTranslationPort()
        let localSession = TranslationSession(
            service: localService,
            settings: { LLMSettings() },
            recognizeImageText: { _ in .text("Recognized text") }
        )
        PanelEntry.image(image, selectionFrame: CGRect(x: 1, y: 2, width: 3, height: 4))
            .start(session: localSession)
        await waitUntil { !localService.textCalls.isEmpty }
        XCTAssertEqual(localService.textCalls.map(\.text), ["Recognized text"])
        XCTAssertTrue(localService.imageCalls.isEmpty)

        let visionService = RecordingTranslationPort()
        let visionSession = TranslationSession(
            service: visionService,
            settings: { LLMSettings(screenshotTranslationMode: .vision) }
        )
        PanelEntry.image(image, selectionFrame: CGRect(x: 1, y: 2, width: 3, height: 4))
            .start(session: visionSession)
        await waitUntil { !visionService.imageCalls.isEmpty }
        XCTAssertEqual(visionService.imageCalls, [image])
        XCTAssertTrue(visionService.textCalls.isEmpty)
    }

    /// 面板定位与焦点策略：文本与截图取词跟随选区，钉住替换保持原位，弹出时不抢 key 焦点。
    func testPlacementAndKeyActivationPerEntry() {
        let textFrame = CGRect(x: 10, y: 20, width: 30, height: 8)
        let imageFrame = CGRect(x: 1, y: 2, width: 300, height: 200)
        let pinnedFrame = CGRect(x: 800, y: 500, width: 440, height: 420)
        let textEntry = PanelEntry.text(
            CapturedText(text: "hi", method: .accessibility, frame: textFrame),
            action: .translate
        )
        let imageEntry = PanelEntry.image(
            CapturedImage(pngData: Data(), pixelSize: CGSize(width: 1, height: 1)),
            selectionFrame: imageFrame
        )
        XCTAssertEqual(textEntry.placement, .selection(textFrame))
        XCTAssertEqual(imageEntry.placement, .selection(imageFrame))
        XCTAssertEqual(textEntry.replacementPlacement(pinnedFrame: pinnedFrame), .pinned(pinnedFrame))
        XCTAssertEqual(imageEntry.replacementPlacement(pinnedFrame: pinnedFrame), .pinned(pinnedFrame))
        XCTAssertEqual(textEntry.replacementPlacement(pinnedFrame: nil), .selection(textFrame))
        XCTAssertFalse(textEntry.activatesKeyOnAppear)
        XCTAssertFalse(imageEntry.activatesKeyOnAppear)
    }

    /// 替换资格：仅可替换文本入口可替换原文；只读无障碍选区、截图与输入来源不可替换。
    func testOnlyReplaceableTextEntryCanReplaceOriginal() {
        XCTAssertTrue(
            PanelEntry.text(CapturedText(text: "hi", method: .accessibility), action: .translate)
                .canReplaceOriginal
        )
        XCTAssertFalse(
            PanelEntry.text(
                CapturedText(text: "hi", method: .accessibility, isReplaceable: false),
                action: .translate
            ).canReplaceOriginal,
            "只读无障碍选区不可替换"
        )
        XCTAssertFalse(
            PanelEntry.image(
                CapturedImage(pngData: Data(), pixelSize: CGSize(width: 1, height: 1)),
                selectionFrame: nil
            ).canReplaceOriginal
        )
        XCTAssertFalse(TranslationSession.Origin.input.canReplaceOriginal)
    }
}

/// 记录型翻译端口替身：流立即结束（会话终态 done），只记调用参数。
private final class RecordingTranslationPort: TranslationPort, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedTextCalls: [(text: String, action: HintAction, selectionContext: String?)] = []
    private var recordedImageCalls: [CapturedImage] = []

    var textCalls: [(text: String, action: HintAction, selectionContext: String?)] {
        lock.lock(); defer { lock.unlock() }
        return recordedTextCalls
    }

    var imageCalls: [CapturedImage] {
        lock.lock(); defer { lock.unlock() }
        return recordedImageCalls
    }

    func stream(text: String, action: HintAction, settings: LLMSettings) throws -> LLMStream {
        try stream(text: text, action: action, settings: settings, dictionaryEntry: nil, selectionContext: nil)
    }

    func stream(
        text: String,
        action: HintAction,
        settings: LLMSettings,
        dictionaryEntry: LocalDictionary.Entry?,
        selectionContext: String?
    ) throws -> LLMStream {
        lock.lock()
        recordedTextCalls.append((text, action, selectionContext))
        lock.unlock()
        return LLMStream { $0.finish() }
    }

    func stream(image: CapturedImage, settings: LLMSettings) throws -> LLMStream {
        lock.lock()
        recordedImageCalls.append(image)
        lock.unlock()
        return LLMStream { $0.finish() }
    }
}
