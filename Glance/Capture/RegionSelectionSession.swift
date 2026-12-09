import CoreGraphics
import Foundation

struct RegionSelectionSession {
    static let defaultHintText = "点击选窗 / 拖动框选 · 空格移动 · D 锁定 · Esc 取消"

    struct DisplaySurface: Equatable {
        let display: CaptureDisplay
        let pixelSize: CGSize
        let windowCandidates: [CGRect]

        init(display: CaptureDisplay, pixelSize: CGSize? = nil, windowCandidates: [CGRect] = []) {
            self.display = display
            self.pixelSize = pixelSize ?? CGSize(
                width: display.frame.width * display.scale,
                height: display.frame.height * display.scale
            )
            self.windowCandidates = windowCandidates
        }
    }

    enum Input: Equatable {
        case hover(CGPoint)
        case mouseDown(CGPoint, displayID: CGDirectDisplayID? = nil)
        case mouseDragged(CGPoint, displayID: CGDirectDisplayID? = nil)
        case mouseUp(CGPoint, displayID: CGDirectDisplayID? = nil)
        case spaceChanged(Bool)
        case lock
        case cancel
    }

    enum Outcome: Equatable {
        case ongoing
        case cancelled
        case finished(RegionSelection)
    }

    struct OverlayPresentation: Equatable {
        static let idle = OverlayPresentation(
            highlightedRect: nil, magnifierRect: nil,
            magnifierSamplePixelRect: nil, hintText: "", showsHint: false
        )

        let highlightedRect: CGRect?
        let magnifierRect: CGRect?
        let magnifierSamplePixelRect: CGRect?
        let hintText: String
        let showsHint: Bool
    }

    struct LockedBorder: Equatable {
        static let closeButtonVisualSize: CGFloat = 20
        static let closeButtonHitSize: CGFloat = 24

        let displayFrame: CGRect
        private(set) var frame: CGRect
        private var dragAnchorInWindow: CGPoint?
        private(set) var isPressingCloseButton = false

        init?(rect: CGRect, in display: CaptureDisplay, minimumSelection: CGFloat = 6) {
            guard display.isUsable,
                  RegionClamp.isFinite(rect),
                  RegionClamp.isMeaningful(rect, minimum: minimumSelection) else { return nil }
            self.displayFrame = display.frame
            self.frame = RegionClamp.translatedSelection(rect, by: .zero, within: display.frame)
        }

        var closeButtonRect: CGRect { Self.closeButtonRect(for: frame.size) }
        var closeButtonHitRect: CGRect { Self.closeButtonHitRect(for: frame.size) }

        static func closeButtonRect(for boundsSize: CGSize) -> CGRect {
            let size = closeButtonVisualSize
            let inset = min(4, max(0, (min(boundsSize.width, boundsSize.height) - size) / 2))
            let x = boundsSize.width >= size ? boundsSize.width - size - inset : (boundsSize.width - size) / 2
            let y = boundsSize.height >= size ? boundsSize.height - size - inset : (boundsSize.height - size) / 2
            return CGRect(x: x, y: y, width: size, height: size)
        }

        static func closeButtonHitRect(for boundsSize: CGSize) -> CGRect {
            let pad = (closeButtonHitSize - closeButtonVisualSize) / 2
            return closeButtonRect(for: boundsSize).insetBy(dx: -pad, dy: -pad)
        }

        mutating func mouseDown(atLocalPoint localPoint: CGPoint, locationInWindow: CGPoint) {
            let hitsClose = closeButtonHitRect.contains(localPoint)
            isPressingCloseButton = hitsClose
            dragAnchorInWindow = hitsClose ? nil : locationInWindow
        }

        mutating func mouseDragged(toGlobalPoint currentGlobal: CGPoint, currentWindowFrame: CGRect? = nil) -> CGRect? {
            guard !isPressingCloseButton, let anchor = dragAnchorInWindow else { return nil }
            let base = currentWindowFrame ?? frame
            let delta = CGVector(dx: currentGlobal.x - anchor.x - base.minX, dy: currentGlobal.y - anchor.y - base.minY)
            let clamped = RegionClamp.translatedSelection(base, by: delta, within: displayFrame)
            frame = clamped
            return clamped != base ? clamped : nil
        }

        mutating func mouseUp(atLocalPoint localPoint: CGPoint) -> Bool {
            let shouldClose = isPressingCloseButton && closeButtonHitRect.contains(localPoint)
            isPressingCloseButton = false
            dragAnchorInWindow = nil
            return shouldClose
        }
    }

