import AppKit
import QuartzCore
import SwiftUI

enum PanelLayerTransform {
    static func centered(boundsSize: CGSize, anchorPoint: CGPoint, offset: CGVector, scale: CGFloat) -> CATransform3D {
        let centerOffsetX = (0.5 - anchorPoint.x) * boundsSize.width
        let centerOffsetY = (0.5 - anchorPoint.y) * boundsSize.height
        var transform = CATransform3DIdentity
        transform.m11 = scale
        transform.m22 = scale
        transform.m41 = (1 - scale) * centerOffsetX + offset.dx
        transform.m42 = (1 - scale) * centerOffsetY + offset.dy
        return transform
    }

    static func transformAnimation(from: CATransform3D, to: CATransform3D, duration: TimeInterval) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = DesignTokens.Motion.caTimingFunction
        return animation
    }
}

@MainActor
enum FloatingPanelMotion {
    static func cancelAnimations(on panel: NSWindow) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1
        panel.contentView?.layer?.removeAnimation(forKey: "appear")
        panel.contentView?.layer?.transform = CATransform3DIdentity
    }

    static func appear(
        _ panel: NSWindow, rise: CGFloat, scale: CGFloat = 1,
        duration: TimeInterval, reduceMotion: Bool, makeKey: Bool = false
    ) {
        appear(panel, offset: CGVector(dx: 0, dy: -rise), scale: scale, duration: duration, reduceMotion: reduceMotion, makeKey: makeKey)
    }

    static func appear(
        _ panel: NSWindow, offset: CGVector, scale: CGFloat = 1,
        duration: TimeInterval, reduceMotion: Bool, makeKey: Bool = false
    ) {
        guard !reduceMotion else {
            panel.alphaValue = 1
            orderFront(panel, makeKey: makeKey)
            return
        }
        panel.alphaValue = 0
        panel.contentView?.wantsLayer = true
        panel.contentView?.layoutSubtreeIfNeeded()
        let start = PanelLayerTransform.centered(
            boundsSize: contentBoundsSize(of: panel),
            anchorPoint: panel.contentView?.layer?.anchorPoint ?? .zero,
            offset: offset,
            scale: scale
        )
        let animation = PanelLayerTransform.transformAnimation(from: start, to: CATransform3DIdentity, duration: duration)
        orderFront(panel, makeKey: makeKey)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = DesignTokens.Motion.caTimingFunction
            panel.animator().alphaValue = 1
        }
        panel.contentView?.layer?.transform = CATransform3DIdentity
        panel.contentView?.layer?.add(animation, forKey: "appear")
    }

    static func fadeOutAndClose(
        _ panel: NSWindow, duration: TimeInterval, reduceMotion: Bool,
        contractScale: CGFloat? = nil, completion: (@MainActor () -> Void)? = nil
    ) {
        guard !reduceMotion else {
            completion?()
            panel.contentViewController = nil
            panel.close()
            return
        }
        if let contractScale, let contentView = panel.contentView {
            contentView.wantsLayer = true
            contentView.layoutSubtreeIfNeeded()
            if let layer = contentView.layer {
                let target = PanelLayerTransform.centered(
                    boundsSize: contentBoundsSize(of: panel),
                    anchorPoint: layer.anchorPoint,
                    offset: .zero,
                    scale: contractScale
                )
                let contract = PanelLayerTransform.transformAnimation(from: CATransform3DIdentity, to: target, duration: duration)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.transform = target
                CATransaction.commit()
                layer.add(contract, forKey: "handoffContract")
            }
        }
        let closeGuard = CloseOnce(panel: panel, completion: completion)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = DesignTokens.Motion.caTimingFunction
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { closeGuard.finish() }
        }
        closeGuard.scheduleFallback(after: duration + 0.1)
    }

    private static func orderFront(_ panel: NSWindow, makeKey: Bool) {
        if let nonActivating = panel as? NonActivatingPanel {
            nonActivating.allowsKeyStatus = makeKey
            nonActivating.orderFrontRegardless()
            if makeKey { nonActivating.makeKey() }
        } else if makeKey {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    private static func contentBoundsSize(of panel: NSWindow) -> CGSize {
        guard let bounds = panel.contentView?.bounds, bounds.width > 0, bounds.height > 0 else {
            return panel.frame.size
        }
        return bounds.size
    }

    @MainActor
    private final class CloseOnce {
        private weak var panel: NSWindow?
        private var completion: (@MainActor () -> Void)?
        private var fallbackTask: Task<Void, Never>?
        private var finished = false

        init(panel: NSWindow, completion: (@MainActor () -> Void)?) {
            self.panel = panel
            self.completion = completion
        }

        func finish() {
            guard !finished else { return }
            finished = true
            fallbackTask?.cancel()
            fallbackTask = nil
            completion?()
            completion = nil
            panel?.contentViewController = nil
            panel?.close()
        }

        func scheduleFallback(after delay: TimeInterval) {
            fallbackTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                finish()
            }
        }
    }
}

