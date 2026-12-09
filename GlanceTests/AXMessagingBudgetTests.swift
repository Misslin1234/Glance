import XCTest
@testable import Glance

/// AX 消息超时单源钉死：常量值与两处可构造入口的运行时默认传播。
/// 私有 AXCaptureWorker / AXReplacerWorker 的 init 默认表达式由
/// scripts/check-glossary.sh [ax-timeout-single-source] 结构守卫钉死（含 +/* 表达式漂移）。
@MainActor
final class AXMessagingBudgetTests: XCTestCase {
    func testStandardValueIsPinned() {
        XCTAssertEqual(AXMessagingBudget.messagingTimeout, 0.6)
    }

    func testExecutorDefaultFlowsToWorker() throws {
        let executor = AXCaptureExecutor()
        let worker = try XCTUnwrap(Mirror(reflecting: executor).children.first { $0.label == "worker" }?.value)
        let timeout = try XCTUnwrap(Mirror(reflecting: worker).children.first { $0.label == "timeout" }?.value as? Float)
        XCTAssertEqual(timeout, AXMessagingBudget.messagingTimeout)
    }

    func testReplacerDefaultFlowsToAXWorker() throws {
        let replacer = TextReplacer()
        let worker = try XCTUnwrap(Mirror(reflecting: replacer).children.first { $0.label == "axWorker" }?.value)
        let timeout = try XCTUnwrap(Mirror(reflecting: worker).children.first { $0.label == "timeout" }?.value as? Float)
        XCTAssertEqual(timeout, AXMessagingBudget.messagingTimeout)
    }
}
