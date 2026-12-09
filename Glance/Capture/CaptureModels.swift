import AppKit
import ApplicationServices
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

enum CaptureMethod: String, Codable, Sendable {
    case accessibility
    case forced
}

struct CapturedSelection: Equatable, Sendable {
    var text: String
    var frame: CGRect?
    var sourcePID: pid_t? = nil
    var sourceIdentity: ProcessIdentity? = nil
    var sourceElement: CapturedAXElement? = nil
    var selectedRange: CapturedTextRange? = nil
    var isReplaceable: Bool = true
    var selectionContext: String? = nil
}

struct CapturedAXElement: @unchecked Sendable, Equatable {
    typealias AttributeSettableCheck = @Sendable (AXUIElement, CFString) -> (status: AXError, settable: Bool)

    let value: AXUIElement

    init(_ value: AXUIElement) { self.value = value }

    static func == (lhs: CapturedAXElement, rhs: CapturedAXElement) -> Bool {
        CFEqual(lhs.value, rhs.value)
    }

    nonisolated static func isWritable(
        _ element: AXUIElement,
        attributeSettable: AttributeSettableCheck? = nil,
        fallbackRole: (() -> String?)? = nil
    ) -> Bool {
        let attributes: [CFString] = [kAXSelectedTextAttribute as CFString, kAXValueAttribute as CFString]
        if let attributeSettable {
            return attributes.contains {
                let check = attributeSettable(element, $0)
                return check.status == .success && check.settable
            }
        }
        if let fallbackRole {
            let role = fallbackRole()
            return role != "AXWebArea" && role != "AXStaticText"
        }
        return attributes.contains { name in
            var settable: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(element, name, &settable) == .success && settable.boolValue
        }
    }
}

struct CapturedTextRange: Equatable, Sendable {
    var location: Int
    var length: Int
}

struct CapturedText: Equatable, Sendable {
    var text: String
    var method: CaptureMethod
    var frame: CGRect? = nil
    var sourcePID: pid_t? = nil
    var sourceIdentity: ProcessIdentity? = nil
    var sourceElement: CapturedAXElement? = nil
    var selectedRange: CapturedTextRange? = nil
    var isReplaceable: Bool = true
    var selectionContext: String? = nil

    nonisolated static func normalizedSelectionText(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func selectionTextMatches(live: String, captured: String) -> Bool {
        normalizedSelectionText(live) == captured
    }
}

extension CapturedText {
    init?(normalizing selection: CapturedSelection, method: CaptureMethod) {
        let text = Self.normalizedSelectionText(selection.text)
        guard !text.isEmpty else { return nil }
        self.init(selection: selection, text: text, method: method)
    }

    init(selection: CapturedSelection, text: String, method: CaptureMethod) {
        self.init(
            text: text,
            method: method,
            frame: selection.frame,
            sourcePID: selection.sourcePID,
            sourceIdentity: selection.sourceIdentity,
            sourceElement: selection.sourceElement,
            selectedRange: selection.selectedRange,
            isReplaceable: selection.isReplaceable,
            selectionContext: method == .accessibility ? selection.selectionContext : nil
        )
    }
}

struct EncodedVisionPayload: Equatable, Sendable {
    let mediaType: String
    let data: Data

    var base64Encoded: String { data.base64EncodedString() }
}

struct CapturedImage: Equatable, Sendable {
    static let maxVisionLongEdge = 1568
    static let visionJPEGQuality: CGFloat = 0.8

    private let pixels: ImagePixels
    var cgImage: CGImage? { pixels.image }
    var pngData: Data { pixels.data }
    var visionPayload: EncodedVisionPayload { pixels.visionPayload }
    var pixelSize: CGSize

    init(cgImage: CGImage, pixelSize: CGSize? = nil) {
        self.pixels = ImagePixels(cgImage: cgImage)
        self.pixelSize = pixelSize ?? CGSize(width: cgImage.width, height: cgImage.height)
    }

    init(pngData: Data, pixelSize: CGSize) {
        self.pixels = ImagePixels(pngData: pngData)
        self.pixelSize = pixelSize
    }

    var base64Encoded: String { pngData.base64EncodedString() }
    func releasePixels() { pixels.clear() }
    func sharesPixels(with other: CapturedImage) -> Bool { pixels === other.pixels }

    static func == (lhs: CapturedImage, rhs: CapturedImage) -> Bool {
        lhs.pixelSize == rhs.pixelSize && (lhs.sharesPixels(with: rhs) || lhs.pngData == rhs.pngData)
    }
}

private final class ImagePixels: Sendable {
    private struct State: Sendable {
        var cgImage: CGImage?
        var cachedPNGData: Data?
        var cachedVisionPayload: EncodedVisionPayload?
    }

