import AppKit
import CoreGraphics
import os
import ScreenCaptureKit

@MainActor
final class FrozenScreen {
    let display: CaptureDisplay
    let pixelSize: CGSize
    let windowCandidates: [CGRect]
    private(set) var image: CGImage?

    init(display: CaptureDisplay, image: CGImage, windowCandidates: [CGRect] = []) {
        self.display = display
        self.pixelSize = CGSize(width: image.width, height: image.height)
        self.windowCandidates = windowCandidates
        self.image = image
    }

    func releasePixels() { image = nil }

    func crop(_ rect: CGRect) -> CapturedImage? {
        guard let image, display.isUsable, RegionClamp.isFinite(rect),
              RegionClamp.contains(display.frame, rect: rect) else { return nil }
        let clipped = rect.intersection(display.frame)
        guard RegionClamp.isMeaningful(clipped, minimum: 6) else { return nil }
        let scaleX = CGFloat(image.width) / display.frame.width
        let scaleY = CGFloat(image.height) / display.frame.height
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let pixels = CGRect(
            x: (clipped.minX - display.frame.minX) * scaleX,
            y: (display.frame.maxY - clipped.maxY) * scaleY,
            width: clipped.width * scaleX,
            height: clipped.height * scaleY
        ).integral.intersection(imageBounds)
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1 else { return nil }
        let ratio = min(1, 2048 / max(pixels.width, pixels.height))
        let width = max(1, Int((pixels.width * ratio).rounded()))
        let height = max(1, Int((pixels.height * ratio).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(width) / pixels.width, y: CGFloat(height) / pixels.height)
        context.translateBy(x: -pixels.minX, y: -(CGFloat(image.height) - pixels.maxY))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let independent = context.makeImage() else { return nil }
        return CapturedImage(cgImage: independent, pixelSize: CGSize(width: width, height: height))
    }
}

@MainActor
final class ScreenCaptureKitCapturer: ScreenCapturePort {
    private nonisolated static let logger = Logger(subsystem: "dev.lin.Glance", category: "screenshot")
    private let displays: () -> [CaptureDisplay]
    private let windowInfo: () -> [[String: Any]]

    init(
        displays: @escaping () -> [CaptureDisplay] = { CaptureDisplay.current },
        windowInfo: @escaping () -> [[String: Any]] = { ScreenCaptureKitCapturer.systemWindowInfo() }
    ) {
        self.displays = displays
        self.windowInfo = windowInfo
    }

    nonisolated static func systemWindowInfo() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    static func snapshotCandidates(
        for display: CaptureDisplay,
        in layout: [CaptureDisplay],
        windowInfo: [[String: Any]],
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [CGRect] {
        guard display.isUsable, layout.contains(display) else { return [] }
        let primaryHeight = layout.first(where: { $0.frame.origin == .zero })?.frame.height ?? layout[0].frame.maxY
        let raw = WindowCandidate.fromQuartzWindowInfo(windowInfo, primaryScreenHeight: primaryHeight)
        return RegionClamp.windowCandidates(from: raw, in: display.frame, excludingPID: excludingPID)
    }

    nonisolated static func isAcceptableCaptureSize(
        imageWidth: Int,
        imageHeight: Int,
        expectedWidth: Int,
        expectedHeight: Int
    ) -> Bool {
        guard imageWidth > 0, imageHeight > 0, expectedWidth > 0, expectedHeight > 0 else { return false }
        let actualRatio = Double(imageWidth) / Double(imageHeight)
        let expectedRatio = Double(expectedWidth) / Double(expectedHeight)
        return abs(actualRatio - expectedRatio) / expectedRatio <= 0.02
    }

    func isAuthorized() -> Bool { CGPreflightScreenCaptureAccess() }

    func captureDisplays(_ layout: [CaptureDisplay]) async -> [FrozenScreen]? {
        let currentDisplays = displays()
        guard isAuthorized(), !Task.isCancelled, !layout.isEmpty,
              layout.allSatisfy({ currentDisplays.contains($0) && $0.isUsable }) else {
            Self.logger.error("显示器范围或缩放已失效，拒绝捕获")
            return nil
        }
        let specs: [(index: Int, display: CaptureDisplay, width: Int, height: Int, candidates: [CGRect])]
        let info = windowInfo()
        var built: [(Int, CaptureDisplay, Int, Int, [CGRect])] = []
        for (index, display) in layout.enumerated() {
            guard let width = Int(exactly: (display.frame.width * display.scale).rounded()),
                  let height = Int(exactly: (display.frame.height * display.scale).rounded()),
                  width > 0, height > 0 else {
                Self.logger.error("显示器范围或缩放已失效，拒绝捕获")
                return nil
            }
            let candidates = Self.snapshotCandidates(for: display, in: currentDisplays, windowInfo: info)
            built.append((index, display, width, height, candidates))
        }
        specs = built

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            Self.logger.error("准备冻结屏幕清单失败：\(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard isAuthorized(), !Task.isCancelled, displays() == currentDisplays else { return nil }
        let excluding = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }

        let tasks: [Task<FrozenScreen?, Never>] = specs.compactMap { spec in
            guard let source = content.displays.first(where: { $0.displayID == spec.display.id }) else { return nil }
            let filter = SCContentFilter(display: source, excludingApplications: excluding, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(origin: .zero, size: spec.display.frame.size)
            config.width = spec.width
            config.height = spec.height
            config.showsCursor = false
            config.captureResolution = .best
            return Task { @MainActor in
                do {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    guard Self.isAcceptableCaptureSize(
                        imageWidth: image.width, imageHeight: image.height,
                        expectedWidth: config.width, expectedHeight: config.height
                    ) else { return nil }
                    return FrozenScreen(display: spec.display, image: image, windowCandidates: spec.candidates)
                } catch {
                    Self.logger.error("冻结屏幕失败：\(error.localizedDescription, privacy: .public)")
                    return nil
                }
            }
        }
        guard tasks.count == layout.count else {
            tasks.forEach { $0.cancel() }
            return nil
        }
        defer { tasks.forEach { $0.cancel() } }
        return await withTaskCancellationHandler {
            var screens: [FrozenScreen] = []
            for task in tasks {
                let screen = await task.value
                guard let screen, isAuthorized(), !Task.isCancelled, displays() == currentDisplays else {
                    screen?.releasePixels()
                    screens.forEach { $0.releasePixels() }
                    return nil
                }
                screens.append(screen)
            }
            return screens
        } onCancel: {
            tasks.forEach { $0.cancel() }
        }
    }
}
