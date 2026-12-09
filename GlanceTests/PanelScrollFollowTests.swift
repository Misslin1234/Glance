import SwiftUI
import XCTest
@testable import Glance

final class PanelScrollFollowTests: XCTestCase {
    func testGrowingOutputDoesNotStopDefaultFollow() {
        var follow = PanelScrollFollow()
        follow.geometryChanged(geometry(offset: 0, content: 100))
        follow.geometryChanged(geometry(offset: 0, content: 900))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 0))
        XCTAssertTrue(follow.shouldFollowOutput, "内容增长使底部移远，不等于用户翻回上文")
    }

    func testOutputGrowingDuringGestureDoesNotCreateFalsePause() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .tracking, geometry: geometry(offset: 700))
        follow.geometryChanged(geometry(offset: 700, content: 1100))
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 700, content: 1100))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 700, content: 1100))
        XCTAssertTrue(follow.shouldFollowOutput, "只是触摸底部时收到增量，不等于翻回上文")
    }

    func testReachingBottomStillResumesIfOutputArrivesBeforeRelease() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 200))
        follow.geometryChanged(geometry(offset: 700))
        follow.geometryChanged(geometry(offset: 700, content: 1100))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 700, content: 1100))
        XCTAssertTrue(follow.shouldFollowOutput)
    }

    func testLayoutClampingOffsetDuringGestureDoesNotResumeReading() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 650))
        follow.geometryChanged(geometry(offset: 600, viewport: 400))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 600, viewport: 400))
        XCTAssertFalse(follow.shouldFollowOutput, "窗框增高把位置夹到底部，不能当作用户主动到底部")
    }

    func testReadingEarlierTextStaysPausedAfterMoreOutputAndResize() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 700))
        follow.geometryChanged(geometry(offset: 250))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 250))
        XCTAssertFalse(follow.shouldFollowOutput)

        follow.geometryChanged(geometry(offset: 250, content: 1500))
        follow.geometryChanged(geometry(offset: 250, content: 1000, viewport: 220))
        XCTAssertFalse(follow.shouldFollowOutput, "后续增量与缩窗不能抢走阅读位置")
    }

    func testReturningToBottomResumesOnlyAfterGestureEnds() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 200))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 200))
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 700))
        XCTAssertFalse(follow.shouldFollowOutput, "仍在操作时不能插入程序化滚动")
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 700))
        XCTAssertTrue(follow.shouldFollowOutput)
    }

    func testMomentumDoesNotResumeAtAnEarlierPosition() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .tracking, geometry: geometry(offset: 700))
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 600))
        follow.phaseChanged(to: .decelerating, geometry: geometry(offset: 450))
        follow.geometryChanged(geometry(offset: 300))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 300))
        XCTAssertFalse(follow.shouldFollowOutput)
    }

    func testProgrammaticScrollCannotOverridePausedReading() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 200))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 200))
        follow.phaseChanged(to: .animating, geometry: geometry(offset: 200))
        follow.geometryChanged(geometry(offset: 700))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 700))
        XCTAssertFalse(follow.shouldFollowOutput)
    }

    func testBottomToleranceIncludesInsetsAndOverscroll() {
        for offset: CGFloat in [729, 749, 760] {
            var follow = PanelScrollFollow()
            let sample = geometry(offset: offset, bottomInset: 49)
            follow.phaseChanged(to: .interacting, geometry: sample)
            follow.phaseChanged(to: .idle, geometry: sample)
            XCTAssertTrue(follow.shouldFollowOutput)
        }
        var follow = PanelScrollFollow()
        let earlier = geometry(offset: 720, bottomInset: 49)
        follow.phaseChanged(to: .interacting, geometry: earlier)
        follow.phaseChanged(to: .idle, geometry: earlier)
        XCTAssertFalse(follow.shouldFollowOutput)
    }

    func testNewRequestRestoresFollowAfterPausedOrActiveScroll() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 200))
        follow.reset()
        XCTAssertTrue(follow.shouldFollowOutput, "重译 / 换动作不能继承旧结果的暂停状态")
        follow.geometryChanged(geometry(offset: 200))
        XCTAssertTrue(follow.shouldFollowOutput)
    }

    func testExplanationStartsAtOpeningUntilUserReachesBottom() {
        var follow = PanelScrollFollow()
        follow.reset(followOutput: false)
        follow.geometryChanged(geometry(offset: 0, content: 1500))
        XCTAssertFalse(follow.shouldFollowOutput, "解释增长时开头的结论应保持可见")
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 1200, content: 1500))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 1200, content: 1500))
        XCTAssertTrue(follow.shouldFollowOutput, "用户主动到底部后恢复跟随")
        follow.reset(followOutput: false)
        XCTAssertFalse(follow.shouldFollowOutput, "新的解释重新从开头阅读")
    }

    func testScrollingUpWhileStreamingGrowsContentPausesAutoFollow() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 700, content: 1000))
        follow.geometryChanged(geometry(offset: 620, content: 1080))
        follow.geometryChanged(geometry(offset: 500, content: 1160))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 500, content: 1200))
        XCTAssertFalse(follow.shouldFollowOutput, "流式增长同帧上翻必须立即暂停自动追底，不得把用户拽回底部")
    }

    func testScrollingDownToBottomWhileStreamingGrowsResumesAutoFollow() {
        var follow = PanelScrollFollow()
        follow.phaseChanged(to: .interacting, geometry: geometry(offset: 200, content: 1000))
        follow.geometryChanged(geometry(offset: 800, content: 1100))
        follow.phaseChanged(to: .idle, geometry: geometry(offset: 800, content: 1100))
        XCTAssertTrue(follow.shouldFollowOutput, "流式增长期间主动滚到底部应恢复追底")
    }

    private func geometry(
        offset: CGFloat, content: CGFloat = 1000, viewport: CGFloat = 300,
        bottomInset: CGFloat = 0
    ) -> ScrollGeometry {
        ScrollGeometry(
            contentOffset: CGPoint(x: 0, y: offset),
            contentSize: CGSize(width: 400, height: content),
            contentInsets: EdgeInsets(top: 0, leading: 0, bottom: bottomInset, trailing: 0),
            containerSize: CGSize(width: 400, height: viewport)
        )
    }
}
