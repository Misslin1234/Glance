import SwiftUI

/// 流式译文默认跟随；解释默认留在开头。用户翻回上文后暂停，手动回到底部才恢复。
/// 只消费用户滚动的几何变化：内容增长、缩窗与程序化 scrollTo 都不能误改阅读意图。
struct PanelScrollFollow {
    private var followsOutput = true
    private var userIsScrolling = false
    private var lastUserGeometry: ScrollGeometry?

    var shouldFollowOutput: Bool { followsOutput && !userIsScrolling }

    mutating func phaseChanged(to phase: ScrollPhase, geometry: ScrollGeometry) {
        switch phase {
        case .tracking, .interacting, .decelerating:
            if userIsScrolling {
                geometryChanged(geometry)
            } else {
                userIsScrolling = true
                lastUserGeometry = geometry
                followsOutput = Self.isAtBottom(geometry)
            }
        case .idle:
            geometryChanged(geometry)
            userIsScrolling = false
            lastUserGeometry = nil
        case .animating:
            break
        }
    }

    mutating func geometryChanged(_ geometry: ScrollGeometry) {
        guard userIsScrolling else { return }
        // 手指仍在触控板上时，内容也可能继续增长；只有位置移动才表达新的阅读意图。
        if let previous = lastUserGeometry,
           previous.containerSize == geometry.containerSize,
           previous.contentInsets == geometry.contentInsets,
           previous.contentOffset.y != geometry.contentOffset.y {
            if previous.contentSize == geometry.contentSize {
                followsOutput = Self.isAtBottom(geometry)
            } else if geometry.contentSize.height > previous.contentSize.height {
                if geometry.contentOffset.y < previous.contentOffset.y, !Self.isAtBottom(geometry) {
                    followsOutput = false
                } else if geometry.contentOffset.y > previous.contentOffset.y, Self.isAtBottom(geometry) {
                    followsOutput = true
                }
            }
        }
        lastUserGeometry = geometry
    }

    mutating func reset(followOutput: Bool = true) {
        self = Self()
        followsOutput = followOutput
    }

    private static func isAtBottom(_ geometry: ScrollGeometry) -> Bool {
        // 留一行左右的容差，覆盖分数像素、触控板回弹和滚动条舍入。
        geometry.contentSize.height + geometry.contentInsets.bottom
            - geometry.contentOffset.y - geometry.containerSize.height <= 20
    }
}
