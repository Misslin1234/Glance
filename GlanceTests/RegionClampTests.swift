import AppKit
import XCTest
@testable import Glance

/// 多屏框选交互会话（工单 #47/#83/#84/#85/#86）：通过 RegionSelectionSession 接口直接验证
/// 跨屏悬停、按下绑定唯一所属屏幕、6pt 自由框选切换、跨屏/越界收束、空格平移、放大镜定位与采样、D 键锁定与锁定边框拖动。
@MainActor
final class RegionClampTests: XCTestCase {
    /// 双屏相邻：共享 x=1440 这条边（主屏左、副屏右，副屏更高）。
    private static let adjacent: [CGRect] = [
        CGRect(x: 0, y: 0, width: 1440, height: 900),
        CGRect(x: 1440, y: 0, width: 1920, height: 1080),
    ]
    /// 双屏中间有缝：x ∈ (1440, 1540) 不属任何屏幕。
    private static let gapped: [CGRect] = [
        CGRect(x: 0, y: 0, width: 1440, height: 900),
        CGRect(x: 1540, y: 0, width: 1920, height: 1080),
    ]
    /// 单屏。
    private static let single: [CGRect] = [CGRect(x: 0, y: 0, width: 1440, height: 900)]

    private func drag(
        in screenFrames: [CGRect],
        from start: CGPoint,
        to end: CGPoint
    ) -> (session: RegionSelectionSession, outcome: RegionSelectionSession.Outcome) {
        var session = RegionSelectionSession(screenFrames: screenFrames)
        let beginOutcome = session.beginSelection(atGlobalPoint: start)
        guard beginOutcome == .ongoing else { return (session, beginOutcome) }
        session.updateSelection(toGlobalPoint: end)
        let outcome = session.completeSelection(atGlobalPoint: end)
        return (session, outcome)
    }

    // MARK: - 边界内拖选原样通过

    /// 完全落在边界屏内的拖选：定界命中该屏，选区原样通过（正反方向、两块屏幕同规）。
    func testInBoundarySelectionPassesThroughUnchanged() {
        let forwardMain = drag(in: Self.adjacent, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 800, y: 400))
        XCTAssertEqual(
            forwardMain.outcome,
            .finished(RegionSelection(displayID: 1, globalRect: CGRect(x: 100, y: 100, width: 700, height: 300))),
            "起点在主屏内：主屏即边界"
        )

        let reverseMain = drag(in: Self.adjacent, from: CGPoint(x: 800, y: 400), to: CGPoint(x: 100, y: 100))
        XCTAssertEqual(
            reverseMain.outcome,
            .finished(RegionSelection(displayID: 1, globalRect: CGRect(x: 100, y: 100, width: 700, height: 300))),
            "反向拖选同样原样通过"
        )

        let secondScreen = drag(in: Self.adjacent, from: CGPoint(x: 2000, y: 300), to: CGPoint(x: 2600, y: 700))
        XCTAssertEqual(
            secondScreen.outcome,
            .finished(RegionSelection(displayID: 2, globalRect: CGRect(x: 2000, y: 300, width: 600, height: 400))),
            "起点在副屏内：副屏即边界"
        )

