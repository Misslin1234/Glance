import AppKit
import XCTest
@testable import Glance

/// 提示条真实弹出（HintBarController）：键数随已配置的自定义动作增长，草稿不出键（工单 #40）。
/// 键数没有直接观察面，用条宽做代理：键只增宽不缩窄，两键与五键的宽度差即三条自定义键。
@MainActor
final class HintBarControllerTests: XCTestCase {
    private var controller: HintBarController!

    override func tearDown() async throws {
        controller?.dismiss()
        try await super.tearDown()
    }

    /// 配满三条自定义动作时提示条五键：「译」「释」＋三条自定义，条宽随之增长。
    func testBarWidensWithThreeConfiguredCustomActions() throws {
        let twoKeys = barWidth(customActions: [])
        let fiveKeys = barWidth(customActions: [
            CustomActionConfig(name: "解释报错", prompt: "Explain the error."),
            CustomActionConfig(name: "地道英文", prompt: "Rewrite in idiomatic English."),
            CustomActionConfig(name: "写注释", prompt: "Write a comment."),
        ])
        XCTAssertGreaterThan(fiveKeys, twoKeys, "三条已配置动作各出一键")
        // 增量按每键数十 pt 量级封顶：远超即视图异常（如把整段提示词渲染成了键面）。
        XCTAssertLessThan(fiveKeys - twoKeys, 400)
    }

    /// 草稿（半截配置）不出键：isConfigured 决定，条宽与两键一致。
    func testDraftCustomActionDoesNotAddKey() {
        let twoKeys = barWidth(customActions: [])
        let withDraft = barWidth(customActions: [CustomActionConfig(name: "润色", prompt: "")])
        XCTAssertEqual(withDraft, twoKeys, "只填名称的草稿不出键")
    }

    func testHintBarProductionSurfaceRendersTwoAndFiveKeys() async throws {
        await requireSoleGlanceInstance()
        for (name, actions, dark) in [
            ("hint-two", [CustomActionConfig](), false),
            ("hint-five-dark", [CustomActionConfig(name: "解释报错", prompt: "Explain"),
                                CustomActionConfig(name: "地道英文", prompt: "Rewrite"),
                                CustomActionConfig(name: "写注释", prompt: "Comment")], true),
        ] {
            _ = barWidth(customActions: actions)
            let window = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.frame == controller.barFrame })
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try await Task.sleep(for: .milliseconds(180))
            try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: name)
        }
    }

    func testReducedMotionShowsAtFinalPositionAndDismissesImmediately() async throws {
        await requireSoleGlanceInstance()
        controller = HintBarController(reduceMotion: { true })
        controller.show(selectionFrame: nil, mouse: NSPoint(x: 300, y: 300), customActions: []) { _ in }
        let frame = try XCTUnwrap(controller.barFrame)
        let window = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.frame == frame && $0 is NonActivatingPanel })
        XCTAssertEqual(window.alphaValue, 1)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(window.frame, frame, "减少动态效果时没有迟到的上浮位移")
        controller.dismiss()
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(controller.isShown)
    }

    func testActionHandoffDismissContractsCenteredWithoutMovingFrameAndRespectsReduceMotion() async throws {
        await requireSoleGlanceInstance()
        controller = HintBarController(reduceMotion: { false })
        controller.show(selectionFrame: nil, mouse: NSPoint(x: 320, y: 320), customActions: []) { _ in }
        try await Task.sleep(for: .milliseconds(180))
        let frame = try XCTUnwrap(controller.barFrame)
        let window = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.frame == frame && $0 is NonActivatingPanel })

        controller.dismiss(reason: .actionHandoff)

        XCTAssertFalse(controller.isShown)
        XCTAssertNil(controller.barFrame)
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertEqual(window.frame, frame, "Action handoff keeps window frame fixed while layer contracts")
        let layer = try XCTUnwrap(window.contentView?.layer)
        XCTAssertEqual(layer.transform.m11, DesignTokens.Motion.hintBarContractScale, accuracy: 0.001)
        XCTAssertEqual(layer.transform.m22, DesignTokens.Motion.hintBarContractScale, accuracy: 0.001)
        await waitUntil { !window.isVisible }
        XCTAssertFalse(window.isVisible)

        controller.show(selectionFrame: nil, mouse: NSPoint(x: 320, y: 320), customActions: []) { _ in }
        try await Task.sleep(for: .milliseconds(180))
        let standardFrame = try XCTUnwrap(controller.barFrame)
        let standardWindow = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.frame == standardFrame && $0 is NonActivatingPanel })
        controller.dismiss(reason: .standard)
        XCTAssertEqual(standardWindow.contentView?.layer?.transform.m11 ?? 1, 1, accuracy: 0.001)
        await waitUntil { !standardWindow.isVisible }
        XCTAssertFalse(standardWindow.isVisible)

        controller = HintBarController(reduceMotion: { true })
        controller.show(selectionFrame: nil, mouse: NSPoint(x: 320, y: 320), customActions: []) { _ in }
        let reducedFrame = try XCTUnwrap(controller.barFrame)
        let reducedWindow = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.frame == reducedFrame && $0 is NonActivatingPanel })
        controller.dismiss(reason: .actionHandoff)
        XCTAssertFalse(reducedWindow.isVisible, "Reduce Motion closes action handoff bar immediately")
        XCTAssertFalse(controller.isShown)
    }

    func testAppearAnimatesLayerTransformWithoutMutatingWindowFrame() async throws {
        await requireSoleGlanceInstance()
        controller = HintBarController(reduceMotion: { false })
        controller.show(selectionFrame: nil, mouse: NSPoint(x: 300, y: 300), customActions: []) { _ in }
        let frame = try XCTUnwrap(controller.barFrame)
        let window = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.frame == frame && $0 is NonActivatingPanel })
        let animation = try XCTUnwrap(window.contentView?.layer?.animation(forKey: "appear") as? CABasicAnimation)
        let fromTransform = try XCTUnwrap(animation.fromValue as? CATransform3D)
        XCTAssertEqual(fromTransform.m42, -DesignTokens.Motion.hintBarRise, accuracy: 0.01)
        XCTAssertEqual(animation.duration, DesignTokens.Motion.hintBarAppearDuration, accuracy: 0.001)
        XCTAssertEqual(window.frame, frame, "入场动画走图层位移，不抖动窗口坐标")
    }

    // MARK: - 驱动辅助

    /// 弹出提示条并量条宽；mouse 兜底锚点即可（定位不在本测试关注面）。
    private func barWidth(customActions: [CustomActionConfig]) -> CGFloat {
        if let controller { controller.dismiss() }
        controller = HintBarController()
        controller.show(selectionFrame: nil, mouse: NSPoint(x: 300, y: 300), customActions: customActions) { _ in }
        return controller.barFrame?.width ?? 0
    }
}