    private struct SpacePanState: Equatable {
        let mouseOrigin: CGPoint
        let initialRect: CGRect
        let anchorOrigin: CGPoint
        let activeOrigin: CGPoint
    }

    private struct HoverState {
        var displayID: CGDirectDisplayID
        var cursor: CGPoint
        var candidate: CGRect?
    }

    private struct DragState {
        let displayID: CGDirectDisplayID
        var start: CGPoint
        var current: CGPoint
        var lastMouse: CGPoint
        var cursor: CGPoint
        var candidate: CGRect?
        var isFreeform = false
        var isSpacePressed = false
        var pan: SpacePanState?
    }

    private enum Interaction {
        case idle
        case hovering(HoverState)
        case dragging(DragState)

        var ownerDisplayID: CGDirectDisplayID? {
            switch self {
            case .idle: nil
            case .hovering(let hover): hover.displayID
            case .dragging(let drag): drag.displayID
            }
        }

        var cursor: CGPoint? {
            switch self {
            case .idle: nil
            case .hovering(let hover): hover.cursor
            case .dragging(let drag): drag.cursor
            }
        }
    }

    let surfaces: [DisplaySurface]
    let minimumSelection: CGFloat
    private let magnifierSamplePointSize: CGSize
    private(set) var activeDisplayID: CGDirectDisplayID?
    private var interaction: Interaction = .idle

    var boundDisplayID: CGDirectDisplayID? {
        if case .dragging(let drag) = interaction { return drag.displayID }
        return nil
    }

    init(
        surfaces: [DisplaySurface],
        minimumSelection: CGFloat = 6,
        magnifierSamplePointSize: CGSize = CGSize(width: 28, height: 28)
    ) {
        self.surfaces = surfaces
        self.minimumSelection = minimumSelection
        self.magnifierSamplePointSize = magnifierSamplePointSize
        self.activeDisplayID = surfaces.first?.display.id
    }

    @MainActor
    init(screens: [FrozenScreen], minimumSelection: CGFloat = 6) {
        self.init(
            surfaces: screens.map {
                DisplaySurface(display: $0.display, pixelSize: $0.pixelSize, windowCandidates: $0.windowCandidates)
            },
            minimumSelection: minimumSelection
        )
    }

    var currentGlobalSelectionRect: CGRect? {
        guard let ownerID = interaction.ownerDisplayID else { return nil }
        return currentGlobalSelectionRect(for: ownerID)
    }

    mutating func handle(_ input: Input) -> Outcome {
        switch input {
        case .hover(let point):
            hover(atGlobalPoint: point)
            return .ongoing
        case .mouseDown(let point, let displayID):
            return beginSelection(atGlobalPoint: point, on: displayID)
        case .mouseDragged(let point, let displayID):
            updateSelection(toGlobalPoint: point, from: displayID)
            return .ongoing
        case .mouseUp(let point, let displayID):
            return completeSelection(atGlobalPoint: point, from: displayID)
        case .spaceChanged(let pressed):
            setSpacePressed(pressed)
            return .ongoing
        case .lock:
            return lockCurrentSelection()
        case .cancel:
            return cancel()
        }
    }

    mutating func hover(atGlobalPoint point: CGPoint) {
        guard boundDisplayID == nil else { return }
        guard let surface = surfaces.first(where: { CGRectContainsPoint($0.display.frame, point) }) else {
            interaction = .idle
            return
        }
        activeDisplayID = surface.display.id
        interaction = .hovering(HoverState(
            displayID: surface.display.id,
            cursor: point,
            candidate: surface.windowCandidates.first { CGRectContainsPoint($0, point) }
        ))
    }

    @discardableResult
    mutating func beginSelection(atGlobalPoint point: CGPoint, on displayID: CGDirectDisplayID? = nil) -> Outcome {
        if boundDisplayID != nil { return .ongoing }
        let target: DisplaySurface? = if let displayID {
            surface(for: displayID).flatMap { CGRectContainsPoint($0.display.frame, point) ? $0 : nil }
        } else {
            surfaces.first { CGRectContainsPoint($0.display.frame, point) }
        }
        guard let surface = target else {
            interaction = .idle
            return .cancelled
        }
        activeDisplayID = surface.display.id
        interaction = .dragging(DragState(
            displayID: surface.display.id,
            start: point,
            current: point,
            lastMouse: point,
            cursor: point,
            candidate: surface.windowCandidates.first { CGRectContainsPoint($0, point) }
        ))
        return .ongoing
    }