        let singleScreen = drag(in: Self.single, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 90, y: 90))
        XCTAssertEqual(
            singleScreen.outcome,
            .finished(RegionSelection(displayID: 1, globalRect: CGRect(x: 50, y: 50, width: 40, height: 40))),
            "单屏布局边界内拖选原样通过"
        )
    }

    // MARK: - 跨屏拖选 clamp（输出等于高亮）

    /// 相邻双屏上从主屏拖进副屏：高亮与输出一并 clamp 在主屏右缘（同一求值，零偏差）。
    func testCrossDisplayDragClampsToBoundaryEdge() {
        var session = RegionSelectionSession(screenFrames: Self.adjacent)
        XCTAssertEqual(session.beginSelection(atGlobalPoint: CGPoint(x: 1400, y: 200)), .ongoing)
        session.updateSelection(toGlobalPoint: CGPoint(x: 2000, y: 500))

        let expected = CGRect(x: 1400, y: 200, width: 40, height: 300)
        XCTAssertEqual(session.overlayPresentation(for: 1).highlightedRect, expected, "clamp 到主屏右缘 x=1440")
        XCTAssertNil(session.overlayPresentation(for: 2).highlightedRect, "副屏不得出现高亮")

        let outcome = session.completeSelection(atGlobalPoint: CGPoint(x: 2000, y: 500))
        XCTAssertEqual(
            outcome,
            .finished(RegionSelection(displayID: 1, globalRect: expected)),
            "输出即可见高亮（视图绘制与松手输出共用同一求值）"
        )
        XCTAssertTrue(Self.adjacent[0].contains(expected), "输出完整落在边界屏内")
    }

    /// 有缝双屏上跨缝拖选：clamp 在起点屏内缘，高亮既不入缝也不入对屏。
    func testCrossGapDragClampsBeforeGap() {
        var session = RegionSelectionSession(screenFrames: Self.gapped)
        XCTAssertEqual(session.beginSelection(atGlobalPoint: CGPoint(x: 1400, y: 200)), .ongoing)
        session.updateSelection(toGlobalPoint: CGPoint(x: 2400, y: 500))

        let expected = CGRect(x: 1400, y: 200, width: 40, height: 300)
        XCTAssertEqual(session.overlayPresentation(for: 1).highlightedRect, expected, "clamp 在主屏右缘 x=1440，缝不入图")
        XCTAssertEqual(
            session.completeSelection(atGlobalPoint: CGPoint(x: 2400, y: 500)),
            .finished(RegionSelection(displayID: 1, globalRect: expected))
        )
        XCTAssertTrue(Self.gapped[0].contains(expected))
    }

    /// 单屏布局：拖出左缘与上缘同样 clamp 到屏幕边缘。
    func testDragOffSingleScreenClampsToEdges() {
        let boundary = Self.single[0]
        let left = drag(in: Self.single, from: CGPoint(x: 100, y: 200), to: CGPoint(x: -80, y: 500))
        let expectedLeft = CGRect(x: 0, y: 200, width: 100, height: 300)
        XCTAssertEqual(
            left.outcome,
            .finished(RegionSelection(displayID: 1, globalRect: expectedLeft)),
            "clamp 到左缘 x=0"
        )

        let top = drag(in: Self.single, from: CGPoint(x: 100, y: 860), to: CGPoint(x: 500, y: 1200))
        let expectedTop = CGRect(x: 100, y: 860, width: 400, height: 40)
        XCTAssertEqual(
            top.outcome,
            .finished(RegionSelection(displayID: 1, globalRect: expectedTop)),
            "clamp 到上缘 y=900"
        )
        XCTAssertTrue(boundary.contains(expectedLeft) && boundary.contains(expectedTop))
    }

    // MARK: - 无屏幕区域起点取消

    /// 起点悬空（缝隙 / 联合区域外 / 无屏幕信息）：无边界屏，会话直接取消本次框选。
    func testStartOutsideAnyDisplayHasNoBoundary() {
        var gappedSession = RegionSelectionSession(screenFrames: Self.gapped)
        XCTAssertEqual(
            gappedSession.beginSelection(atGlobalPoint: CGPoint(x: 1490, y: 300)),
            .cancelled,
            "缝隙中的起点不属任何屏幕"
        )
        XCTAssertEqual(
            gappedSession.beginSelection(atGlobalPoint: CGPoint(x: -10, y: 300)),
            .cancelled,
            "联合区域外的起点不属任何屏幕"
        )
        var emptySession = RegionSelectionSession(screenFrames: [])
        XCTAssertEqual(
            emptySession.beginSelection(atGlobalPoint: CGPoint(x: 100, y: 100)),
            .cancelled,
            "无屏幕信息时放弃框选"
        )
    }

    // MARK: - 过小拖选取消

    /// 既有阈值（6pt）：宽或高任一不足视为误点取消；clamp 把拖选压到阈值下同样取消。
    func testTooSmallSelectionCancels() {
        let minimum = CGFloat(6)
        XCTAssertFalse(
            RegionClamp.isMeaningful(CGRect(x: 0, y: 0, width: 5, height: 300), minimum: minimum),
            "宽不足阈值取消"
        )
        XCTAssertFalse(
            RegionClamp.isMeaningful(CGRect(x: 0, y: 0, width: 300, height: 5), minimum: minimum),
            "高不足阈值取消"
        )
        XCTAssertTrue(
            RegionClamp.isMeaningful(CGRect(x: 0, y: 0, width: 6, height: 6), minimum: minimum),
            "恰达阈值有效"
        )

        // 距右缘 3pt 起步向外拖 100pt：clamp 后高亮只剩 3pt 窄条，输出与高亮零偏差 → 取消
        var session = RegionSelectionSession(screenFrames: Self.adjacent)
        XCTAssertEqual(session.beginSelection(atGlobalPoint: CGPoint(x: 1437, y: 200)), .ongoing)
        session.updateSelection(toGlobalPoint: CGPoint(x: 1537, y: 400))
        XCTAssertEqual(session.overlayPresentation(for: 1).highlightedRect?.width, 3)
        XCTAssertEqual(
            session.completeSelection(atGlobalPoint: CGPoint(x: 1537, y: 400)),
            .cancelled,
            "clamp 后过小同样取消"
        )
    }

    // MARK: - 截取层越界防御

    /// 捕获层拒绝失效/越界的显示器描述，不静默改捕主屏或缩小范围。
    func testCapturerRejectsStaleOrOutOfBoundsDisplay() async {
        let display = CaptureDisplay(id: 1, frame: Self.adjacent[0], scale: 2)
        let capturer = ScreenCaptureKitCapturer(displays: { [display] })
        let crossing = CaptureDisplay(id: 1, frame: CGRect(x: 1400, y: 200, width: 100, height: 100), scale: 2)
        let rejected = await capturer.captureDisplays([crossing])
        XCTAssertNil(rejected)
        let scaled = CaptureDisplay(id: 1, frame: display.frame, scale: 1)
        let stale = await capturer.captureDisplays([scaled])
        XCTAssertNil(stale)
        let empty = ScreenCaptureKitCapturer(displays: { [] })
        let missing = await empty.captureDisplays([display])
        XCTAssertNil(missing)
    }

    /// 各方向都用起始屏自己的全局范围收束，不依赖主屏高度或另一屏缩放。
    func testNegativeAndVerticalLayoutsClampToStartingDisplay() {
        let cases: [(CGRect, CGPoint, CGPoint, CGRect)] = [
            (CGRect(x: -1920, y: 120, width: 1920, height: 1080),
             CGPoint(x: -100, y: 200), CGPoint(x: 500, y: 700),
             CGRect(x: -100, y: 200, width: 100, height: 500)),
            (CGRect(x: 100, y: 900, width: 1920, height: 1080),
             CGPoint(x: 200, y: 1000), CGPoint(x: 800, y: 200),
             CGRect(x: 200, y: 900, width: 600, height: 100)),
            (CGRect(x: -300, y: -1080, width: 1920, height: 1080),
             CGPoint(x: 100, y: -100), CGPoint(x: 700, y: 400),
             CGRect(x: 100, y: -100, width: 600, height: 100)),
        ]
        for (screen, start, end, expected) in cases {
            let result = drag(in: [Self.single[0], screen], from: start, to: end)
            XCTAssertEqual(result.outcome, .finished(RegionSelection(displayID: 2, globalRect: expected)))
        }
    }

    func testInvalidSelectionCannotPassMinimumSizeGate() {
        XCTAssertFalse(RegionClamp.isMeaningful(.infinite, minimum: 6))
        XCTAssertFalse(RegionClamp.isMeaningful(.null, minimum: 6))
        XCTAssertFalse(RegionClamp.isMeaningful(CGRect(x: CGFloat.nan, y: 0, width: 20, height: 20), minimum: 6))
    }

    func testWindowCandidatesFilterExclusionsPostponeEqualScreenBackgroundAndHitFrontmost() {
        let screen = Self.adjacent[0] // (0, 0, 1440, 900)
        let equalScreenFront = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frontWindow = CGRect(x: 100, y: 100, width: 400, height: 300)
        let backWindow = CGRect(x: 200, y: 150, width: 500, height: 400)
        let crossDisplayWindow = CGRect(x: 1200, y: 200, width: 500, height: 300)
        let candidates: [WindowCandidate] = [
            // 自身窗口排除
            WindowCandidate(frame: CGRect(x: 50, y: 50, width: 600, height: 500), ownerPID: 777),
            // 桌面与系统状态层排除
            WindowCandidate(frame: CGRect(x: 50, y: 50, width: 600, height: 500), ownerPID: 101, layer: 25),
            WindowCandidate(frame: CGRect(x: 50, y: 50, width: 600, height: 500), ownerPID: 102, layer: -1),
            WindowCandidate(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), ownerPID: 103, ownerName: "Window Server"),
            WindowCandidate(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), ownerPID: 104, ownerName: "Dock"),
            // 透明或不可见排除
            WindowCandidate(frame: CGRect(x: 50, y: 50, width: 600, height: 500), ownerPID: 105, alpha: 0),
            WindowCandidate(frame: CGRect(x: 50, y: 50, width: 600, height: 500), ownerPID: 106, isOnScreen: false),
            // 无当前屏交集或交集不足 6pt 最小范围排除
            WindowCandidate(frame: CGRect(x: 1500, y: 100, width: 300, height: 200), ownerPID: 107),
            WindowCandidate(frame: CGRect(x: 1436, y: 100, width: 200, height: 200), ownerPID: 108),
            // 等屏背景候选：虽在输入列表最前，也应后置到普通窗口之后
            WindowCandidate(frame: equalScreenFront, ownerPID: 201),
            // 普通重叠窗口：保持系统前后顺序
            WindowCandidate(frame: frontWindow, ownerPID: 202),
            WindowCandidate(frame: backWindow, ownerPID: 203),
            // 跨屏窗口：裁取与当前屏幕的交集
            WindowCandidate(frame: crossDisplayWindow, ownerPID: 204),
        ]

        let resolved = RegionClamp.windowCandidates(
            from: candidates,
            in: screen,
            excludingPID: 777,
            minimum: 6
        )

        XCTAssertEqual(
            resolved,
            [
                frontWindow,
                backWindow,
                CGRect(x: 1200, y: 200, width: 240, height: 300),
                equalScreenFront,
            ]
        )

        var session = RegionSelectionSession(
            screenFrames: [screen],
            windowCandidates: candidates,
            excludingPID: 777
        )
        // 重叠区域命中靠前的 frontWindow
        session.hover(atGlobalPoint: CGPoint(x: 250, y: 200))
        XCTAssertEqual(session.overlayPresentation(for: 1).highlightedRect, frontWindow)
        // 仅在 backWindow 内的点命中 backWindow，不被前置的等屏背景抢走
        session.hover(atGlobalPoint: CGPoint(x: 550, y: 300))
        XCTAssertEqual(session.overlayPresentation(for: 1).highlightedRect, backWindow)
        // 跨屏窗口仅在当前屏内部分可命中，屏外点不命中
        session.hover(atGlobalPoint: CGPoint(x: 1300, y: 300))
        XCTAssertEqual(
            session.overlayPresentation(for: 1).highlightedRect,
            CGRect(x: 1200, y: 200, width: 240, height: 300)
        )
        session.hover(atGlobalPoint: CGPoint(x: 1500, y: 300))
        XCTAssertNil(session.overlayPresentation(for: 1).highlightedRect)
        // 普通窗口外的屏幕空白处才回落到后置的等屏背景候选
        session.hover(atGlobalPoint: CGPoint(x: 20, y: 20))
        XCTAssertEqual(session.overlayPresentation(for: 1).highlightedRect, equalScreenFront)
    }

    func testQuartzWindowInfoConvertsTopLeftBoundsToAppKitGlobalCoordinates() {
        let info: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: pid_t(301),
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowOwnerName as String: "Safari",
                kCGWindowBounds as String: [
                    "X": CGFloat(-500),
                    "Y": CGFloat(100),
                    "Width": CGFloat(400),
                    "Height": CGFloat(300),
                ],
            ]
        ]
        let converted = WindowCandidate.fromQuartzWindowInfo(info, primaryScreenHeight: 900)
        XCTAssertEqual(
            converted,
            [
                WindowCandidate(
                    frame: CGRect(x: -500, y: 500, width: 400, height: 300),
                    ownerPID: 301,
                    layer: 0,
                    alpha: 1.0,
                    isOnScreen: true,
                    ownerName: "Safari"
                )
            ]
        )
    }

    func testLiveWindowServerOrderExcludesOwnProcessAndHitsFrontmostRealWindow() async throws {
        await requireSoleGlanceInstance()
        final class UnconstrainedTestWindow: NSWindow {
            override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        }
        let layout = CaptureDisplay.current
        let display = try XCTUnwrap(layout.first)
        let equalScreenFrame = display.frame
        let backFrame = CGRect(
            x: display.frame.minX + 60,
            y: display.frame.minY + 60,
            width: 240,
            height: 180
        )
        let frontFrame = CGRect(
            x: display.frame.minX + 100,
            y: display.frame.minY + 90,
            width: 180,
            height: 140
        )
        let makeWindow = { (frame: CGRect) -> NSWindow in
            let window = UnconstrainedTestWindow(
                contentRect: frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.level = .normal
            window.backgroundColor = .white
            window.isOpaque = true
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.setFrame(frame, display: true)
            return window
        }
        let backWindow = makeWindow(backFrame)
        let frontWindow = makeWindow(frontFrame)
        let equalScreenWindow = makeWindow(equalScreenFrame)
        defer {
            equalScreenWindow.close()
            frontWindow.close()
            backWindow.close()
        }
        backWindow.orderFrontRegardless()
        frontWindow.orderFrontRegardless()
        // 等屏窗口即使最后置前，按规则也必须后置到普通窗口之后
        equalScreenWindow.orderFrontRegardless()

        let selfPID = ProcessInfo.processInfo.processIdentifier
        await waitUntil {
            let frames = WindowCandidate.fromQuartzWindowInfo(
                ScreenCaptureKitCapturer.systemWindowInfo().filter {
                    ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == selfPID
                },
                primaryScreenHeight: layout[0].frame.height
            ).map(\.frame)
            return frames.contains(frontFrame) && frames.contains(backFrame) && frames.contains(equalScreenFrame)
        }

        let liveInfo = ScreenCaptureKitCapturer.systemWindowInfo()
        let onlySelfInfo = liveInfo.filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == selfPID }
        // 默认排除 Glance 自身进程：本进程创建的三个窗口均不进入候选
        XCTAssertTrue(
            ScreenCaptureKitCapturer.snapshotCandidates(
                for: display,
                in: layout,
                windowInfo: onlySelfInfo
            ).isEmpty,
            "默认必须排除 Glance 自身进程窗口"
        )

        // 验证真实 Window Server 返回的前后顺序及等屏后置
        let unexcluded = ScreenCaptureKitCapturer.snapshotCandidates(
            for: display,
            in: layout,
            windowInfo: onlySelfInfo,
            excludingPID: 0
        )
        let frontIndex = try XCTUnwrap(unexcluded.firstIndex(of: frontFrame))
        let backIndex = try XCTUnwrap(unexcluded.firstIndex(of: backFrame))
        let equalIndex = try XCTUnwrap(unexcluded.firstIndex(of: equalScreenFrame))
        XCTAssertLessThan(frontIndex, backIndex, "Window Server 前景窗口必须排在被遮挡窗口之前")
        XCTAssertLessThan(backIndex, equalIndex, "等屏背景候选必须后置到普通窗口之后")

        var session = RegionSelectionSession(
            surfaces: [RegionSelectionSession.DisplaySurface(display: display, windowCandidates: unexcluded)]
        )
        session.hover(atGlobalPoint: CGPoint(x: frontFrame.midX, y: frontFrame.midY))
        XCTAssertEqual(session.currentGlobalSelectionRect, frontFrame)
        session.hover(atGlobalPoint: CGPoint(x: backFrame.minX + 10, y: backFrame.minY + 10))
        XCTAssertEqual(session.currentGlobalSelectionRect, backFrame)
    }

    func testSpaceTranslationKeepsSizeWithinBoundaryAndMagnifierMapsPerDisplayPixelsAndAvoidsEdges() {
        let negativeScreen = CGRect(x: -600, y: -300, width: 500, height: 400) // x: -600...-100, y: -300...100
        let initial = CGRect(x: -500, y: -200, width: 120, height: 90)

        // 屏内平移：宽高不变，按位移移动
        XCTAssertEqual(
            RegionClamp.translatedSelection(initial, by: CGVector(dx: 40, dy: -30), within: negativeScreen),
            CGRect(x: -460, y: -230, width: 120, height: 90)
        )
        // 越过左/下边界：整框收束在起始屏左下角，不裁边、不变小
        XCTAssertEqual(
            RegionClamp.translatedSelection(initial, by: CGVector(dx: -500, dy: -500), within: negativeScreen),
            CGRect(x: -600, y: -300, width: 120, height: 90)
        )
        // 越过右/上边界：整框收束在起始屏右上角 (-100 - 120 = -220, 100 - 90 = 10)，宽高保持 120 × 90
        XCTAssertEqual(
            RegionClamp.translatedSelection(initial, by: CGVector(dx: 800, dy: 800), within: negativeScreen),
            CGRect(x: -220, y: 10, width: 120, height: 90)
        )

        // 放大镜边缘避让：靠近右/上边缘或跨屏越界时只移动放大镜自身位置，始终落在所属屏内且不盖住取样锚点
        let bDisplay = CaptureDisplay(id: 2, frame: CGRect(x: -600, y: 50, width: 500, height: 400), scale: 1)
        let localBounds = CGRect(origin: .zero, size: bDisplay.frame.size)
        var bSession = RegionSelectionSession(displays: [bDisplay])

        bSession.hover(atGlobalPoint: CGPoint(x: -400, y: 200))
        let centerLoupe = bSession.overlayPresentation(for: 2).magnifierRect
        XCTAssertEqual(centerLoupe, CGRect(x: 220, y: 170, width: 112, height: 112))
        XCTAssertTrue(localBounds.contains(centerLoupe!))
        XCTAssertFalse(centerLoupe!.contains(CGPoint(x: 200, y: 150)))

        bSession.hover(atGlobalPoint: CGPoint(x: -120, y: 200))
        let rightEdgeLoupe = bSession.overlayPresentation(for: 2).magnifierRect
        XCTAssertEqual(rightEdgeLoupe, CGRect(x: 348, y: 170, width: 112, height: 112))
        XCTAssertTrue(localBounds.contains(rightEdgeLoupe!))
        XCTAssertFalse(rightEdgeLoupe!.contains(CGPoint(x: 480, y: 150)))

        bSession.hover(atGlobalPoint: CGPoint(x: -400, y: 440))
        let topEdgeLoupe = bSession.overlayPresentation(for: 2).magnifierRect
        XCTAssertEqual(topEdgeLoupe, CGRect(x: 220, y: 258, width: 112, height: 112))
        XCTAssertTrue(localBounds.contains(topEdgeLoupe!))
        XCTAssertFalse(topEdgeLoupe!.contains(CGPoint(x: 200, y: 390)))

        XCTAssertEqual(bSession.beginSelection(atGlobalPoint: CGPoint(x: -400, y: 200)), .ongoing)
        bSession.updateSelection(toGlobalPoint: CGPoint(x: 200, y: 600))
        let crossScreenLoupe = bSession.overlayPresentation(for: 2).magnifierRect
        XCTAssertEqual(crossScreenLoupe, CGRect(x: 368, y: 268, width: 112, height: 112))
        XCTAssertTrue(localBounds.contains(crossScreenLoupe!))
        XCTAssertFalse(crossScreenLoupe!.contains(CGPoint(x: 500, y: 400)))

        // 每屏独立点/像素换算（含 2× Retina、负坐标与 1.5× 混合缩放）
        let retinaDisplay = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 2)
        var retinaSession = RegionSelectionSession(
            surfaces: [RegionSelectionSession.DisplaySurface(display: retinaDisplay, pixelSize: CGSize(width: 800, height: 600))],
            magnifierSamplePointSize: CGSize(width: 20, height: 20)
        )
        retinaSession.hover(atGlobalPoint: CGPoint(x: 100, y: 250))
        XCTAssertEqual(
            retinaSession.overlayPresentation(for: 1).magnifierSamplePixelRect,
            CGRect(x: 180, y: 80, width: 40, height: 40)
        )

        let mixedNegativeDisplay = CaptureDisplay(id: 3, frame: CGRect(x: -600, y: -200, width: 400, height: 200), scale: 1.5)
        var mixedSession = RegionSelectionSession(
            surfaces: [RegionSelectionSession.DisplaySurface(display: mixedNegativeDisplay, pixelSize: CGSize(width: 600, height: 300))],
            magnifierSamplePointSize: CGSize(width: 20, height: 20)
        )
        mixedSession.hover(atGlobalPoint: CGPoint(x: -500, y: -50))
        XCTAssertEqual(
            mixedSession.overlayPresentation(for: 3).magnifierSamplePixelRect,
            CGRect(x: 135, y: 60, width: 30, height: 30)
        )
        XCTAssertEqual(mixedSession.beginSelection(atGlobalPoint: CGPoint(x: -500, y: -50)), .ongoing)
        mixedSession.updateSelection(toGlobalPoint: CGPoint(x: 300, y: 500))
        XCTAssertEqual(
            mixedSession.overlayPresentation(for: 3).magnifierSamplePixelRect,
            CGRect(x: 570, y: 0, width: 30, height: 30)
        )
    }

    func testMultiDisplaySessionAndLockedBorderStateTransitionsInProcess() throws {
        let displayA = CaptureDisplay(id: 11, frame: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 2)
        let displayB = CaptureDisplay(id: 22, frame: CGRect(x: -600, y: 50, width: 500, height: 400), scale: 1)
        let candidates = [
            WindowCandidate(frame: CGRect(x: 40, y: 50, width: 160, height: 120), ownerPID: 201),
            WindowCandidate(frame: CGRect(x: -700, y: 100, width: 350, height: 200), ownerPID: 301),
        ]
        var session = RegionSelectionSession(displays: [displayA, displayB], windowCandidates: candidates)

        // 1. 跨屏悬停切换：旧屏高亮与放大镜立即清空，新屏命中交集候选
        session.hover(atGlobalPoint: CGPoint(x: 80, y: 90))
        XCTAssertEqual(session.overlayPresentation(for: 11).highlightedRect, CGRect(x: 40, y: 50, width: 160, height: 120))
        XCTAssertNotNil(session.overlayPresentation(for: 11).magnifierRect)
        XCTAssertEqual(session.overlayPresentation(for: 22), .idle)

        session.hover(atGlobalPoint: CGPoint(x: -500, y: 150))
        XCTAssertEqual(session.overlayPresentation(for: 11), .idle)
        XCTAssertEqual(session.overlayPresentation(for: 22).highlightedRect, CGRect(x: 0, y: 50, width: 250, height: 200))
        XCTAssertNotNil(session.overlayPresentation(for: 22).magnifierRect)

        // 2. 在 B 屏按下绑定后，A 屏的按下/抬起不得夺走或提前结束 B 屏选区；6pt 内保持窗口候选，超 6pt 切自由框选并支持空格平移
        XCTAssertEqual(session.beginSelection(atGlobalPoint: CGPoint(x: -480, y: 190), on: 22), .ongoing)
        XCTAssertEqual(session.beginSelection(atGlobalPoint: CGPoint(x: 100, y: 100), on: 11), .ongoing)
        XCTAssertEqual(session.completeSelection(atGlobalPoint: CGPoint(x: 200, y: 200), from: 11), .ongoing)
        session.updateSelection(toGlobalPoint: CGPoint(x: -477, y: 192), from: 22)
        XCTAssertEqual(session.overlayPresentation(for: 22).highlightedRect, CGRect(x: 0, y: 50, width: 250, height: 200))

        session.updateSelection(toGlobalPoint: CGPoint(x: -560, y: 110), from: 22)
        XCTAssertEqual(session.overlayPresentation(for: 22).highlightedRect, CGRect(x: 40, y: 60, width: 80, height: 80))
        XCTAssertTrue(session.overlayPresentation(for: 22).hintText.contains("松开翻译"))

        session.setSpacePressed(true)
        session.updateSelection(toGlobalPoint: CGPoint(x: 200, y: 550))
        XCTAssertEqual(session.overlayPresentation(for: 22).highlightedRect, CGRect(x: 420, y: 320, width: 80, height: 80))
        XCTAssertEqual(session.overlayPresentation(for: 11), .idle)
        session.setSpacePressed(false)

        XCTAssertEqual(
            session.lockCurrentSelection(),
            .finished(RegionSelection(displayID: 22, globalRect: CGRect(x: -180, y: 370, width: 80, height: 80), action: .lock))
        )

        // 3. 锁定边框状态机：单屏内保持尺寸拖动、越界收束及右上角关闭按钮点击判定
        var border = try XCTUnwrap(
            RegionSelectionSession.LockedBorder(
                rect: CGRect(x: -540, y: 130, width: 90, height: 70),
                in: displayB
            )
        )
        border.mouseDown(atLocalPoint: CGPoint(x: 20, y: 20), locationInWindow: CGPoint(x: 20, y: 20))
        XCTAssertEqual(
            border.mouseDragged(toGlobalPoint: CGPoint(x: -480, y: 180)),
            CGRect(x: -500, y: 160, width: 90, height: 70)
        )
        XCTAssertEqual(
            border.mouseDragged(toGlobalPoint: CGPoint(x: 300, y: 700)),
            CGRect(x: -190, y: 380, width: 90, height: 70)
        )
        XCTAssertFalse(border.mouseUp(atLocalPoint: CGPoint(x: 20, y: 20)))

        let closeCenter = CGPoint(x: border.closeButtonRect.midX, y: border.closeButtonRect.midY)
        border.mouseDown(atLocalPoint: closeCenter, locationInWindow: closeCenter)
        XCTAssertNil(border.mouseDragged(toGlobalPoint: CGPoint(x: -400, y: 200)))
        XCTAssertTrue(border.mouseUp(atLocalPoint: closeCenter))

        let smallBorder = try XCTUnwrap(
            RegionSelectionSession.LockedBorder(
                rect: CGRect(x: -540, y: 130, width: 24, height: 24),
                in: displayB
            )
        )
        XCTAssertEqual(smallBorder.closeButtonRect.size, CGSize(width: 20, height: 20))
        XCTAssertEqual(smallBorder.closeButtonHitRect.size, CGSize(width: 24, height: 24))

        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let nearBottomSelection = CGRect(x: 200, y: 12, width: 300, height: 120)
        let flippedHint = RegionSelectOverlayView.hintFrame(
            boxSize: CGSize(width: 280, height: 32),
            selection: nearBottomSelection,
            magnifier: nil,
            in: screen
        )
        XCTAssertGreaterThanOrEqual(flippedHint.minY, nearBottomSelection.maxY)
    }

    func testCaptureSizeToleranceNegativeOriginULPDriftLocalizedDockAndFractionalCrop() throws {
        // HiDPI 缩放与 1px 舍入：比例吻合即接受，横纵颠倒或严重失真拒绝
        XCTAssertTrue(ScreenCaptureKitCapturer.isAcceptableCaptureSize(
            imageWidth: 2880, imageHeight: 1800,
            expectedWidth: 2880, expectedHeight: 1800
        ))
        XCTAssertTrue(ScreenCaptureKitCapturer.isAcceptableCaptureSize(
            imageWidth: 2560, imageHeight: 1440,
            expectedWidth: 3840, expectedHeight: 2160
        ))
        XCTAssertFalse(ScreenCaptureKitCapturer.isAcceptableCaptureSize(
            imageWidth: 1440, imageHeight: 2560,
            expectedWidth: 2560, expectedHeight: 1440
        ))

        // 负坐标屏幕上的浮点 ULP 漂移容差与边缘分数裁图不返回 nil
        let negativeDisplay = CaptureDisplay(id: 9, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900), scale: 2)
        let driftedRect = CGRect(x: -1440 - 1e-9, y: 10.25, width: 1440 + 1e-9, height: 100.5)
        XCTAssertTrue(RegionClamp.contains(negativeDisplay.frame, rect: driftedRect))
        XCTAssertFalse(RegionClamp.contains(negativeDisplay.frame, rect: CGRect(x: -1443, y: 10, width: 200, height: 100)))

        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 2880, height: 1800, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 2880, height: 1800))
        let frozen = FrozenScreen(display: negativeDisplay, image: try XCTUnwrap(ctx.makeImage()))
        let cropped = frozen.crop(driftedRect)
        XCTAssertNotNil(cropped, "负坐标屏带浮点微差与分数像素边缘的选区应正常裁剪")

        // 中文系统下本地化名称「程序坞」按 bundleID 排除
        let dockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        if let dockPID {
            let localizedDock = WindowCandidate(
                frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                ownerPID: dockPID,
                ownerName: "程序坞"
            )
            let filtered = RegionClamp.windowCandidates(from: [localizedDock], in: Self.adjacent[0], excludingPID: 99999, minimum: 6)
            XCTAssertTrue(filtered.isEmpty, "中文本地化名称的程序坞窗口应按 bundleID 排除")
        }
    }
}