    private let state: OSAllocatedUnfairLock<State>

    init(cgImage: CGImage) {
        self.state = OSAllocatedUnfairLock(initialState: State(cgImage: cgImage))
    }

    init(pngData: Data) {
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                cachedPNGData: pngData,
                cachedVisionPayload: EncodedVisionPayload(mediaType: "image/png", data: pngData)
            )
        )
    }

    var image: CGImage? { state.withLock { $0.cgImage } }

    var data: Data {
        let snapshot = state.withLock { ($0.cachedPNGData, $0.cgImage) }
        if let cached = snapshot.0 { return cached }
        guard let source = snapshot.1 else { return Data() }
        let encoded = Self.encode(source, type: .png)
        return state.withLock {
            if let cached = $0.cachedPNGData { return cached }
            guard $0.cgImage != nil else { return Data() }
            $0.cachedPNGData = encoded
            return encoded
        }
    }

    var visionPayload: EncodedVisionPayload {
        let snapshot = state.withLock { ($0.cachedVisionPayload, $0.cgImage, $0.cachedPNGData) }
        if let cached = snapshot.0 { return cached }
        guard let source = snapshot.1 else {
            return EncodedVisionPayload(mediaType: "image/png", data: snapshot.2 ?? Data())
        }
        let payload = Self.encodeVisionPayload(from: source, existingPNG: snapshot.2)
        return state.withLock {
            if let cached = $0.cachedVisionPayload { return cached }
            guard $0.cgImage != nil else { return EncodedVisionPayload(mediaType: "image/png", data: Data()) }
            $0.cachedVisionPayload = payload
            return payload
        }
    }

    func clear() {
        state.withLock {
            $0.cgImage = nil
            $0.cachedPNGData = Data()
            $0.cachedVisionPayload = EncodedVisionPayload(mediaType: "image/png", data: Data())
        }
    }

    private static func encodeVisionPayload(from source: CGImage, existingPNG: Data?) -> EncodedVisionPayload {
        let wasDownscaled = max(source.width, source.height) > CapturedImage.maxVisionLongEdge
        let prepared = downscaleIfNeeded(source, maxLongEdge: CapturedImage.maxVisionLongEdge)
        let jpeg = encode(prepared, type: .jpeg, quality: CapturedImage.visionJPEGQuality)
        if !jpeg.isEmpty {
            if !wasDownscaled, let existingPNG, !existingPNG.isEmpty, existingPNG.count < jpeg.count {
                return EncodedVisionPayload(mediaType: "image/png", data: existingPNG)
            }
            return EncodedVisionPayload(mediaType: "image/jpeg", data: jpeg)
        }
        if !wasDownscaled, let existingPNG, !existingPNG.isEmpty {
            return EncodedVisionPayload(mediaType: "image/png", data: existingPNG)
        }
        return EncodedVisionPayload(mediaType: "image/png", data: encode(prepared, type: .png))
    }

    private static func downscaleIfNeeded(_ image: CGImage, maxLongEdge: Int) -> CGImage {
        let longEdge = max(image.width, image.height)
        guard longEdge > maxLongEdge, image.width > 0, image.height > 0 else { return image }
        let scale = CGFloat(maxLongEdge) / CGFloat(longEdge)
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        let makeContext = { (space: CGColorSpace) in
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo)
        }
        guard let context = (image.colorSpace.flatMap(makeContext)) ?? makeContext(CGColorSpaceCreateDeviceRGB()) else {
            return image
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.interpolationQuality = .high
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    private static func encode(_ image: CGImage, type: UTType, quality: CGFloat? = nil) -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            return Data()
        }
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, options)
        return CGImageDestinationFinalize(destination) ? output as Data : Data()
    }
}

enum CaptureSkipReason: Equatable, Sendable {
    case clipboardBusy
    case clipboardProtected
    case secureInput
    case passwordField
    case concealedContent
    case excludedApp
    case captureUnavailable
    case noSelection
    case clipboardConflict
}

enum ForcedCaptureConclusion: Equatable, Sendable {
    case clipboardBusy
    case clipboardProtected
    case concealed
    case excludedApp
    case text(String)
    case clipboardConflict
    case sourceChanged
    case noText
}

struct ForcedCaptureOutcome: Equatable, Sendable {
    let conclusion: ForcedCaptureConclusion
    var sourcePID: pid_t? = nil
    var sourceIdentity: ProcessIdentity? = nil
}

enum CaptureError: Equatable, Sendable, Error {
    case accessibilityPermission
    case screenRecordingPermission
    case screenCaptureFailed(String?)
}

enum CaptureOutcome: Equatable, Sendable {
    case captured(CapturedText)
    case skipped(CaptureSkipReason)
    case failed(CaptureError)
}
