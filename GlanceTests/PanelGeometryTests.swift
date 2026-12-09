import AppKit
import XCTest
@testable import Glance

final class PanelGeometryTests: XCTestCase {
    private let visible = NSRect(x: 0, y: 0, width: 1000, height: 800)
    private let panelSize = NSSize(width: 300, height: 200)

    func testWidthResizeClampsFrameAtRightEdgeAndPreservesTop() {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let frame = CGRect(x: -240, y: 300, width: 440, height: 420)
        let resized = PanelSizing.resizedFrame(toWidth: 600, frame: frame, visible: screen)
        XCTAssertEqual(resized.width, 360)
        XCTAssertEqual(resized.minX, -360)
        XCTAssertEqual(resized.maxX, screen.maxX)
        XCTAssertEqual(resized.maxY, frame.maxY)
    }

    func testWidthResizeKeepsLeftAnchorWhenEnoughRoomAndFitsNarrowScreen() {
        let frame = CGRect(x: 100, y: 300, width: 440, height: 420)
        let roomy = PanelSizing.resizedFrame(toWidth: 620, frame: frame, visible: visible)
        XCTAssertEqual(roomy.minX, frame.minX)
        XCTAssertEqual(roomy.width, 620)
        let narrow = CGRect(x: 0, y: 0, width: 250, height: 800)
        let fitted = PanelSizing.resizedFrame(toWidth: 620, frame: frame, visible: narrow)
        XCTAssertEqual(fitted.width, narrow.width)
        XCTAssertEqual(fitted.minX, narrow.minX)
        XCTAssertEqual(fitted.maxX, narrow.maxX)
    }

    func testScreenAnchorInsetVisibleFrameAvoidsInvertingTinyViewports() {
        XCTAssertEqual(
            ScreenAnchor.insetVisibleFrame(from: NSRect(x: 0, y: 0, width: 1440, height: 900)),
            NSRect(x: 12, y: 12, width: 1416, height: 876)
        )
        XCTAssertEqual(
            ScreenAnchor.insetVisibleFrame(from: NSRect(x: -1440, y: 0, width: 1440, height: 900), inset: 10),
            NSRect(x: -1430, y: 10, width: 1420, height: 880)
        )
        XCTAssertEqual(
            ScreenAnchor.insetVisibleFrame(from: NSRect(x: 0, y: 0, width: 24, height: 24), inset: 12),
            NSRect(x: 0, y: 0, width: 24, height: 24)
        )
        XCTAssertEqual(
            ScreenAnchor.insetVisibleFrame(from: NSRect(x: 0, y: 0, width: 20, height: 200), inset: 12),
            NSRect(x: 0, y: 12, width: 20, height: 176)
        )
    }

