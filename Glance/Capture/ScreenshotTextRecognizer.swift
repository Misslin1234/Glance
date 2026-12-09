import CoreGraphics
import Foundation
import Vision

enum ScreenshotTextRecognition: Equatable, Sendable {
    case recognized(text: String, detectedLanguage: DetectedLanguage?)
    case empty
    case failed

    static func text(_ text: String, detectedLanguage: DetectedLanguage? = nil) -> Self {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        return .recognized(text: text, detectedLanguage: detectedLanguage ?? LocalLanguageDetector.detect(text))
    }
}

struct RecognizedTextFragment: Equatable, Sendable {
    var text: String
    var boundingBox: CGRect
}

protocol ScreenshotTextRecognizing: Sendable {
    func recognize(in image: CapturedImage, level: ScreenshotTextRecognizer.RecognitionLevel) async -> ScreenshotTextRecognition
}

extension ScreenshotTextRecognizing {
    func recognize(in image: CapturedImage) async -> ScreenshotTextRecognition {
        await recognize(in: image, level: .accurate)
    }
}

enum ScreenshotTextRecognizer {
    enum RecognitionLevel: Equatable, Sendable { case accurate, fast }

    static func makeRequest(level: RecognitionLevel = .accurate) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        // Apple Vision 的 .fast 档仅支持拉丁语系，无法识别中日韩文字；
        // .fast 档保持 .accurate 识别器并关闭语言纠错，兼顾速度与 CJK 自动语种识别。
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = level == .accurate
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        return request
    }

    static func recognize(
        in image: CapturedImage,
        level: RecognitionLevel = .accurate
    ) async -> ScreenshotTextRecognition {
        guard let cgImage = image.cgImage else { return .failed }
        let canceller = VisionRequestCanceller()
        let worker = Task.detached(priority: .userInitiated) { () -> ScreenshotTextRecognition in
            guard !Task.isCancelled else { return .failed }
            guard cgImage.width >= 3, cgImage.height >= 3 else { return .empty }
            let request = makeRequest(level: level)
            canceller.attach(request)
            defer { canceller.clear() }
            guard !Task.isCancelled else { return .failed }
            do { try VNImageRequestHandler(cgImage: cgImage).perform([request]) } catch { return .failed }
            guard !Task.isCancelled else { return .failed }
            let fragments = (request.results ?? []).compactMap { observation -> RecognizedTextFragment? in
                guard let candidate = observation.topCandidates(1).first?.string else { return nil }
                return RecognizedTextFragment(text: candidate, boundingBox: observation.boundingBox)
            }
            let assembled = assembleRecognizedText(from: fragments)
            guard !assembled.isEmpty else { return .empty }
            return .recognized(text: assembled, detectedLanguage: LocalLanguageDetector.detect(assembled))
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
            canceller.cancel()
        }
    }

    static func assembleRecognizedText(from fragments: [RecognizedTextFragment]) -> String {
        let sorted = fragments.compactMap { fragment -> RecognizedTextFragment? in
            let trimmed = fragment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : RecognizedTextFragment(text: trimmed, boundingBox: fragment.boundingBox)
        }.sorted { lhs, rhs in
            let a = lhs.boundingBox
            let b = rhs.boundingBox
            return (-a.midY, a.minX, a.width, a.height, lhs.text) < (-b.midY, b.minX, b.width, b.height, rhs.text)
        }
        guard !sorted.isEmpty else { return "" }

        var lines: [(fragments: [RecognizedTextFragment], minY: CGFloat, maxY: CGFloat)] = []
        for fragment in sorted {
            let box = fragment.boundingBox
            if var current = lines.last {
                let refHeight = min(max(current.maxY - current.minY, 0.001), max(box.height, 0.001))
                let sameBand = abs(box.midY - (current.minY + current.maxY) * 0.5) <= refHeight * 0.5
                let overlapsX = current.fragments.contains { existing in
                    let overlap = min(existing.boundingBox.maxX, box.maxX) - max(existing.boundingBox.minX, box.minX)
                    return overlap > min(existing.boundingBox.width, box.width) * 0.3
                }
                if sameBand && !overlapsX {
                    current.fragments.append(fragment)
                    current.minY = min(current.minY, box.minY)
                    current.maxY = max(current.maxY, box.maxY)
                    lines[lines.count - 1] = current
                    continue
                }
            }
            lines.append(([fragment], box.minY, box.maxY))
        }

        return lines.map { line in
            line.fragments.sorted { $0.boundingBox.minX < $1.boundingBox.minX }.reduce("") { acc, fragment in
                guard !acc.isEmpty else { return fragment.text }
                return shouldJoinWithoutSpace(left: acc, right: fragment.text) ? acc + fragment.text : acc + " " + fragment.text
            }
        }.joined(separator: "\n")
    }

    private static func shouldJoinWithoutSpace(left: String, right: String) -> Bool {
        guard let last = left.unicodeScalars.last, let first = right.unicodeScalars.first else { return false }
        return isCJKScalar(last) && isCJKScalar(first)
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x2FA1F: true
        default: false
        }
    }
}

private final class VisionRequestCanceller: @unchecked Sendable {
    private let lock = NSLock()
    private var request: VNRecognizeTextRequest?
    private var isCancelled = false

    func attach(_ request: VNRecognizeTextRequest) {
        if lock.withLock({ self.request = request; return isCancelled }) { request.cancel() }
    }

    func cancel() {
        lock.withLock { isCancelled = true; return request }?.cancel()
    }

    func clear() {
        lock.withLock { request = nil }
    }
}
