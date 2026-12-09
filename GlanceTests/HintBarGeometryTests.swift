import AppKit
import XCTest
@testable import Glance

final class HintBarGeometryTests: XCTestCase {
    private let visible = NSRect(x: 0, y: 0, width: 1000, height: 800)
    private let barSize = NSSize(width: 44, height: 32)

    func testAnchorsAboveSelectionAtMouseUp() {
        let selection = NSRect(x: 100, y: 500, width: 120, height: 20)
        let origin = HintBarGeometry.origin(
            selection: selection, mouse: NSPoint(x: 160, y: 500), barSize: barSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 160 - 22, y: 520 + 8))
    }

    func testAnchorsToMouseUpNearRightEdge() {
        let selection = NSRect(x: 100, y: 500, width: 120, height: 20)
        let origin = HintBarGeometry.origin(
            selection: selection, mouse: NSPoint(x: 210, y: 500), barSize: barSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 220 - 44, y: 520 + 8))
    }

    func testClampsMouseUpOutsideSelectionLeft() {
        let selection = NSRect(x: 100, y: 500, width: 120, height: 20)
        let origin = HintBarGeometry.origin(
            selection: selection, mouse: NSPoint(x: 40, y: 500), barSize: barSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 100, y: 520 + 8))
    }

    func testNarrowSelectionFallsBackToCenter() {
        let selection = NSRect(x: 100, y: 500, width: 20, height: 20)
        let origin = HintBarGeometry.origin(
            selection: selection, mouse: NSPoint(x: 118, y: 500), barSize: barSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 110 - 22, y: 520 + 8))
    }

    func testMovesBelowWhenNoRoomAbove() {
        let selection = NSRect(x: 100, y: 770, width: 120, height: 20)
        let origin = HintBarGeometry.origin(
            selection: selection, mouse: NSPoint(x: 210, y: 770), barSize: barSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 220 - 44, y: 770 - 32 - 8))

        let encroachesTopInset = NSRect(x: 100, y: 735, width: 120, height: 20)
        let flipped = HintBarGeometry.origin(
            selection: encroachesTopInset, mouse: NSPoint(x: 160, y: 735), barSize: barSize, visible: visible
        )
        XCTAssertEqual(flipped, NSPoint(x: 160 - 22, y: 735 - 32 - 8))

        let fitsExactSafeTop = NSRect(x: 100, y: 730, width: 120, height: 20)
        let staysAbove = HintBarGeometry.origin(
            selection: fitsExactSafeTop, mouse: NSPoint(x: 160, y: 730), barSize: barSize, visible: visible
        )
        XCTAssertEqual(staysAbove, NSPoint(x: 160 - 22, y: 750 + 8))
    }

    func testMouseFallback() {
        let origin = HintBarGeometry.origin(
            selection: nil, mouse: NSPoint(x: 500, y: 400), barSize: barSize, visible: visible
        )
        XCTAssertEqual(origin, NSPoint(x: 516, y: 416))
    }

    func testClampsAtRightEdge() {
        let origin = HintBarGeometry.origin(
            selection: nil, mouse: NSPoint(x: 995, y: 400), barSize: barSize, visible: visible
        )
        XCTAssertEqual(origin.x, visible.maxX - 10 - barSize.width)
    }

    func testClampsAtTopEdge() {
        let origin = HintBarGeometry.origin(
            selection: nil, mouse: NSPoint(x: 500, y: 795), barSize: barSize, visible: visible
        )
        XCTAssertEqual(origin.y, visible.maxY - 10 - barSize.height)
    }

    func testClampsAtBottomLeftSafeInsetAndTinyViewport() {
        let offscreen = HintBarGeometry.origin(
            selection: NSRect(x: -40, y: -40, width: 20, height: 20),
            mouse: NSPoint(x: 0, y: 0),
            barSize: barSize,
            visible: visible
        )
        XCTAssertEqual(offscreen, NSPoint(x: 10, y: 10))

        let tiny = NSRect(x: 0, y: 0, width: 18, height: 18)
        let tinyOrigin = HintBarGeometry.origin(
            selection: nil, mouse: NSPoint(x: 5, y: 5), barSize: barSize, visible: tiny
        )
        XCTAssertEqual(tinyOrigin, NSPoint(x: 0, y: 0))
    }

    func testInvalidSelectionFallsBackToMouse() {
        for selection in [CGRect.null, CGRect.zero] {
            let origin = HintBarGeometry.origin(
                selection: selection, mouse: NSPoint(x: 500, y: 400), barSize: barSize, visible: visible
            )
            XCTAssertEqual(origin, NSPoint(x: 516, y: 416))
        }
    }

    func testHotZoneUnionsBarAndSelectionWithMargin() {
        let bar = CGRect(x: 100, y: 100, width: 44, height: 32)
        let selection = CGRect(x: 80, y: 140, width: 60, height: 20)
        XCTAssertEqual(
            HintBarGeometry.hotZone(bar: bar, selection: selection, margin: 40),
            NSRect(x: 40, y: 60, width: 144, height: 140)
        )
    }

    func testHotZoneWithoutSelection() {
        let bar = CGRect(x: 100, y: 100, width: 44, height: 32)
        XCTAssertEqual(
            HintBarGeometry.hotZone(bar: bar, selection: nil, margin: 20),
            NSRect(x: 80, y: 80, width: 84, height: 72)
        )
    }

    func testSanitizedSelectionFrameFiltersInvalidAndClipsToScreen() {
        let screens = [NSRect(x: 0, y: 0, width: 1440, height: 900)]
        XCTAssertNil(HintBarGeometry.sanitizedSelectionFrame(nil, screens: screens))
        XCTAssertNil(HintBarGeometry.sanitizedSelectionFrame(.null, screens: screens))
        XCTAssertNil(HintBarGeometry.sanitizedSelectionFrame(.zero, screens: screens))
        XCTAssertNil(HintBarGeometry.sanitizedSelectionFrame(
            NSRect(x: CGFloat.nan, y: 100, width: 50, height: 20),
            screens: screens
        ))
        XCTAssertNil(HintBarGeometry.sanitizedSelectionFrame(
            NSRect(x: 2000, y: 100, width: 80, height: 20),
            screens: screens
        ), "完全位于所有屏幕之外的异常 AX 边界应丢弃并回退光标位置")
        XCTAssertEqual(
            HintBarGeometry.sanitizedSelectionFrame(
                NSRect(x: -40, y: 100, width: 120, height: 20),
                screens: screens
            ),
            NSRect(x: 0, y: 100, width: 80, height: 20)
        )
    }
}