    func testPrefersBelowSelectionAlignedLeft() {
        let selection = NSRect(x: 100, y: 600, width: 120, height: 20)
        let origin = TranslationPanelGeometry.origin(
            selection: selection, mouse: NSPoint(x: 500, y: 400), panelSize: panelSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 100, y: 600 - 200 - 10))
    }

    func testMovesAboveWhenNoRoomBelow() {
        let selection = NSRect(x: 100, y: 50, width: 120, height: 20)
        let origin = TranslationPanelGeometry.origin(
            selection: selection, mouse: NSPoint(x: 500, y: 400), panelSize: panelSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 100, y: 70 + 10))

        let insideInsetMargin = NSRect(x: 100, y: 215, width: 120, height: 20)
        let flipped = TranslationPanelGeometry.origin(
            selection: insideInsetMargin, mouse: NSPoint(x: 500, y: 400), panelSize: panelSize, visible: visible
        )
        XCTAssertEqual(flipped, NSPoint(x: 100, y: 235 + 10))

        let exactSafeBottom = NSRect(x: 100, y: 222, width: 120, height: 20)
        let fitsBelow = TranslationPanelGeometry.origin(
            selection: exactSafeBottom, mouse: NSPoint(x: 500, y: 400), panelSize: panelSize, visible: visible
        )
        XCTAssertEqual(fitsBelow, NSPoint(x: 100, y: 12))
    }

    func testMouseFallback() {
        let origin = TranslationPanelGeometry.origin(
            selection: nil, mouse: NSPoint(x: 500, y: 400), panelSize: panelSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 516, y: 400 - 200 - 16))
    }

    func testEmptySelectionFrameFallsBackToMouse() {
        for selection in [CGRect.null, CGRect.zero] {
            let origin = TranslationPanelGeometry.origin(
                selection: selection, mouse: NSPoint(x: 500, y: 400), panelSize: panelSize, visible: visible
            )
            XCTAssertEqual(origin, NSPoint(x: 516, y: 400 - 200 - 16))
        }
    }

    func testClampsAtBottomRightCorner() {
        let origin = TranslationPanelGeometry.origin(
            selection: nil, mouse: NSPoint(x: 990, y: 5), panelSize: panelSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 1000 - 12 - 300, y: 12))
    }

    func testPanelLargerThanScreenStaysInside() {
        let smallScreen = NSRect(x: 0, y: 0, width: 250, height: 800)
        let origin = TranslationPanelGeometry.origin(
            selection: nil, mouse: NSPoint(x: 10, y: 400), panelSize: NSSize(width: 300, height: 900), visible: smallScreen
        )
        XCTAssertEqual(origin.x, smallScreen.minX + 12)
        XCTAssertEqual(origin.y, smallScreen.minY + 12, "高度被压到安全可视区高度后贴安全底边收进")

        let tinyScreen = NSRect(x: 0, y: 0, width: 20, height: 20)
        let tinyOrigin = TranslationPanelGeometry.origin(
            selection: nil, mouse: NSPoint(x: 10, y: 10), panelSize: panelSize, visible: tinyScreen
        )
        XCTAssertEqual(tinyOrigin, NSPoint(x: 0, y: 0))
    }

    func testOffscreenSelectionIsClamped() {
        let selection = NSRect(x: -500, y: 2000, width: 100, height: 20)
        let origin = TranslationPanelGeometry.origin(
            selection: selection, mouse: NSPoint(x: 500, y: 400), panelSize: panelSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: visible.minX + 12, y: visible.maxY - 12 - 200))
    }

    func testPinnedFrameOriginPreservesTopLeftAnchor() {
        let pinnedFrame = NSRect(x: 640, y: 260, width: 440, height: 500)
        let origin = TranslationPanelGeometry.origin(
            placement: .pinned(pinnedFrame), mouse: .zero, panelSize: panelSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 640, y: 760 - 200))
    }

    func testPinnedCompactOrNarrowFrameNearEdgesPreservesTopLeftAnchorAndStaysVisible() {
        let pinnedNearBottomRight = NSRect(
            x: visible.maxX - PanelSizing.minWidth,
            y: visible.minY + 20,
            width: PanelSizing.minWidth,
            height: PanelSizing.minHeight
        )
        let sameSizeOrigin = TranslationPanelGeometry.origin(
            placement: .pinned(pinnedNearBottomRight),
            mouse: .zero,
            panelSize: pinnedNearBottomRight.size,
            visible: visible
        )
        XCTAssertEqual(sameSizeOrigin.x, pinnedNearBottomRight.minX, "同尺寸钉住面板贴边时保留精确锚点不跳位")
        XCTAssertEqual(sameSizeOrigin.y + pinnedNearBottomRight.height, pinnedNearBottomRight.maxY)

        let largerPanelSize = NSSize(width: PanelSizing.initialWidth, height: PanelSizing.initialHeight)
        let clampedToVisible = TranslationPanelGeometry.origin(
            placement: .pinned(pinnedNearBottomRight),
            mouse: .zero,
            panelSize: largerPanelSize,
            visible: visible
        )
        XCTAssertEqual(clampedToVisible.x, visible.maxX - largerPanelSize.width, "更宽的钉住面板不得越出屏幕右缘")
        XCTAssertEqual(clampedToVisible.y, visible.minY, "更高的钉住面板不得掉到程序坞或屏幕底缘以下")

        let disconnectedMonitorFrame = NSRect(x: -1200, y: 200, width: 440, height: 420)
        let clamped = TranslationPanelGeometry.origin(
            placement: .pinned(disconnectedMonitorFrame),
            mouse: .zero,
            panelSize: largerPanelSize,
            visible: visible
        )
        XCTAssertEqual(clamped.x, visible.minX + 12)
        XCTAssertEqual(clamped.y, disconnectedMonitorFrame.maxY - largerPanelSize.height)
    }

    func testPresetFrameShiftsLeftNearRightEdgeAndLiftsBottomWithoutAffectingDragClamp() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let nearRightAndBottom = CGRect(x: 1000, y: 100, width: 440, height: 300)

        let spacious = PanelSizing.presetFrame(
            width: PanelSizing.spaciousWidth,
            height: PanelSizing.defaultMaxHeight,
            frame: nearRightAndBottom,
            visible: screen
        )
        XCTAssertEqual(spacious.width, PanelSizing.spaciousWidth)
        XCTAssertEqual(spacious.height, PanelSizing.defaultMaxHeight)
        XCTAssertEqual(spacious.minX, screen.maxX - 12 - PanelSizing.spaciousWidth, "贴近屏幕右缘选择宽敞预设时向左平移保留安全边距")
        XCTAssertEqual(spacious.maxX, screen.maxX - 12)
        XCTAssertEqual(spacious.minY, screen.minY + 12, "顶边以下空间不足时上抬底缘到安全可视区底边")

        let dragClamped = PanelSizing.resizedFrame(toWidth: 620, frame: nearRightAndBottom, visible: screen)
        XCTAssertEqual(dragClamped.width, 440, "鼠标拖拽右边仍遵守不越屏幕右缘的左锚夹取")
        XCTAssertEqual(dragClamped.minX, 1000)

        let roomy = CGRect(x: 120, y: 300, width: 440, height: 420)
        let compact = PanelSizing.presetFrame(
            width: PanelSizing.minWidth,
            height: PanelSizing.minHeight,
            frame: roomy,
            visible: screen
        )
        XCTAssertEqual(
            compact,
            CGRect(x: 120, y: roomy.maxY - PanelSizing.minHeight, width: PanelSizing.minWidth, height: PanelSizing.minHeight)
        )

        let tiny = CGRect(x: 0, y: 0, width: 20, height: 20)
        let tinyPreset = PanelSizing.presetFrame(
            width: PanelSizing.initialWidth,
            height: PanelSizing.initialHeight,
            frame: roomy,
            visible: tiny
        )
        XCTAssertEqual(tinyPreset, tiny)
    }

    @MainActor
    func testSizingModuleApplyPresetTransitionsModesAndRestoresAutoStandardHeight() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let sizing = PanelSizingModule()
        var invalidations = 0
        sizing.onInvalidate = { invalidations += 1 }

        sizing.recordTopChrome(80)
        sizing.recordResultHeader(36)
        sizing.recordBottomChrome(52)
        sizing.recordTranslationContent(140)
        invalidations = 0

        let start = CGRect(x: 980, y: 360, width: 440, height: 420)
        let compact = sizing.applyPreset(.compact, current: start, visible: screen)
        XCTAssertEqual(sizing.mode, .manual)
        XCTAssertTrue(sizing.compactsLayout)
        XCTAssertEqual(
            compact,
            CGRect(x: 980, y: start.maxY - PanelSizing.minHeight, width: PanelSizing.minWidth, height: PanelSizing.minHeight)
        )

        let spacious = sizing.applyPreset(.spacious, current: compact, visible: screen)
        XCTAssertEqual(sizing.mode, .manual)
        XCTAssertEqual(
            spacious,
            CGRect(x: screen.maxX - 12 - PanelSizing.spaciousWidth, y: 220, width: PanelSizing.spaciousWidth, height: PanelSizing.defaultMaxHeight)
        )

        let standard = sizing.applyPreset(.standard, current: spacious, visible: screen)
        XCTAssertEqual(sizing.mode, .auto, "标准预设恢复自动增高模式")
        XCTAssertFalse(sizing.compactsLayout)
        XCTAssertEqual(standard.width, PanelSizing.initialWidth)
        XCTAssertEqual(standard.height, 364, "标准预设按已测量的自然高度结算")
        XCTAssertEqual(standard.maxY, spacious.maxY)
        XCTAssertEqual(invalidations, 1, "恢复自动模式时触发重排结算通知")

        let unmeasured = PanelSizingModule()
        let fallback = unmeasured.applyPreset(.standard, current: compact, visible: screen)
        XCTAssertEqual(unmeasured.mode, .auto)
        XCTAssertEqual(fallback.width, PanelSizing.initialWidth)
        XCTAssertEqual(fallback.height, PanelSizing.initialHeight)
    }

    func testEstimatedInitialHeightScalesWithEntryLengthAndAction() {
        let shortText = PanelEntry.text(CapturedText(text: "Hello world", method: .accessibility), action: .translate)
        let mediumText = PanelEntry.text(CapturedText(text: String(repeating: "a", count: 120), method: .accessibility), action: .translate)
        let longText = PanelEntry.text(CapturedText(text: String(repeating: "a", count: 300), method: .accessibility), action: .translate)
        let explainText = PanelEntry.text(CapturedText(text: "closure", method: .accessibility), action: .explain)
        let imageEntry = PanelEntry.image(CapturedImage(pngData: Data([0x89, 0x50]), pixelSize: CGSize(width: 10, height: 10)), selectionFrame: nil)

        XCTAssertEqual(PanelSizing.estimatedInitialHeight(for: shortText), 168)
        XCTAssertEqual(PanelSizing.estimatedInitialHeight(for: mediumText), 264)
        XCTAssertEqual(PanelSizing.estimatedInitialHeight(for: longText), PanelSizing.initialHeight)
        XCTAssertEqual(PanelSizing.estimatedInitialHeight(for: explainText), PanelSizing.initialHeight)
        XCTAssertEqual(PanelSizing.estimatedInitialHeight(for: imageEntry), 200)
    }
}