    mutating func updateSelection(toGlobalPoint point: CGPoint, from displayID: CGDirectDisplayID? = nil) {
        guard case .dragging(var drag) = interaction,
              displayID == nil || displayID == drag.displayID,
              let boundary = surface(for: drag.displayID)?.display.frame else { return }
        drag.lastMouse = point
        drag.cursor = Self.clampPoint(point, to: boundary)
        if drag.isSpacePressed, let pan = drag.pan {
            let delta = CGVector(dx: point.x - pan.mouseOrigin.x, dy: point.y - pan.mouseOrigin.y)
            let moved = RegionClamp.translatedSelection(pan.initialRect, by: delta, within: boundary)
            let dx = moved.minX - pan.initialRect.minX
            let dy = moved.minY - pan.initialRect.minY
            drag.start = CGPoint(x: pan.anchorOrigin.x + dx, y: pan.anchorOrigin.y + dy)
            drag.current = CGPoint(x: pan.activeOrigin.x + dx, y: pan.activeOrigin.y + dy)
        } else {
            drag.current = point
            if hypot(point.x - drag.start.x, point.y - drag.start.y) > minimumSelection {
                drag.isFreeform = true
                if drag.isSpacePressed, drag.pan == nil {
                    drag.pan = makeSpacePan(for: drag, within: boundary)
                }
            }
        }
        interaction = .dragging(drag)
    }

    mutating func setSpacePressed(_ pressed: Bool) {
        guard case .dragging(var drag) = interaction,
              drag.isSpacePressed != pressed,
              let boundary = surface(for: drag.displayID)?.display.frame else { return }
        drag.isSpacePressed = pressed
        drag.pan = pressed ? makeSpacePan(for: drag, within: boundary) : nil
        interaction = .dragging(drag)
    }

    mutating func completeSelection(atGlobalPoint end: CGPoint, from displayID: CGDirectDisplayID? = nil) -> Outcome {
        guard case .dragging(let drag) = interaction else { return .ongoing }
        if let displayID, displayID != drag.displayID { return .ongoing }
        if end != drag.lastMouse { updateSelection(toGlobalPoint: end, from: drag.displayID) }
        let selectedRect = currentGlobalSelectionRect(for: drag.displayID)
        interaction = .idle
        guard let selectedRect, RegionClamp.isMeaningful(selectedRect, minimum: minimumSelection) else {
            return .cancelled
        }
        return .finished(RegionSelection(displayID: drag.displayID, globalRect: selectedRect, action: .capture))
    }

    mutating func lockCurrentSelection() -> Outcome {
        guard let ownerID = interaction.ownerDisplayID,
              let selectedRect = currentGlobalSelectionRect(for: ownerID),
              RegionClamp.isMeaningful(selectedRect, minimum: minimumSelection) else {
            return .ongoing
        }
        interaction = .idle
        return .finished(RegionSelection(displayID: ownerID, globalRect: selectedRect, action: .lock))
    }

    mutating func cancel() -> Outcome {
        interaction = .idle
        return .cancelled
    }

    func overlayPresentation(for displayID: CGDirectDisplayID) -> OverlayPresentation {
        guard let surface = surface(for: displayID), interaction.ownerDisplayID == displayID else { return .idle }
        let displayFrame = surface.display.frame
        let localBounds = CGRect(origin: .zero, size: displayFrame.size)
        let highlightedRect = currentGlobalSelectionRect(for: displayID)?.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)

        var magnifierRect: CGRect?
        var magnifierSamplePixelRect: CGRect?
        if let cursor = interaction.cursor {
            let localCursor = CGPoint(x: cursor.x - displayFrame.minX, y: cursor.y - displayFrame.minY)
            magnifierRect = Self.magnifierFrame(for: localCursor, in: localBounds)
            magnifierSamplePixelRect = Self.magnifierSamplePixelRect(
                at: localCursor, in: localBounds, pixelSize: surface.pixelSize, samplePointSize: magnifierSamplePointSize
            )
        }

        let isFreeformDrag: Bool = if case .dragging(let drag) = interaction { drag.isFreeform } else { false }
        let hintText: String = if let rect = highlightedRect, rect.width > 0, rect.height > 0 {
            isFreeformDrag
                ? "\(Int(rect.width)) × \(Int(rect.height)) · 松开翻译 · 空格移动 · D 锁定 · Esc 取消"
                : "\(Int(rect.width)) × \(Int(rect.height)) · 点击选窗 / 拖动框选 · D 锁定 · Esc 取消"
        } else {
            Self.defaultHintText
        }

