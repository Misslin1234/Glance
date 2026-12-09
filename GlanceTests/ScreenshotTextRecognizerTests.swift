import AppKit
import os
import XCTest
@testable import Glance

@MainActor
final class ScreenshotTextRecognizerTests: TranslationSessionTestCase {
    func testCancelledImageRecognitionCannotSendOrOverwriteReplacementAndLatencyExcludesPreparation() async {
        let port = MockTranslationPort()
        var pendingRecognition: CheckedContinuation<Void, Never>?
        let session = TranslationSession(service: port, settings: {
            var settings = LLMSettings()
            settings.automaticallySelectTargetLanguage = true
            return settings
        }, recognizeImageText: { _ in
            await withCheckedContinuation { pendingRecognition = $0 }
            return .recognized(text: "hello", detectedLanguage: .corrected(.english))
        })
        session.translate(image: makeTestImage())
        await waitUntil { pendingRecognition != nil }
        XCTAssertEqual(session.phase?.content, .detectingLanguage)
        XCTAssertNil(session.firstTokenLatency.startedAt, "首字延迟不包含本机识字等待")
        session.cancel()
        XCTAssertEqual(session.phase?.content, .cancelled)
        session.translate("新的文本请求")
        await waitUntil { session.phase?.content == .done }
        let replacement = session.phase
        pendingRecognition?.resume()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(session.phase, replacement)
        XCTAssertTrue(port.imageCalls.isEmpty)
        XCTAssertEqual(port.calls.map(\.text), ["新的文本请求"])
        XCTAssertNotNil(session.firstTokenLatency.milliseconds)
    }