extension RegionSelectionSession.DisplaySurface {
    init(
        display: CaptureDisplay,
        pixelSize: CGSize? = nil,
        windowCandidates: [WindowCandidate],
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        minimumSelection: CGFloat = 6
    ) {
        self.init(
            display: display,
            pixelSize: pixelSize,
            windowCandidates: RegionClamp.windowCandidates(
                from: windowCandidates,
                in: display.frame,
                excludingPID: excludingPID,
                minimum: minimumSelection
            )
        )
    }
}

extension RegionSelectionSession {
    init(
        displays: [CaptureDisplay],
        windowCandidates: [WindowCandidate] = [],
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        minimumSelection: CGFloat = 6,
        magnifierSamplePointSize: CGSize = CGSize(width: 28, height: 28)
    ) {
        self.init(
            surfaces: displays.map {
                DisplaySurface(
                    display: $0,
                    windowCandidates: windowCandidates,
                    excludingPID: excludingPID,
                    minimumSelection: minimumSelection
                )
            },
            minimumSelection: minimumSelection,
            magnifierSamplePointSize: magnifierSamplePointSize
        )
    }

    init(
        screenFrames: [CGRect],
        windowCandidates: [WindowCandidate] = [],
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        minimumSelection: CGFloat = 6,
        magnifierSamplePointSize: CGSize = CGSize(width: 28, height: 28)
    ) {
        self.init(
            displays: screenFrames.enumerated().map { index, frame in
                CaptureDisplay(id: CGDirectDisplayID(index + 1), frame: frame, scale: 1)
            },
            windowCandidates: windowCandidates,
            excludingPID: excludingPID,
            minimumSelection: minimumSelection,
            magnifierSamplePointSize: magnifierSamplePointSize
        )
    }
}
