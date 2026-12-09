import AppKit
import SwiftUI
import XCTest
@testable import Glance

/// 译文面板替换过渡、淡出释放、居中缩放与交接动效验证。
@MainActor
final class TranslationPanelTransitionTests: TranslationPanelTestCase {
    override func setUp() async throws {
        try await super.setUp()
        await requireSoleGlanceInstance()
    }

    func testUnpinnedReplaceReusesPanelShellRelocatesAndResetsModules() async throws {
        await waitUntil { self.visibleFloatingPanels().isEmpty }
        port = LifecycleStubPort(behavior: .deltas(["译文内容"]))
        controller = TranslationPanelController(
            makeSession: { [unowned self] in self.makeSession() },
            reduceMotion: { false }
        )
        let firstSelection = NSRect(x: 500, y: 540, width: 90, height: 18)
        controller.show(
            captured: CapturedText(text: "first unpinned", method: .accessibility, frame: firstSelection),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        controller.applyUserResize(toWidth: 620)
        controller.applyUserResize(to: 480)

        let originalWindowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let originalWindow = try XCTUnwrap(NSApp.window(withWindowNumber: originalWindowNumber))
        let originalHost = try XCTUnwrap(originalWindow.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> }.first)
        let originalSession = originalHost.rootView.session
        let originalSizing = try XCTUnwrap(controller.sizingModuleForTesting)
        let originalExecution = try XCTUnwrap(controller.execution)
        XCTAssertEqual(originalSizing.mode, .manual)

        let secondSelection = NSRect(x: 120, y: 620, width: 90, height: 18)
        controller.show(
            captured: CapturedText(text: "second unpinned", method: .accessibility, frame: secondSelection),
            action: .translate
        )

        XCTAssertEqual(controller.panelWindowNumber, originalWindowNumber, "Unpinned replace reuses the same NonActivatingPanel")
        XCTAssertEqual(visibleFloatingPanels().map(\.windowNumber), [originalWindowNumber], "Only one visible NonActivatingPanel exists during unpinned replace")
        let replacedHosts = originalWindow.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> } ?? []
        XCTAssertEqual(replacedHosts.count, 1)
        XCTAssertEqual(originalWindow.contentView?.subviews.count, 1, "Relocated reveal transition mounts no outgoing snapshot view")
        let replacedHost = try XCTUnwrap(replacedHosts.first)
        XCTAssertNotIdentical(replacedHost, originalHost)
        XCTAssertNotIdentical(replacedHost.rootView.session, originalSession)
        XCTAssertNotIdentical(controller.sizingModuleForTesting, originalSizing)
        XCTAssertEqual(controller.sizingModuleForTesting?.mode, .auto)
        XCTAssertNil(originalSession.phase)
        XCTAssertFalse(originalExecution.execute(.resend))
        XCTAssertFalse(controller.isPinned)
        XCTAssertEqual(originalWindow.level, .normal)