enum PanelContentTransition: Equatable {
    case none
    case crossfade(duration: TimeInterval)
    case reveal(duration: TimeInterval, offset: CGVector, scale: CGFloat)
}

/// Wraps NSHostingView inside a plain NSView so AppKit's updateAnimatedWindowSize
/// cannot animate window bounds away from explicit panel sizing and edge drags.
final class PanelContentContainer<Content: View>: NSViewController {
    private var contentView: NSHostingView<Content>

    init(contentView: NSHostingView<Content>) {
        self.contentView = contentView
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override func loadView() {
        let container = NSView()
        container.wantsLayer = true
        install(contentView, in: container)
        view = container
    }

    func replaceContentView(
        transition: PanelContentTransition,
        prepareNextContent: () -> NSHostingView<Content>
    ) {
        let container = view
        container.layer?.removeAnimation(forKey: "crossfade")

        let newContentView = prepareNextContent()
        contentView.layer?.removeAllAnimations()
        contentView.removeFromSuperview()

        contentView = newContentView
        install(newContentView, in: container)
        container.layoutSubtreeIfNeeded()

        switch transition {
        case .none:
            resetContentPresentation(newContentView)
        case .crossfade(let duration):
            resetContentPresentation(newContentView)
            guard duration > 0 else { return }
            let fade = CATransition()
            fade.type = .fade
            fade.duration = duration
            fade.timingFunction = DesignTokens.Motion.caTimingFunction
            container.layer?.add(fade, forKey: "crossfade")
        case .reveal(let duration, let offset, let scale):
            guard duration > 0 else {
                resetContentPresentation(newContentView)
                return
            }
            applyReveal(to: newContentView, duration: duration, offset: offset, scale: scale)
        }
    }

    func clearContent() {
        if isViewLoaded {
            view.layer?.removeAllAnimations()
            contentView.layer?.removeAllAnimations()
        }
    }

    private func install(_ hostingView: NSHostingView<Content>, in container: NSView) {
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: container.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    private func resetContentPresentation(_ hostingView: NSHostingView<Content>) {
        hostingView.wantsLayer = true
        hostingView.layer?.removeAllAnimations()
        hostingView.layer?.transform = CATransform3DIdentity
        hostingView.alphaValue = 1
    }

    private func applyReveal(
        to newContentView: NSHostingView<Content>,
        duration: TimeInterval,
        offset: CGVector,
        scale: CGFloat
    ) {
        newContentView.wantsLayer = true
        newContentView.layer?.removeAllAnimations()
        newContentView.alphaValue = 0

        let start = PanelLayerTransform.centered(
            boundsSize: newContentView.bounds.size,
            anchorPoint: newContentView.layer?.anchorPoint ?? .zero,
            offset: offset,
            scale: scale
        )
        let animation = PanelLayerTransform.transformAnimation(
            from: start, to: CATransform3DIdentity, duration: duration
        )
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = DesignTokens.Motion.caTimingFunction
            newContentView.animator().alphaValue = 1
        }
        newContentView.layer?.transform = CATransform3DIdentity
        newContentView.layer?.add(animation, forKey: "reveal")
    }
}

final class NonActivatingPanel: NSPanel {
    var allowsKeyStatus = false

    override var canBecomeKey: Bool { allowsKeyStatus }

    override func makeKey() {
        guard allowsKeyStatus else { return }
        super.makeKey()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        allowsKeyStatus = true
        super.makeKeyAndOrderFront(sender)
    }

    static func floating(contentViewController: NSViewController) -> NonActivatingPanel {
        let panel = NonActivatingPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentViewController = contentViewController
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        return panel
    }
}
