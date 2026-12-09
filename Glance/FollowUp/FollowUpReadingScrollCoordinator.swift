import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class FollowUpReadingPosition {
    weak var scrollView: NSScrollView?
    private(set) var isAnimatingScroll = false
    private var scrollAnimationToken = 0

    func invalidateScrollOperations() {
        scrollAnimationToken &+= 1
        isAnimatingScroll = false
    }

    func prepareScrollToLatest() -> Int {
        scrollAnimationToken &+= 1
        isAnimatingScroll = true
        return scrollAnimationToken
    }

    func scrollSmoothly(token: Int, duration: TimeInterval, reduceMotion: Bool, perform: () -> Void) {
        guard scrollAnimationToken == token else { return }
        guard !reduceMotion, let scroll = scrollView else {
            isAnimatingScroll = true
            perform()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scrollAnimationToken == token else { return }
                self.isAnimatingScroll = false
            }
            return
        }
        let startOrigin = scroll.contentView.bounds.origin
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        withAnimation(.none) { perform() }
        scroll.window?.layoutIfNeeded()
        scroll.layoutSubtreeIfNeeded()
        let targetOrigin = scroll.contentView.bounds.origin
        guard abs(targetOrigin.y - startOrigin.y) > 0.5 else {
            CATransaction.commit()
            isAnimatingScroll = false
            return
        }
        scroll.contentView.scroll(to: startOrigin)
        scroll.reflectScrolledClipView(scroll.contentView)
        CATransaction.commit()

        isAnimatingScroll = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            scroll.contentView.animator().setBoundsOrigin(targetOrigin)
            scroll.reflectScrolledClipView(scroll.contentView)
        } completionHandler: { [weak self, weak scroll] in
            MainActor.assumeIsolated {
                guard let self, self.scrollAnimationToken == token else { return }
                self.isAnimatingScroll = false
                if let scroll { scroll.reflectScrolledClipView(scroll.contentView) }
            }
        }
    }
}

struct FollowUpReadingBridge: NSViewRepresentable {
    let position: FollowUpReadingPosition

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.position = position
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.position = position
    }

    final class BridgeView: NSView {
        weak var position: FollowUpReadingPosition?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? NSScrollView {
                    position?.scrollView = scroll
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
