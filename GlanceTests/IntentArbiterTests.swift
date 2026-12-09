import XCTest
@testable import Glance

@MainActor
final class IntentArbiterTests: XCTestCase {
    private var arbiter: IntentArbiter!

    override func setUp() async throws {
        try await super.setUp()
        arbiter = IntentArbiter()
    }

    func testInvalidationMatrixFullGrid() {
        let expectations: [IntentArbiter.ArrivingIntent: [IntentArbiter.TransactionKind: Bool]] = [
            .hotkeyCapture: [.hotkeyCapture: false, .screenshotCapture: true, .verification: true],
            .verifiedPresent: [.hotkeyCapture: true, .screenshotCapture: true, .verification: true],
            .screenshotCapture: [.hotkeyCapture: true, .screenshotCapture: true, .verification: true],
            .inputTranslation: [.hotkeyCapture: true, .screenshotCapture: true, .verification: true],
            .verification: [.hotkeyCapture: false, .screenshotCapture: false, .verification: true],
        ]
        for (arriving, perTarget) in expectations {
            for (target, expected) in perTarget {
                XCTAssertEqual(
                    IntentArbiter.invalidates(arriving: arriving, target: target),
                    expected,
                    "\(arriving) → \(target)"
                )
            }
        }
    }

    func testBeginReplacesCurrencyAndSettleKeepsIt() {
        let first = arbiter.begin(.hotkeyCapture, nature: .mustComplete)
        XCTAssertTrue(arbiter.isCurrent(first))

        let second = arbiter.begin(.hotkeyCapture, nature: .mustComplete)
        XCTAssertFalse(arbiter.isCurrent(first))
        XCTAssertTrue(arbiter.isCurrent(second))

        arbiter.settle(second)
        XCTAssertTrue(arbiter.isCurrent(second))
        XCTAssertFalse(arbiter.isOccupied(.hotkeyCapture))
    }

    func testSupersededTransactionStaysOccupiedUntilSettle() {
        let token = arbiter.begin(.hotkeyCapture, nature: .mustComplete)
        XCTAssertTrue(arbiter.isOccupied(.hotkeyCapture))

        XCTAssertTrue(arbiter.arbitrate(.verifiedPresent))
        XCTAssertFalse(arbiter.isCurrent(token))
        XCTAssertTrue(arbiter.isOccupied(.hotkeyCapture))
        XCTAssertFalse(arbiter.arbitrate(.hotkeyCapture))

        arbiter.settle(token)
        XCTAssertTrue(arbiter.arbitrate(.hotkeyCapture))
    }

    func testDroppedHotkeyLeavesInFlightUnaffected() {
        let hotkeyToken = arbiter.begin(.hotkeyCapture, nature: .mustComplete)
        let screenshotToken = arbiter.begin(.screenshotCapture, nature: .teardownable)
        var toreDown = false
        arbiter.armTeardown(screenshotToken) { toreDown = true }

        XCTAssertFalse(arbiter.arbitrate(.hotkeyCapture))
        XCTAssertFalse(toreDown)
        XCTAssertTrue(arbiter.isCurrent(hotkeyToken))
        XCTAssertTrue(arbiter.isCurrent(screenshotToken))
        XCTAssertTrue(arbiter.isOccupied(.hotkeyCapture))
    }

    func testTeardownExecutesArmedClosureForThatTokenOnly() {
        var teardownCalls = 0
        let first = arbiter.begin(.screenshotCapture, nature: .teardownable)
        arbiter.armTeardown(first) { teardownCalls += 1 }

        XCTAssertTrue(arbiter.arbitrate(.screenshotCapture))
        XCTAssertEqual(teardownCalls, 1)
        XCTAssertTrue(arbiter.isOccupied(.screenshotCapture))
        XCTAssertFalse(arbiter.isCurrent(first))

        let second = arbiter.begin(.screenshotCapture, nature: .teardownable)
        arbiter.armTeardown(second) { teardownCalls += 10 }
        arbiter.settle(first)
        XCTAssertTrue(arbiter.arbitrate(.screenshotCapture))
        XCTAssertEqual(teardownCalls, 11)
    }

    func testInvalidateWithdrawsCurrencyWithoutAdmission() {
        let token = arbiter.begin(.verification, nature: .discardable)
        arbiter.invalidate(.verification)
        XCTAssertFalse(arbiter.isCurrent(token))
        XCTAssertTrue(arbiter.isOccupied(.verification))
    }
}
