import AppKit

@MainActor
final class PanelFrameGestureHandler {
    enum EndResult: Equatable {
        case completed
        case restoredAutoGrowth
    }

    private enum Anchor {
        case bottomResize(startMouse: NSPoint)
        case sideResize(frame: CGRect, startMouse: NSPoint, includesHeight: Bool)
    }

    private var anchor: Anchor?

    func reset() { anchor = nil }

    static func effectiveBottomResizeBandHeight(verticalPadding: CGFloat) -> CGFloat {
        min(PanelSizing.bottomResizeBandHeight, verticalPadding)
    }

    static func effectiveCornerResizeBandHeight(verticalPadding: CGFloat) -> CGFloat {
        min(PanelSizing.cornerResizeBandSize, verticalPadding)
    }

    @discardableResult
    func beginIfHit(at location: NSPoint, panel: NonActivatingPanel, sizing: PanelSizingModule?) -> Bool {
        let frame = panel.frame
        guard frame.contains(location) else { return false }
        let verticalPadding = sizing?.contentLayout(at: frame.height).verticalPadding ?? PanelSizing.regularVerticalPadding
        let bottomBand = Self.effectiveBottomResizeBandHeight(verticalPadding: verticalPadding)
        let cornerHeight = Self.effectiveCornerResizeBandHeight(verticalPadding: verticalPadding)

        if location.x >= frame.maxX - PanelSizing.cornerResizeBandSize, location.y <= frame.minY + cornerHeight {
            anchor = .sideResize(frame: frame, startMouse: location, includesHeight: true)
            sizing?.beginBottomDrag(startHeight: frame.height)
            return true
        } else if location.x > frame.maxX - PanelSizing.sideResizeBandWidth {
            anchor = .sideResize(frame: frame, startMouse: location, includesHeight: false)
            return true
        } else if location.y < frame.minY + bottomBand {
            anchor = .bottomResize(startMouse: location)
            sizing?.beginBottomDrag(startHeight: frame.height)
            return true
        }
        return false
    }

    func move(at location: NSPoint, panel: NonActivatingPanel, sizing: PanelSizingModule?) {
        switch anchor {
        case .bottomResize(let startMouse):
            applyResizeDrag(startMouse: startMouse, at: location, panel: panel, sizing: sizing)
        case .sideResize(let frame, let startMouse, let includesHeight):
            applyUserResize(toWidth: frame.width + location.x - startMouse.x, panel: panel)
            if includesHeight {
                applyResizeDrag(startMouse: startMouse, at: location, panel: panel, sizing: sizing)
            }
        case nil:
            break
        }
    }

    @discardableResult
    func end(panel: NonActivatingPanel?, sizing: PanelSizingModule?) -> EndResult {
        defer { anchor = nil }
        let hadHeightDrag: Bool = switch anchor {
        case .bottomResize: true
        case .sideResize(_, _, let includesHeight): includesHeight
        case nil: false
        }
        if hadHeightDrag, let panel, let sizing, sizing.endBottomDrag(finalHeight: panel.frame.height) {
            return .restoredAutoGrowth
        }
        return .completed
    }

    func applyUserResize(to height: CGFloat, panel: NonActivatingPanel, sizing: PanelSizingModule) {
        let visible = ScreenAnchor.visibleFrame(containing: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        setPanelHeight(sizing.applyManualHeight(height, topY: panel.frame.maxY, screenMinY: visible.minY), panel: panel)
    }

    func applyUserResize(toWidth width: CGFloat, panel: NonActivatingPanel) {
        let visible = ScreenAnchor.visibleFrame(containing: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        panel.setFrame(PanelSizing.resizedFrame(toWidth: width, frame: panel.frame, visible: visible), display: true)
    }

    func applySizePreset(_ preset: PanelSizePreset, panel: NonActivatingPanel, sizing: PanelSizingModule) {
        let visible = ScreenAnchor.visibleFrame(containing: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        panel.setFrame(sizing.applyPreset(preset, current: panel.frame, visible: visible), display: true)
    }

    private func applyResizeDrag(
        startMouse: NSPoint,
        at mouse: NSPoint,
        panel: NonActivatingPanel,
        sizing: PanelSizingModule?
    ) {
        guard let sizing else { return }
        let visible = ScreenAnchor.visibleFrame(containing: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        let height = sizing.draggedHeight(dragDeltaY: mouse.y - startMouse.y, topY: panel.frame.maxY, screenMinY: visible.minY)
        setPanelHeight(height, panel: panel)
    }

    private func setPanelHeight(_ height: CGFloat, panel: NonActivatingPanel) {
        var frame = panel.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }
}
