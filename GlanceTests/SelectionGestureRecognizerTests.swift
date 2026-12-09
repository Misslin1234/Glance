import CoreGraphics
import XCTest
@testable import Glance

/// 手势识别状态机（工单 #5）：拖选 / 双击三击（延迟确认）/ shift 扩选单击。
final class SelectionGestureRecognizerTests: XCTestCase {
    private var recognizer: SelectionGestureRecognizer!

    override func setUp() {
        super.setUp()
        recognizer = SelectionGestureRecognizer()
    }

    /// 拖过阈值（12pt）在抬起时识别为拖选。
    func testDragBeyondThresholdEmitsDragSelect() {
        recognizer.handle(.leftDown(at: CGPoint(x: 100, y: 100), clickCount: 1, shiftModified: false))
        let gesture = recognizer.handle(.leftUp(at: CGPoint(x: 120, y: 100)))
        XCTAssertEqual(gesture, .confirmed(.dragSelect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 120, y: 100))))
    }

    /// 短于阈值的拖动（抖动/单击）不算拖选。
    func testShortDragEmitsNothing() {
        recognizer.handle(.leftDown(at: CGPoint(x: 100, y: 100), clickCount: 1, shiftModified: false))
        XCTAssertNil(recognizer.handle(.leftUp(at: CGPoint(x: 105, y: 102))))
    }

    func testDoubleClickEmitsTentativeOnUpAndConfirmedAfterConfirmTimeout() {
        recognizer.handle(.leftDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false))
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 55, y: 60))),
            .tentativeDoubleClick(at: CGPoint(x: 50, y: 60))
        )
        XCTAssertTrue(recognizer.awaitsConfirmTimeout)
        XCTAssertNil(recognizer.handle(.leftUp(at: CGPoint(x: 55, y: 60))))
        XCTAssertEqual(
            recognizer.handle(.confirmTimeout),
            .confirmed(.click(count: 2, at: CGPoint(x: 50, y: 60)))
        )
        XCTAssertFalse(recognizer.awaitsConfirmTimeout)
    }

    func testTripleClickConfirmsImmediatelyOnUpWithoutConfirmTimeout() {
        recognizer.handle(.leftDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false))
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 55, y: 60))),
            .tentativeDoubleClick(at: CGPoint(x: 50, y: 60))
        )
        XCTAssertNil(recognizer.handle(.leftDown(at: CGPoint(x: 52, y: 61), clickCount: 3, shiftModified: false)))
        XCTAssertFalse(recognizer.awaitsConfirmTimeout)
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 55, y: 61))),
            .confirmed(.click(count: 3, at: CGPoint(x: 52, y: 61)))
        )
        XCTAssertNil(recognizer.pending)
        XCTAssertFalse(recognizer.awaitsConfirmTimeout)
        XCTAssertNil(recognizer.handle(.confirmTimeout))
    }

    func testTripleClickDragPrefersDragSelect() {
        recognizer.handle(.leftDown(at: CGPoint(x: 50, y: 60), clickCount: 3, shiftModified: false))
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 110, y: 60))),
            .confirmed(.dragSelect(from: CGPoint(x: 50, y: 60), to: CGPoint(x: 110, y: 60)))
        )
        XCTAssertNil(recognizer.pending)
        XCTAssertNil(recognizer.handle(.confirmTimeout))
    }

    /// 单击从头到尾不发手势。
    func testSingleClickNeverEmits() {
        XCTAssertNil(recognizer.handle(.leftDown(at: CGPoint(x: 10, y: 10), clickCount: 1, shiftModified: false)))
        XCTAssertNil(recognizer.handle(.leftUp(at: CGPoint(x: 11, y: 10))))
        XCTAssertNil(recognizer.handle(.confirmTimeout))
    }

    /// 连击链被新单击打断（clickCount 归 1）：待确认清空，到期不判双击。
    func testClickCountResetClearsPending() {
        recognizer.handle(.leftDown(at: CGPoint(x: 50, y: 60), clickCount: 2, shiftModified: false))
        recognizer.handle(.leftUp(at: CGPoint(x: 55, y: 60)))
        recognizer.handle(.leftDown(at: CGPoint(x: 80, y: 60), clickCount: 1, shiftModified: false))
        XCTAssertNil(recognizer.handle(.confirmTimeout))
    }

    /// shift 扩选单击（尽力而为路径）：抬起即判定，不等延迟。
    func testShiftClickEmitsOnUp() {
        recognizer.handle(.leftDown(at: CGPoint(x: 30, y: 40), clickCount: 1, shiftModified: true))
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 31, y: 41))),
            .confirmed(.click(count: 1, at: CGPoint(x: 30, y: 40)))
        )
    }

    /// shift 按下后若拖过阈值，按更明确的拖选判定。
    func testShiftDragPrefersDragSelect() {
        recognizer.handle(.leftDown(at: CGPoint(x: 10, y: 10), clickCount: 1, shiftModified: true))
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 60, y: 10))),
            .confirmed(.dragSelect(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 60, y: 10)))
        )
    }

    /// 双击后又拖选：拖选立即判定并取消连击待确认（到期不重复发）。
    func testDragCancelsPendingMultiClick() {
        recognizer.handle(.leftDown(at: CGPoint(x: 30, y: 30), clickCount: 2, shiftModified: false))
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 90, y: 30))),
            .confirmed(.dragSelect(from: CGPoint(x: 30, y: 30), to: CGPoint(x: 90, y: 30)))
        )
        XCTAssertNil(recognizer.handle(.confirmTimeout))
    }

    /// 没有按下的抬起（漏事件）忽略。
    func testUpWithoutDownIgnored() {
        XCTAssertNil(recognizer.handle(.leftUp(at: CGPoint(x: 5, y: 5))))
    }

    /// 待确认状态对协调器可见（用于驱动确认计时器，仅在抬起后进入倒计时）。
    func testPendingExposedWhileAwaitingConfirm() {
        recognizer.handle(.leftDown(at: CGPoint(x: 10, y: 10), clickCount: 2, shiftModified: false))
        XCTAssertEqual(recognizer.pending?.count, 2)
        XCTAssertFalse(recognizer.awaitsConfirmTimeout, "按下未抬起期间不应启动确认计时器")
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 10, y: 10))),
            .tentativeDoubleClick(at: CGPoint(x: 10, y: 10))
        )
        XCTAssertTrue(recognizer.awaitsConfirmTimeout)
        _ = recognizer.handle(.confirmTimeout)
        XCTAssertNil(recognizer.pending)
    }

    /// 确认超时只判一次；重复超时不重复发。
    func testConfirmTimeoutFiresOnlyOnce() {
        recognizer.handle(.leftDown(at: CGPoint(x: 10, y: 10), clickCount: 2, shiftModified: false))
        recognizer.handle(.leftUp(at: CGPoint(x: 10, y: 10)))
        XCTAssertEqual(
            recognizer.handle(.confirmTimeout),
            .confirmed(.click(count: 2, at: CGPoint(x: 10, y: 10)))
        )
        XCTAssertNil(recognizer.handle(.confirmTimeout))
    }

    /// Shift 扩选长按与双击按住拖选期间，超时事件不得清除 pending 或提前触发。
    func testShiftHoldAndDoubleClickDragIgnoreConfirmTimeout() {
        recognizer.handle(.leftDown(at: CGPoint(x: 20, y: 20), clickCount: 1, shiftModified: true))
        XCTAssertFalse(recognizer.awaitsConfirmTimeout)
        XCTAssertNil(recognizer.handle(.confirmTimeout))
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 21, y: 20))),
            .confirmed(.click(count: 1, at: CGPoint(x: 20, y: 20)))
        )

        recognizer.handle(.leftDown(at: CGPoint(x: 30, y: 30), clickCount: 2, shiftModified: false))
        XCTAssertFalse(recognizer.awaitsConfirmTimeout)
        XCTAssertNil(recognizer.handle(.confirmTimeout), "双击按住未抬起时不提前弹提示条")
        XCTAssertEqual(
            recognizer.handle(.leftUp(at: CGPoint(x: 90, y: 30))),
            .confirmed(.dragSelect(from: CGPoint(x: 30, y: 30), to: CGPoint(x: 90, y: 30)))
        )
    }
}