        let replacedFrame = try XCTUnwrap(controller.panelFrame)
        XCTAssertEqual(replacedFrame.width, PanelSizing.initialWidth, accuracy: 0.5)
        XCTAssertEqual(replacedFrame.minX, secondSelection.minX, accuracy: 0.5)
        await waitUntil { self.session.phase?.content == .done }
        XCTAssertEqual(self.session.phase?.original, "second unpinned")
    }

    func testExplicitDismissClosesPanelAndReopenCreatesFreshUnpinnedWindow() async throws {
        await waitUntil { self.visibleFloatingPanels().isEmpty }
        port = LifecycleStubPort(behavior: .deltas(["译文内容"]))
        controller = TranslationPanelController(
            makeSession: { [unowned self] in self.makeSession() },
            reduceMotion: { false }
        )
        let selection = NSRect(x: 320, y: 520, width: 90, height: 18)
        controller.show(
            captured: CapturedText(text: "before dismiss", method: .accessibility, frame: selection),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        controller.togglePin()
        XCTAssertTrue(controller.isPinned)

        let firstWindowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let firstWindow = try XCTUnwrap(NSApp.window(withWindowNumber: firstWindowNumber))
        XCTAssertEqual(firstWindow.level, .floating)

        controller.dismiss()
        XCTAssertNil(controller.panelWindowNumber, "Explicit dismiss clears active panelWindowNumber immediately")
        XCTAssertTrue(firstWindow.ignoresMouseEvents, "Fading dismissed window ignores mouse events immediately")
        XCTAssertFalse(controller.isPinned)
        await waitUntil { !firstWindow.isVisible && firstWindow.contentView == nil }
        XCTAssertFalse(firstWindow.isVisible, "Dismissed window closes after fade finishes")
        XCTAssertNil(firstWindow.contentViewController, "Closed window releases contentViewController")
        XCTAssertNil(firstWindow.contentView, "Closed window releases contentView")

        controller.show(
            captured: CapturedText(text: "after dismiss", method: .accessibility, frame: selection),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        let reopenedWindowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let reopenedWindow = try XCTUnwrap(NSApp.window(withWindowNumber: reopenedWindowNumber))
        XCTAssertNotIdentical(reopenedWindow, firstWindow, "Reopening after explicit dismiss creates a fresh NonActivatingPanel")
        XCTAssertFalse(controller.isPinned)
        XCTAssertEqual(reopenedWindow.level, .normal)
    }

    func testScreenshotDismissFadesOutAndReleasesWindowContent() async throws {
        await waitUntil { self.visibleFloatingPanels().isEmpty }
        let port = LifecycleStubPort(behavior: .deltas(["截图译文"]))
        var currentSession: TranslationSession?
        controller = TranslationPanelController(
            makeSession: {
                let next = TranslationSession(
                    service: port,
                    settings: { LLMSettings() },
                    recognizeImageText: { _ in .text("screenshot text") }
                )
                currentSession = next
                return next
            },
            reduceMotion: { false }
        )
        controller.show(image: makeTestImage(), selectionFrame: nil)
        let screenshotSession = try XCTUnwrap(currentSession)
        await waitUntil { screenshotSession.phase?.content == .done }
        let windowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let window = try XCTUnwrap(NSApp.window(withWindowNumber: windowNumber))

        controller.dismiss()
        XCTAssertNil(controller.panelWindowNumber)
        XCTAssertNil(screenshotSession.phase)
        await waitUntil { !window.isVisible && window.contentView == nil }
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(window.contentViewController)
        XCTAssertNil(window.contentView)
    }

    func testReplacementTransitionSelectionAndCenteredRevealTransform() {
        XCTAssertEqual(
            TranslationPanelController.replacementTransition(relocated: false, reduceMotion: true),
            .none
        )
        XCTAssertEqual(
            TranslationPanelController.replacementTransition(relocated: true, reduceMotion: true),
            .none
        )
        XCTAssertEqual(
            TranslationPanelController.replacementTransition(relocated: false, reduceMotion: false),
            .crossfade(duration: DesignTokens.Motion.panelReplaceDuration)
        )
        XCTAssertEqual(
            TranslationPanelController.replacementTransition(relocated: true, reduceMotion: false),
            .reveal(
                duration: DesignTokens.Motion.panelReplaceDuration,
                offset: CGVector(dx: 0, dy: -DesignTokens.Motion.panelRise),
                scale: DesignTokens.Motion.panelHandoffScale
            )
        )

        let size = CGSize(width: 440, height: 400)
        let offset = CGVector(dx: 0, dy: -8)
        let scale: CGFloat = 0.96
        let bottomLeftAnchorTransform = PanelLayerTransform.centered(
            boundsSize: size,
            anchorPoint: .zero,
            offset: offset,
            scale: scale
        )
        func apply(_ transform: CATransform3D, to point: CGPoint) -> CGPoint {
            CGPoint(
                x: point.x * transform.m11 + transform.m41,
                y: point.y * transform.m22 + transform.m42
            )
        }
        let center = apply(bottomLeftAnchorTransform, to: CGPoint(x: 220, y: 200))
        XCTAssertEqual(center.x, 220, accuracy: 0.001)
        XCTAssertEqual(center.y, 192, accuracy: 0.001)
        let bottomLeft = apply(bottomLeftAnchorTransform, to: CGPoint(x: 0, y: 0))
        let topRight = apply(bottomLeftAnchorTransform, to: CGPoint(x: 440, y: 400))
        XCTAssertEqual(topRight.x - bottomLeft.x, 440 * scale, accuracy: 0.001)
        XCTAssertEqual(topRight.y - bottomLeft.y, 400 * scale, accuracy: 0.001)

        let centeredAnchorTransform = PanelLayerTransform.centered(
            boundsSize: size,
            anchorPoint: CGPoint(x: 0.5, y: 0.5),
            offset: offset,
            scale: scale
        )
        let centeredOrigin = apply(centeredAnchorTransform, to: .zero)
        XCTAssertEqual(centeredOrigin.x, 0, accuracy: 0.001)
        XCTAssertEqual(centeredOrigin.y, -8, accuracy: 0.001)
    }

    func testRapidPinnedReplacementsCancelPriorSnapshotAndReduceMotionSkipsOverlay() async throws {
        await waitUntil { self.visibleFloatingPanels().isEmpty }
        port = LifecycleStubPort(behavior: .deltas(["译文"]))
        controller = TranslationPanelController(
            makeSession: { [unowned self] in self.makeSession() },
            reduceMotion: { false }
        )
        let selection = NSRect(x: 360, y: 500, width: 80, height: 18)
        controller.show(
            captured: CapturedText(text: "one", method: .accessibility, frame: selection),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        controller.togglePin()
        let windowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let window = try XCTUnwrap(NSApp.window(withWindowNumber: windowNumber))

        controller.show(
            captured: CapturedText(text: "two", method: .accessibility, frame: selection),
            action: .translate
        )
        controller.show(
            captured: CapturedText(text: "three", method: .accessibility, frame: selection),
            action: .translate
        )
        XCTAssertEqual(controller.panelWindowNumber, windowNumber)
        let hosts = window.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> } ?? []
        XCTAssertEqual(hosts.count, 1, "Rapid replacements keep exactly one NSHostingView mounted")
        XCTAssertLessThanOrEqual(window.contentView?.subviews.count ?? 0, 2, "Prior snapshot overlay is removed before mounting a new one")
        await waitUntil { self.session.phase?.content == .done }
        await waitUntil { (window.contentView?.subviews.count ?? 0) == 1 }
        XCTAssertEqual(hosts.first?.alphaValue, 1)
        controller.dismiss()
        await waitUntil { self.visibleFloatingPanels().isEmpty }

        controller = TranslationPanelController(
            makeSession: { [unowned self] in self.makeSession() },
            reduceMotion: { true }
        )
        controller.show(
            captured: CapturedText(text: "reduced one", method: .accessibility, frame: selection),
            action: .translate
        )
        await waitUntil { self.session.phase?.content == .done }
        controller.togglePin()
        let reducedNumber = try XCTUnwrap(controller.panelWindowNumber)
        let reducedWindow = try XCTUnwrap(NSApp.window(withWindowNumber: reducedNumber))

        controller.show(
            captured: CapturedText(text: "reduced two", method: .accessibility, frame: selection),
            action: .translate
        )
        XCTAssertEqual(controller.panelWindowNumber, reducedNumber)
        XCTAssertEqual(reducedWindow.contentView?.subviews.count, 1, "Reduce Motion skips crossfade snapshot overlay")
        let reducedHost = try XCTUnwrap(reducedWindow.contentView?.subviews.compactMap { $0 as? NSHostingView<TranslationPanelView> }.first)
        XCTAssertEqual(reducedHost.alphaValue, 1)

        controller.dismiss()
        XCTAssertNil(controller.panelWindowNumber)
        XCTAssertFalse(reducedWindow.isVisible, "Reduce Motion closes dismissed panel synchronously")
        XCTAssertNil(reducedWindow.contentViewController)
        XCTAssertNil(reducedWindow.contentView)
    }

    func testAppearTransformParametersAndDirectionalReplacementTransition() {
        let panelFrame = CGRect(x: 300, y: 200, width: 440, height: 300)
        let maxOffset = DesignTokens.Motion.panelHandoffMaxOffset
        XCTAssertEqual(maxOffset, 16)

        let standard = TranslationPanelController.appearTransformParameters(
            origin: .standard,
            panelFrame: panelFrame
        )
        XCTAssertEqual(standard.offset, CGVector(dx: 0, dy: -DesignTokens.Motion.panelRise))
        XCTAssertEqual(standard.scale, DesignTokens.Motion.panelAppearScale)

        let aboveAnchor = CGRect(x: 480, y: 560, width: 80, height: 32)
        let fromAbove = TranslationPanelController.appearTransformParameters(
            origin: .anchorRect(aboveAnchor),
            panelFrame: panelFrame
        )
        XCTAssertEqual(fromAbove.offset.dx, 0, accuracy: 0.001)
        XCTAssertEqual(fromAbove.offset.dy, maxOffset, accuracy: 0.001)
        XCTAssertEqual(fromAbove.scale, DesignTokens.Motion.panelHandoffScale)

        let belowAnchor = CGRect(x: 480, y: 80, width: 80, height: 32)
        let fromBelow = TranslationPanelController.appearTransformParameters(
            origin: .anchorRect(belowAnchor),
            panelFrame: panelFrame
        )
        XCTAssertEqual(fromBelow.offset.dx, 0, accuracy: 0.001)
        XCTAssertEqual(fromBelow.offset.dy, -maxOffset, accuracy: 0.001)
        XCTAssertEqual(fromBelow.scale, DesignTokens.Motion.panelHandoffScale)

        let farLeftAnchor = CGRect(x: 40, y: 340, width: 80, height: 20)
        let fromLeft = TranslationPanelController.appearTransformParameters(
            origin: .anchorRect(farLeftAnchor),
            panelFrame: panelFrame
        )
        XCTAssertEqual(fromLeft.offset.dx, -maxOffset, accuracy: 0.001)
        XCTAssertEqual(fromLeft.offset.dy, 0, accuracy: 0.001)

        let farRightAnchor = CGRect(x: 920, y: 340, width: 80, height: 20)
        let fromRight = TranslationPanelController.appearTransformParameters(
            origin: .anchorRect(farRightAnchor),
            panelFrame: panelFrame
        )
        XCTAssertEqual(fromRight.offset.dx, maxOffset, accuracy: 0.001)
        XCTAssertEqual(fromRight.offset.dy, 0, accuracy: 0.001)

        let subtleAnchor = CGRect(x: 486, y: 344, width: 80, height: 20)
        let subtle = TranslationPanelController.appearTransformParameters(
            origin: .anchorRect(subtleAnchor),
            panelFrame: panelFrame
        )
        XCTAssertEqual(subtle.offset.dx, 6, accuracy: 0.001)
        XCTAssertEqual(subtle.offset.dy, 4, accuracy: 0.001)

        for invalidRect in [CGRect.null, CGRect.zero, CGRect(x: 100, y: 100, width: 0, height: 20)] {
            let fallback = TranslationPanelController.appearTransformParameters(
                origin: .anchorRect(invalidRect),
                panelFrame: panelFrame
            )
            XCTAssertEqual(fallback.offset, CGVector(dx: 0, dy: -DesignTokens.Motion.panelRise))
            XCTAssertEqual(fallback.scale, DesignTokens.Motion.panelAppearScale)
        }

        XCTAssertEqual(
            TranslationPanelController.replacementTransition(
                relocated: false,
                reduceMotion: false,
                appearOrigin: .anchorRect(aboveAnchor),
                panelFrame: panelFrame
            ),
            .crossfade(duration: DesignTokens.Motion.panelReplaceDuration)
        )
        XCTAssertEqual(
            TranslationPanelController.replacementTransition(
                relocated: true,
                reduceMotion: false,
                appearOrigin: .anchorRect(aboveAnchor),
                panelFrame: panelFrame
            ),
            .reveal(
                duration: DesignTokens.Motion.panelReplaceDuration,
                offset: CGVector(dx: 0, dy: maxOffset),
                scale: DesignTokens.Motion.panelHandoffScale
            )
        )
        XCTAssertEqual(
            TranslationPanelController.replacementTransition(
                relocated: true,
                reduceMotion: true,
                appearOrigin: .anchorRect(aboveAnchor),
                panelFrame: panelFrame
            ),
            .none
        )
    }

    func testAppearUsesCenteredTransformWithHandoffOriginAndInstantFrame() async throws {
        await waitUntil { self.visibleFloatingPanels().isEmpty }
        port = LifecycleStubPort(behavior: .deltas(["译文"]))
        controller = TranslationPanelController(
            makeSession: { [unowned self] in self.makeSession() },
            reduceMotion: { false }
        )
        let selection = NSRect(x: 420, y: 480, width: 90, height: 18)
        let hintBarRect = CGRect(x: 420, y: 520, width: 88, height: 32)

        controller.show(
            captured: CapturedText(text: "handoff source", method: .accessibility, frame: selection),
            action: .translate,
            appearOrigin: .anchorRect(hintBarRect)
        )

        let windowNumber = try XCTUnwrap(controller.panelWindowNumber)
        let window = try XCTUnwrap(NSApp.window(withWindowNumber: windowNumber))
        let contentView = try XCTUnwrap(window.contentView)
        let layer = try XCTUnwrap(contentView.layer)
        let appearAnimation = try XCTUnwrap(layer.animation(forKey: "appear") as? CABasicAnimation)
        let fromTransform = try XCTUnwrap(appearAnimation.fromValue as? CATransform3D)
        let boundsSize = contentView.bounds.width > 0 && contentView.bounds.height > 0
            ? contentView.bounds.size
            : window.frame.size
        let anchor = CGPoint(
            x: layer.anchorPoint.x * boundsSize.width,
            y: layer.anchorPoint.y * boundsSize.height
        )
        func apply(_ transform: CATransform3D, to point: CGPoint) -> CGPoint {
            let localX = point.x - anchor.x
            let localY = point.y - anchor.y
            return CGPoint(
                x: anchor.x + localX * transform.m11 + transform.m41,
                y: anchor.y + localY * transform.m22 + transform.m42
            )
        }
        let maxOffset = DesignTokens.Motion.panelHandoffMaxOffset
        let expectedDx = min(max(hintBarRect.midX - window.frame.midX, -maxOffset), maxOffset)
        let expectedDy = min(max(hintBarRect.midY - window.frame.midY, -maxOffset), maxOffset)
        let transformedCenter = apply(
            fromTransform,
            to: CGPoint(x: boundsSize.width / 2, y: boundsSize.height / 2)
        )
        XCTAssertEqual(transformedCenter.x, boundsSize.width / 2 + expectedDx, accuracy: 0.01)
        XCTAssertEqual(transformedCenter.y, boundsSize.height / 2 + expectedDy, accuracy: 0.01)
        let bottomLeft = apply(fromTransform, to: .zero)
        let topRight = apply(fromTransform, to: CGPoint(x: boundsSize.width, y: boundsSize.height))
        XCTAssertEqual(topRight.x - bottomLeft.x, boundsSize.width * DesignTokens.Motion.panelHandoffScale, accuracy: 0.01)
        XCTAssertEqual(topRight.y - bottomLeft.y, boundsSize.height * DesignTokens.Motion.panelHandoffScale, accuracy: 0.01)
        XCTAssertEqual(appearAnimation.duration, DesignTokens.Motion.panelAppearDuration, accuracy: 0.001)
        XCTAssertTrue(CATransform3DEqualToTransform(layer.transform, CATransform3DIdentity))
        await waitUntil { self.session.phase?.content == .done }
    }
}
