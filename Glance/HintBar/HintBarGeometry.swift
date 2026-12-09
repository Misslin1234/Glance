import AppKit

enum HintBarGeometry {
    static let gap: CGFloat = 8
    static let mouseOffset: CGFloat = 16
    static let screenInset: CGFloat = 10

    static func sanitizedSelectionFrame(_ selection: CGRect?, screens: [CGRect]) -> CGRect? {
        guard let selection,
              !selection.isNull,
              !selection.isEmpty,
              !selection.isInfinite,
              selection.origin.x.isFinite,
              selection.origin.y.isFinite,
              selection.width.isFinite,
              selection.height.isFinite,
              selection.width > 0,
              selection.height > 0 else {
            return nil
        }
        guard !screens.isEmpty else { return selection }
        guard let matched = screens.first(where: { $0.intersects(selection) }) else { return nil }
        let clipped = selection.intersection(matched)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        return clipped
    }

    static func origin(selection: CGRect?, mouse: NSPoint, barSize: NSSize, visible: NSRect) -> NSPoint {
        let safe = ScreenAnchor.insetVisibleFrame(from: visible, inset: screenInset)
        let width = min(barSize.width, safe.width)
        let height = min(barSize.height, safe.height)

        let proposed: NSPoint
        if let selection, !selection.isNull, !selection.isEmpty {
            let centerX = selection.width >= width
                ? min(max(mouse.x, selection.minX + width / 2), selection.maxX - width / 2)
                : selection.midX
            let above = NSPoint(x: centerX - width / 2, y: selection.maxY + gap)
            let below = NSPoint(x: centerX - width / 2, y: selection.minY - height - gap)
            proposed = above.y + height <= safe.maxY ? above : below
        } else {
            proposed = NSPoint(x: mouse.x + mouseOffset, y: mouse.y + mouseOffset)
        }

        return NSPoint(
            x: min(max(proposed.x, safe.minX), max(safe.minX, safe.maxX - width)),
            y: min(max(proposed.y, safe.minY), max(safe.minY, safe.maxY - height))
        )
    }

    static func hotZone(bar: CGRect, selection: CGRect?, margin: CGFloat) -> CGRect {
        var zone = bar
        if let selection, !selection.isNull, !selection.isEmpty {
            zone = zone.union(selection)
        }
        return zone.insetBy(dx: -margin, dy: -margin)
    }
}