    func testImageSessionDefaultsToLocalRecognitionAndSendsTextPort() async {
        makeSession(recognizeImageText: { _ in .text("Hello from image") })
        let image = makeTestImage()
        service.enqueue(.deltas(["来自本地识字的问候"]))
        session.translate(image: image)

        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "来自本地识字的问候")
        XCTAssertEqual(session.phase?.origin, .screenshot)
        XCTAssertEqual(session.phase?.screenshotMode, .localRecognition)
        XCTAssertEqual(session.phase?.original, "", "截图会话不在原文区填入识别文本")
        XCTAssertEqual(session.phase?.image, image, "图像随会话保留，供切到模型看图重发")
        XCTAssertEqual(session.phase?.action, .translate, "截图会话动作固定「译」")
        XCTAssertEqual(service.calls.map(\.text), ["Hello from image"])
        XCTAssertTrue(service.imageCalls.isEmpty, "默认本地识字不调多模态图片接口")
    }

    func testImageSessionVisionModeSendsImagePort() async {
        var recognitionCalls = 0
        makeSession(recognizeImageText: { _ in
            recognitionCalls += 1
            return .text("should not be called")
        })
        currentSettings.screenshotTranslationMode = .vision
        let image = makeTestImage()
        service.enqueue(.deltas(["你好"]))
        session.translate(image: image)

        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "你好")
        XCTAssertEqual(session.phase?.screenshotMode, .vision)
        XCTAssertEqual(session.phase?.image, image)
        XCTAssertEqual(session.phase?.action, .translate)
        XCTAssertEqual(recognitionCalls, 0, "固定目标方向的模型看图无需先跑本机识字")
        XCTAssertTrue(service.calls.isEmpty, "模型看图不走文本端口")
        XCTAssertEqual(service.imageCalls.count, 1)
    }

    func testImageSessionReusesRecognizedTextAndImageAcrossResendsAndModeSwitches() async {
        var recognitionCalls = 0
        makeSession(recognizeImageText: { _ in
            recognitionCalls += 1
            return .text("Recognized once")
        })
        let image = makeTestImage()
        session.translate(image: image)
        await waitUntil { self.service.calls.count == 1 && self.session.phase?.content == .done }
        XCTAssertEqual(recognitionCalls, 1)

        session.resend()
        await waitUntil { self.service.calls.count == 2 && self.session.phase?.content == .done }
        session.resend(intent: .target(.english))
        await waitUntil { self.service.calls.count == 3 && self.session.phase?.content == .done }
        session.resend(action: .explain)
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertEqual(recognitionCalls, 1, "同图重译和改语言复用已识别文字")
        XCTAssertEqual(service.calls.map(\.text), Array(repeating: "Recognized once", count: 3))
        XCTAssertEqual(
            service.calls.map(\.settings.targetLanguage),
            [.simplifiedChinese, .simplifiedChinese, .english]
        )
        XCTAssertEqual(session.phase?.action, .translate, "动作覆盖不适用截图会话")

        XCTAssertFalse(session.setScreenshotMode(.localRecognition))
        XCTAssertEqual(service.calls.count, 3)

        XCTAssertTrue(session.setScreenshotMode(.vision))
        await waitUntil { self.service.imageCalls.count == 1 && self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.screenshotMode, .vision)
        XCTAssertEqual(service.imageCalls.first?.image, image)
        XCTAssertEqual(service.imageCalls.first?.settings.targetLanguage, .english, "切方式保留当前面板语言")
        XCTAssertEqual(recognitionCalls, 1)

        XCTAssertTrue(session.setScreenshotMode(.localRecognition))
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertEqual(session.phase?.screenshotMode, .localRecognition)
        XCTAssertEqual(session.phase?.targetLanguage, .english)
        XCTAssertEqual(service.calls.count, 3, "切回本地识字命中已有会话缓存")
        XCTAssertEqual(recognitionCalls, 1, "切回本地识字仍复用同图缓存的识别文本")

        session.resend()
        await waitUntil { self.service.calls.count == 4 && self.session.phase?.content == .done }
        XCTAssertEqual(service.calls.last?.text, "Recognized once")
        XCTAssertEqual(service.calls.last?.settings.targetLanguage, .english)
        XCTAssertEqual(recognitionCalls, 1, "显式重发绕过译文缓存但继续复用高精度识字文本")
    }

    func testImageSessionEmptyOrFailedRecognitionDoesNotSendAndSupportsRetryOrVisionFallback() async {
        var attempt = 0
        makeSession(recognizeImageText: { _ in
            attempt += 1
            switch attempt {
            case 1: return .empty
            case 2: return .failed
            default: return .text("Recovered text")
            }
        })
        let image = makeTestImage()

        session.translate(image: image)
        await waitUntil {
            self.session.phase?.content == .failed(TranslationSession.screenshotEmptyTextMessage)
        }
        XCTAssertTrue(service.calls.isEmpty)
        XCTAssertTrue(service.imageCalls.isEmpty)

        session.resend()
        await waitUntil {
            self.session.phase?.content == .failed(TranslationSession.screenshotRecognitionFailedMessage)
        }
        XCTAssertEqual(attempt, 2)
        XCTAssertTrue(service.calls.isEmpty)

        service.enqueue(.deltas(["看图译文"]))
        XCTAssertTrue(session.setScreenshotMode(.vision))
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "看图译文")
        XCTAssertEqual(service.imageCalls.map(\.image), [image])

        service.enqueue(.deltas(["识字译文"]))
        XCTAssertTrue(session.setScreenshotMode(.localRecognition))
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(attempt, 3)
        XCTAssertEqual(service.calls.map(\.text), ["Recovered text"])
        XCTAssertEqual(session.phase?.translation, "识字译文")
    }

    func testImageSessionLocalRecognitionExactLimitSendsCompleteTextOnce() async {
        let text = String(repeating: "字", count: 30_000)
        makeSession(recognizeImageText: { _ in .text(text) })
        let image = makeTestImage()

        session.translate(image: image)
        await waitUntil { self.session.phase?.content == .done }

        XCTAssertEqual(service.calls.map(\.text), [text])
        XCTAssertTrue(service.imageCalls.isEmpty)
        XCTAssertEqual(session.phase?.recognizedCharacterCount, 30_000)
        XCTAssertEqual(session.phase?.original, "", "截图来源不在面板曝光识别原文")
    }

    func testImageSessionLocalRecognitionTooLongBlocksTextSendAndAllowsSwitchingToVision() async {
        let longText = String(repeating: "a", count: 30_001)
        var recognitionCalls = 0
        makeSession(recognizeImageText: { _ in
            recognitionCalls += 1
            return .text(longText)
        })
        let image = makeTestImage()

        session.translate(image: image)
        await waitUntil { self.session.phase?.content == .tooLong }
        XCTAssertEqual(session.phase?.recognizedCharacterCount, 30_001)
        XCTAssertEqual(session.phase?.original, "", "截图超长也不在面板曝光识别原文")
        XCTAssertEqual(session.phase?.image, image)
        XCTAssertTrue(service.calls.isEmpty, "超长识别文本不发送请求")
        XCTAssertTrue(service.imageCalls.isEmpty, "超限不得自动切换为模型看图")

        service.enqueue(.deltas(["长图译文"]))
        XCTAssertTrue(session.setScreenshotMode(.vision))
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(session.phase?.screenshotMode, .vision)
        XCTAssertEqual(session.phase?.translation, "长图译文")
        XCTAssertNil(session.phase?.recognizedCharacterCount)
        XCTAssertEqual(service.imageCalls.map(\.image), [image])

        XCTAssertTrue(session.setScreenshotMode(.localRecognition))
        XCTAssertEqual(session.phase?.content, .tooLong)
        XCTAssertEqual(session.phase?.recognizedCharacterCount, 30_001)
        XCTAssertEqual(recognitionCalls, 1, "切回本地识字仍保留完整识别结果")
        XCTAssertTrue(service.calls.isEmpty)
    }

    func testImageSessionFailureKeepsImageForResend() async {
        makeSession()
        currentSettings.screenshotTranslationMode = .vision
        let image = makeTestImage()
        service.enqueue(.fail("当前模型 m 不支持图片输入"))
        session.translate(image: image)
        await waitUntil { self.session.phase?.content == .failed("当前模型 m 不支持图片输入") }
        XCTAssertEqual(session.phase?.image, image)

        service.enqueue(.deltas(["好了"]))
        session.resend()
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(service.imageCalls.map(\.image), [image, image], "失败后可同图重发")
    }

    func testAutomaticImageDirectionWaitsForLocalTextRecognitionAndAllowsManualFallback() async {
        makeSession(recognizeImageText: { _ in .empty })
        currentSettings.screenshotTranslationMode = .vision
        currentSettings.automaticallySelectTargetLanguage = true
        let image = makeTestImage()

        session.translate(image: image)
        await waitUntil { self.session.phase?.content == .languageUnrecognized }
        XCTAssertTrue(service.imageCalls.isEmpty, "本机未识别到文字时不应猜测方向并发送")

        session.resend(intent: .target(.simplifiedChinese))
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(service.imageCalls.first?.settings.targetLanguage, .simplifiedChinese)
    }

    func testAutomaticImageDirectionUpgradesFastVisionRecognitionWhenSwitchingToLocalMode() async {
        let recognizer = RecordingTextRecognizerStub(resultForLevel: { level in
            level == .fast ? .text("请检查 API 配置") : .text("请检查 API endpoint 的配置")
        })
        makeSession(textRecognizer: recognizer)
        currentSettings.screenshotTranslationMode = .vision
        currentSettings.automaticallySelectTargetLanguage = true
        let image = makeTestImage()

        session.translate(image: image)
        await waitUntil { self.service.imageCalls.count == 1 && self.session.phase?.content == .done }
        XCTAssertEqual(recognizer.levels, [.fast])
        XCTAssertEqual(service.imageCalls.first?.settings.targetLanguage, .english)

        XCTAssertTrue(session.setScreenshotMode(.localRecognition))
        await waitUntil { self.service.calls.count == 1 && self.session.phase?.content == .done }
        XCTAssertEqual(recognizer.levels, [.fast, .accurate], "从模型看图切到本地识字须重跑高精度识字")
        XCTAssertEqual(service.calls.first?.text, "请检查 API endpoint 的配置")
        XCTAssertEqual(service.calls.first?.settings.targetLanguage, .english)

        XCTAssertTrue(session.setScreenshotMode(.vision))
        await waitUntil { self.service.imageCalls.count == 2 && self.session.phase?.content == .done }
        XCTAssertTrue(session.setScreenshotMode(.localRecognition))
        XCTAssertEqual(session.phase?.content, .done)
        XCTAssertEqual(recognizer.levels, [.fast, .accurate], "高精度识字结果在后续来回切换时持续复用")
    }

    func testAssembleRecognizedTextOrdersLinesAndColumns() {
        let fragments = [
            RecognizedTextFragment(text: "world", boundingBox: CGRect(x: 0.45, y: 0.72, width: 0.3, height: 0.1)),
            RecognizedTextFragment(text: "第二行", boundingBox: CGRect(x: 0.10, y: 0.25, width: 0.3, height: 0.1)),
            RecognizedTextFragment(text: "Hello", boundingBox: CGRect(x: 0.10, y: 0.73, width: 0.3, height: 0.1)),
            RecognizedTextFragment(text: "内容", boundingBox: CGRect(x: 0.42, y: 0.24, width: 0.3, height: 0.1)),
        ]
        XCTAssertEqual(
            ScreenshotTextRecognizer.assembleRecognizedText(from: fragments),
            "Hello world\n第二行内容"
        )
    }

    func testRecognizedTextReadingOrderDoesNotDependOnObservationOrder() {
        let fragments = [
            RecognizedTextFragment(text: "A", boundingBox: CGRect(x: 0.8, y: 0.75, width: 0.1, height: 0.1)),
            RecognizedTextFragment(text: "B", boundingBox: CGRect(x: 0.4, y: 0.71, width: 0.1, height: 0.1)),
            RecognizedTextFragment(text: "C", boundingBox: CGRect(x: 0, y: 0.67, width: 0.1, height: 0.1)),
        ]
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            XCTAssertEqual(
                ScreenshotTextRecognizer.assembleRecognizedText(from: order.map { fragments[$0] }),
                "B A\nC",
                "相同文字框的阅读顺序不应随 Vision 输入顺序改变：\(order)"
            )
        }
    }

    func testRealVisionRecognizerHandlesRenderedTextBlankAndInvalidImages() async throws {
        let tinyBlank = await ScreenshotTextRecognizer.recognize(in: try makeBlankImage(size: NSSize(width: 2, height: 1)))
        XCTAssertEqual(tinyBlank, .empty, "极小空白图应返回 .empty")

        let solidBlank = try makeBlankImage(size: NSSize(width: 160, height: 80))
        let blankResult = await ScreenshotTextRecognizer.recognize(in: solidBlank)
        XCTAssertEqual(blankResult, .empty, "纯色空白图应返回 .empty")

        let invalid = await ScreenshotTextRecognizer.recognize(
            in: CapturedImage(pngData: Data([0x00, 0x01, 0x02]), pixelSize: CGSize(width: 10, height: 10))
        )
        XCTAssertEqual(invalid, .failed, "无法解码的 PNG 应返回 .failed")

        let rendered = try makeRenderedTextImage("Hello Glance Vision")
        let result = await ScreenshotTextRecognizer.recognize(in: rendered)
        guard case .recognized(let text, let detected) = result else {
            return XCTFail("清晰文字截图应识别成功，实际：\(result)")
        }
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Hello"), "识别结果应包含 Hello，实际：\(text)")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Glance"), "识别结果应包含 Glance，实际：\(text)")
        XCTAssertEqual(detected?.languageCode, "en")

        let complex = try makeRenderedLinesImage([
            "Formula: E = mc2",
            "Column1   Column2",
        ])
        let complexResult = await ScreenshotTextRecognizer.recognize(in: complex)
        guard case .recognized(let complexText, _) = complexResult else {
            return XCTFail("复杂多行/公式排版截图应识别成功，实际：\(complexResult)")
        }
        XCTAssertTrue(complexText.localizedCaseInsensitiveContains("Formula"), "复杂排版应包含 Formula，实际：\(complexText)")
        XCTAssertTrue(complexText.contains("\n"), "多行排版应保留换行，实际：\(complexText)")

        let cgRendered = try makeRenderedTextCGImage("Direct Bitmap Text")
        XCTAssertNotNil(cgRendered.cgImage)
        let cgResult = await ScreenshotTextRecognizer.recognize(in: cgRendered)
        guard case .recognized(let cgText, _) = cgResult else {
            return XCTFail("独立位图直通识字应成功，实际：\(cgResult)")
        }
        XCTAssertTrue(cgText.localizedCaseInsensitiveContains("Direct"), "直通位图识别结果应包含 Direct，实际：\(cgText)")
        XCTAssertTrue(cgText.localizedCaseInsensitiveContains("Bitmap"), "直通位图识别结果应包含 Bitmap，实际：\(cgText)")
        cgRendered.releasePixels()
        XCTAssertNil(cgRendered.cgImage)
        XCTAssertTrue(cgRendered.pngData.isEmpty)
        let releasedResult = await ScreenshotTextRecognizer.recognize(in: cgRendered)
        XCTAssertEqual(releasedResult, .failed, "释放像素后识字应返回 .failed")
    }

    func testRecognitionLevelConfiguresFastAndAccurateRequestsAndRecognizesText() async throws {
        let accurateRequest = ScreenshotTextRecognizer.makeRequest(level: .accurate)
        XCTAssertEqual(accurateRequest.recognitionLevel, .accurate)
        XCTAssertTrue(accurateRequest.usesLanguageCorrection)

        let fastRequest = ScreenshotTextRecognizer.makeRequest(level: .fast)
        XCTAssertEqual(fastRequest.recognitionLevel, .accurate, "Vision .fast 不支持中日韩文，fast 档改用 .accurate 且关闭语言校正")
        XCTAssertFalse(fastRequest.usesLanguageCorrection)

        let rendered = try makeRenderedTextImage("Hello Glance Vision")
        let fastResult = await ScreenshotTextRecognizer.recognize(in: rendered, level: .fast)
        guard case .recognized(let text, let detected) = fastResult else {
            return XCTFail("fast 档清晰英文截图应识别成功，实际：\(fastResult)")
        }
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Hello"), "fast 档应包含 Hello，实际：\(text)")
        XCTAssertEqual(detected?.languageCode, "en")

        let cjkRendered = try makeRenderedTextImage("你好世界截图翻译")
        let cjkFastResult = await ScreenshotTextRecognizer.recognize(in: cjkRendered, level: .fast)
        guard case .recognized(let cjkText, let cjkDetected) = cjkFastResult else {
            return XCTFail("fast 档清晰中文截图应识别成功，实际：\(cjkFastResult)")
        }
        XCTAssertTrue(cjkText.contains("你好") || cjkText.contains("翻译"), "fast 档应识别中文字符，实际：\(cjkText)")
        XCTAssertEqual(cjkDetected?.languageCode, "zh-Hans")

        let stub = RecordingTextRecognizerStub()
        _ = await stub.recognize(in: rendered)
        _ = await stub.recognize(in: rendered, level: .fast)
        XCTAssertEqual(stub.levels, [.accurate, .fast])
    }

    private func makeRenderedTextCGImage(_ string: String) throws -> CapturedImage {
        let size = NSSize(width: 520, height: 100)
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width),
                pixelsHigh: Int(size.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 32),
            .foregroundColor: NSColor.black,
        ]
        (string as NSString).draw(at: NSPoint(x: 20, y: 30), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        let cgImage = try XCTUnwrap(rep.cgImage)
        return CapturedImage(cgImage: cgImage, pixelSize: size)
    }

    private func makeBlankImage(size: NSSize) throws -> CapturedImage {
        try makeBitmapImage(size: size) {}
    }

    private func makeRenderedTextImage(_ string: String) throws -> CapturedImage {
        try makeRenderedLinesImage([string])
    }

    private func makeRenderedLinesImage(_ lines: [String]) throws -> CapturedImage {
        let lineHeight: CGFloat = 56
        let size = NSSize(width: 520, height: max(100, CGFloat(lines.count) * lineHeight + 36))
        return try makeBitmapImage(size: size) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 32),
                .foregroundColor: NSColor.black,
            ]
            for (index, line) in lines.enumerated() {
                let y = size.height - CGFloat(index + 1) * lineHeight + 10
                (line as NSString).draw(at: NSPoint(x: 20, y: y), withAttributes: attributes)
            }
        }
    }

    private func makeBitmapImage(size: NSSize, draw: () -> Void) throws -> CapturedImage {
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width),
                pixelsHigh: Int(size.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        draw()
        NSGraphicsContext.restoreGraphicsState()
        let cgImage = try XCTUnwrap(rep.cgImage)
        return CapturedImage(cgImage: cgImage, pixelSize: size)
    }
}

private final class RecordingTextRecognizerStub: ScreenshotTextRecognizing {
    private let recordedLevels = OSAllocatedUnfairLock<[ScreenshotTextRecognizer.RecognitionLevel]>(initialState: [])
    private let resultForLevel: @Sendable (ScreenshotTextRecognizer.RecognitionLevel) -> ScreenshotTextRecognition

    init(
        resultForLevel: @escaping @Sendable (ScreenshotTextRecognizer.RecognitionLevel) -> ScreenshotTextRecognition = { _ in
            .text("stub")
        }
    ) {
        self.resultForLevel = resultForLevel
    }

    var levels: [ScreenshotTextRecognizer.RecognitionLevel] {
        recordedLevels.withLock { $0 }
    }

    func recognize(
        in image: CapturedImage,
        level: ScreenshotTextRecognizer.RecognitionLevel
    ) async -> ScreenshotTextRecognition {
        recordedLevels.withLock { $0.append(level) }
        return resultForLevel(level)
    }
}
