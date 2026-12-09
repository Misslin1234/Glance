import AppKit

enum ScreenAnchor {
    static let screenInset: CGFloat = 12

    static func visibleFrame(containing anchor: NSPoint) -> NSRect {
        let screen = NSScreen.screens.first { NSMouseInRect(anchor, $0.frame, false) } ?? .main
        return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    static func insetVisibleFrame(from visible: NSRect, inset: CGFloat = screenInset) -> NSRect {
        let safeInset = max(0, inset)
        let dx = visible.width > safeInset * 2 ? safeInset : 0
        let dy = visible.height > safeInset * 2 ? safeInset : 0
        return visible.insetBy(dx: dx, dy: dy)
    }
}

enum PanelSizePreset: CaseIterable, Equatable, Sendable {
    case compact
    case standard
    case spacious
}

enum PanelSizing {
    static let initialWidth: CGFloat = 468
    static let spaciousWidth: CGFloat = 680
    static let bilingualSplitThreshold: CGFloat = 640
    static let compactActionBarThreshold: CGFloat = 400
    static let minWidth: CGFloat = 360
    static let maxWidth: CGFloat = 780
    static let sideResizeBandWidth: CGFloat = 6
    static let cornerResizeBandSize: CGFloat = 16
    static let proseMaxWidth: CGFloat = 620
    static let minHeight: CGFloat = 136
    static let compactOriginalMinHeight: CGFloat = 180
    static let initialHeight: CGFloat = 360
    static let regularLayoutHeight: CGFloat = 420
    static let minTranslationHeight: CGFloat = 28
    static let regularSpacing: CGFloat = 12
    static let regularVerticalPadding: CGFloat = 16
    static let defaultMaxHeight: CGFloat = 560
    static let bottomResizeBandHeight: CGFloat = 14

    static func resizedWidth(_ proposed: CGFloat, frame: CGRect, visible: CGRect) -> CGFloat {
        let minimum = min(minWidth, visible.width)
        let maximum = max(minimum, min(maxWidth, visible.width, visible.maxX - frame.minX))
        return min(max(proposed, minimum), maximum)
    }

    static func resizedFrame(toWidth width: CGFloat, frame: CGRect, visible: CGRect) -> CGRect {
        var result = frame
        result.size.width = resizedWidth(width, frame: frame, visible: visible)
        result.origin.x = max(visible.minX, min(frame.minX, visible.maxX - result.width))
        return result
    }

    static func presetFrame(width: CGFloat, height: CGFloat, frame: CGRect, visible: CGRect) -> CGRect {
        let safe = ScreenAnchor.insetVisibleFrame(from: visible)
        let minimumWidth = min(minWidth, safe.width)
        let maximumWidth = max(minimumWidth, min(maxWidth, safe.width))
        let resolvedWidth = min(max(width, minimumWidth), maximumWidth)

        let minimumHeight = min(minHeight, safe.height)
        let maximumHeight = max(minimumHeight, safe.height)
        let resolvedHeight = min(max(height, minimumHeight), maximumHeight)

        let originX = min(
            max(frame.minX, safe.minX),
            max(safe.minX, safe.maxX - resolvedWidth)
        )
        let originY = min(
            max(frame.maxY - resolvedHeight, safe.minY),
            max(safe.minY, safe.maxY - resolvedHeight)
        )
        return CGRect(x: originX, y: originY, width: resolvedWidth, height: resolvedHeight)
    }

    static func estimatedInitialHeight(for entry: PanelEntry) -> CGFloat {
        switch entry {
        case .image:
            return 200
        case .text(let captured, let action):
            if action == .explain { return initialHeight }
            let count = captured.text.count
            if count <= 80 { return 168 }
            if count <= 240 { return 264 }
            return initialHeight
        }
    }
}

enum TranslationPanelGeometry {
    static let selectionGap: CGFloat = 10
    static let mouseOffset: CGFloat = 16

    enum Placement: Equatable {
        case selection(CGRect?)
        case pinned(CGRect)

        fileprivate var validRect: CGRect? {
            let candidate: CGRect? = switch self {
            case .selection(let rect): rect
            case .pinned(let rect): rect
            }
            guard let candidate, !candidate.isNull, !candidate.isEmpty else { return nil }
            return candidate
        }
    }

    static func origin(
        placement: Placement,
        mouse: NSPoint,
        panelSize: NSSize
    ) -> NSPoint {
        let anchor = placement.validRect.map { NSPoint(x: $0.midX, y: $0.midY) } ?? mouse
        return origin(
            placement: placement,
            mouse: mouse,
            panelSize: panelSize,
            visible: ScreenAnchor.visibleFrame(containing: anchor)
        )
    }

    static func origin(
        placement: Placement,
        mouse: NSPoint,
        panelSize: NSSize,
        visible: NSRect
    ) -> NSPoint {
        let safe = ScreenAnchor.insetVisibleFrame(from: visible)
        let width = min(panelSize.width, safe.width)
        let height = min(panelSize.height, safe.height)
        let clampX = { (x: CGFloat) in
            min(max(x, safe.minX), max(safe.minX, safe.maxX - width))
        }
        let proposed: NSPoint

        switch (placement, placement.validRect) {
        case (.pinned, .some(let rect)):
            let anchor = NSPoint(x: rect.minX, y: rect.maxY - height)
            if rect.intersects(visible) {
                let visibleWidth = min(panelSize.width, visible.width)
                let visibleHeight = min(panelSize.height, visible.height)
                let clampedX = min(max(anchor.x, visible.minX), max(visible.minX, visible.maxX - visibleWidth))
                let clampedY = min(
                    max(rect.maxY - visibleHeight, visible.minY),
                    max(visible.minY, visible.maxY - visibleHeight)
                )
                return NSPoint(x: clampedX, y: clampedY)
            }
            proposed = anchor
        case (.selection, .some(let rect)):
            let below = NSPoint(x: rect.minX, y: rect.minY - height - selectionGap)
            let above = NSPoint(x: rect.minX, y: rect.maxY + selectionGap)
            proposed = below.y >= safe.minY ? below : above
        case (_, .none):
            proposed = NSPoint(x: mouse.x + mouseOffset, y: mouse.y - height - mouseOffset)
        }

        return NSPoint(
            x: clampX(proposed.x),
            y: min(max(proposed.y, safe.minY), max(safe.minY, safe.maxY - height))
        )
    }

    static func origin(selection: CGRect?, mouse: NSPoint, panelSize: NSSize, visible: NSRect) -> NSPoint {
        origin(placement: .selection(selection), mouse: mouse, panelSize: panelSize, visible: visible)
    }
}