        return OverlayPresentation(
            highlightedRect: highlightedRect,
            magnifierRect: magnifierRect,
            magnifierSamplePixelRect: magnifierSamplePixelRect,
            hintText: hintText,
            showsHint: true
        )
    }

    private func surface(for displayID: CGDirectDisplayID) -> DisplaySurface? {
        surfaces.first { $0.display.id == displayID }
    }

    private func currentGlobalSelectionRect(for displayID: CGDirectDisplayID) -> CGRect? {
        guard let surface = surface(for: displayID) else { return nil }
        switch interaction {
        case .idle:
            return nil
        case .hovering(let hover) where hover.displayID == displayID:
            return hover.candidate
        case .dragging(let drag) where drag.displayID == displayID:
            return drag.isFreeform
                ? Self.selection(from: drag.start, to: drag.current, within: surface.display.frame)
                : drag.candidate
        default:
            return nil
        }
    }

    private func makeSpacePan(for drag: DragState, within boundary: CGRect) -> SpacePanState? {
        guard drag.isFreeform else { return nil }
        let rect = Self.selection(from: drag.start, to: drag.current, within: boundary)
        guard RegionClamp.isMeaningful(rect, minimum: minimumSelection) else { return nil }
        return SpacePanState(
            mouseOrigin: drag.lastMouse,
            initialRect: rect,
            anchorOrigin: drag.start,
            activeOrigin: Self.clampPoint(drag.current, to: boundary)
        )
    }

    private static func selection(from a: CGPoint, to b: CGPoint, within boundary: CGRect) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)).intersection(boundary)
    }

    private static func clampPoint(_ point: CGPoint, to boundary: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, boundary.minX), boundary.maxX), y: min(max(point.y, boundary.minY), boundary.maxY))
    }

    private static func magnifierFrame(
        for cursor: CGPoint,
        in boundary: CGRect,
        size: CGSize = CGSize(width: 112, height: 112),
        offset: CGFloat = 20,
        margin: CGFloat = 12
    ) -> CGRect {
        let clamped = clampPoint(cursor, to: boundary)
        let x = clamped.x + offset + size.width > boundary.maxX - margin
            ? clamped.x - offset - size.width : clamped.x + offset
        let y = clamped.y + offset + size.height > boundary.maxY - margin
            ? clamped.y - offset - size.height : clamped.y + offset
        let minX = boundary.minX + margin
        let minY = boundary.minY + margin
        return CGRect(
            x: min(max(x, minX), max(minX, boundary.maxX - margin - size.width)),
            y: min(max(y, minY), max(minY, boundary.maxY - margin - size.height)),
            width: size.width,
            height: size.height
        )
    }

    private static func magnifierSamplePixelRect(
        at cursor: CGPoint,
        in displayFrame: CGRect,
        pixelSize: CGSize,
        samplePointSize: CGSize
    ) -> CGRect? {
        guard RegionClamp.isFinite(displayFrame), displayFrame.width > 0, displayFrame.height > 0,
              pixelSize.width.isFinite, pixelSize.height.isFinite, pixelSize.width > 0, pixelSize.height > 0,
              samplePointSize.width.isFinite, samplePointSize.height.isFinite,
              samplePointSize.width > 0, samplePointSize.height > 0 else { return nil }
        let clamped = clampPoint(cursor, to: displayFrame)
        let width = min(samplePointSize.width, displayFrame.width)
        let height = min(samplePointSize.height, displayFrame.height)
        let sampleMinX = min(max(clamped.x - width / 2, displayFrame.minX), displayFrame.maxX - width)
        let sampleMinY = min(max(clamped.y - height / 2, displayFrame.minY), displayFrame.maxY - height)
        let scaleX = pixelSize.width / displayFrame.width
        let scaleY = pixelSize.height / displayFrame.height
        let rawPixels = CGRect(
            x: (sampleMinX - displayFrame.minX) * scaleX,
            y: (displayFrame.maxY - (sampleMinY + height)) * scaleY,
            width: width * scaleX,
            height: height * scaleY
        ).integral
        let clipped = rawPixels.intersection(CGRect(origin: .zero, size: pixelSize))
        return clipped.isNull || clipped.isEmpty ? nil : clipped
    }
}
