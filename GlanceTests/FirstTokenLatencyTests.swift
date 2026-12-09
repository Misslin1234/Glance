import XCTest
@testable import Glance

/// 首字延迟纯值类型（工单 #14）：注入时刻确定性断言——首个增量生效、
/// 无增量（失败）为 nil 不显误导数字、重测重置。
final class FirstTokenLatencyTests: XCTestCase {
    private let base = ContinuousClock.Instant.now

    /// 发起到首个增量 850ms。
    func testMillisecondsFromStartToFirstDelta() {
        var latency = FirstTokenLatency()
        latency.start(at: base)
        latency.recordDelta(at: base + .milliseconds(850))
        XCTAssertEqual(latency.milliseconds, 850)
    }

    /// 只有首个增量生效，后续不覆盖。
    func testOnlyFirstDeltaCounts() {
        var latency = FirstTokenLatency()
        latency.start(at: base)
        latency.recordDelta(at: base + .milliseconds(100))
        latency.recordDelta(at: base + .milliseconds(500))
        XCTAssertEqual(latency.milliseconds, 100)
    }

    /// 亚毫秒四舍五入。
    func testSubMillisecondRounds() {
        var latency = FirstTokenLatency()
        latency.start(at: base)
        latency.recordDelta(at: base + .milliseconds(300) + .microseconds(600))
        XCTAssertEqual(latency.milliseconds, 301)
    }

    /// 增量从未到达（请求失败 / 空流）：nil，不显示误导性数字。
    func testNoDeltaYieldsNil() {
        var latency = FirstTokenLatency()
        latency.start(at: base)
        XCTAssertNil(latency.milliseconds)
    }

    /// 未发起就收到增量：忽略；重测重置上一轮记录。
    func testDeltaBeforeStartIgnoredAndRestartClears() {
        var latency = FirstTokenLatency()
        latency.recordDelta(at: base + .milliseconds(50))
        XCTAssertNil(latency.milliseconds, "未发起不计时")

        latency.start(at: base)
        latency.recordDelta(at: base + .milliseconds(120))
        XCTAssertEqual(latency.milliseconds, 120)

        latency.start(at: base)
        XCTAssertNil(latency.milliseconds, "重测清掉上一轮首字记录")
    }
}
