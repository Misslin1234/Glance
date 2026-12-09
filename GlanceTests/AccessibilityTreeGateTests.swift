import XCTest
@testable import Glance

final class AccessibilityTreeGateTests: XCTestCase {
    private let chrome = ProcessIdentity(pid: 400, startedAt: 1000)

    func testMarkOpenedRegistersIdentityAndContainsMatches() {
        var gate = AccessibilityTreeGate()
        XCTAssertFalse(gate.contains(chrome))
        gate.markOpened(chrome)
        XCTAssertTrue(gate.contains(chrome))
    }

    func testRestartedProcessGetsFreshIdentity() {
        var gate = AccessibilityTreeGate()
        gate.markOpened(chrome)
        let restarted = ProcessIdentity(pid: chrome.pid, startedAt: chrome.startedAt + 95)
        XCTAssertFalse(gate.contains(restarted))
        gate.markOpened(restarted)
        XCTAssertTrue(gate.contains(restarted))
    }

    func testDifferentProcessOpensIndependently() {
        var gate = AccessibilityTreeGate()
        gate.markOpened(chrome)
        XCTAssertFalse(gate.contains(ProcessIdentity(pid: 401, startedAt: 1000)))
    }
}
