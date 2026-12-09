import AppKit
import Carbon.HIToolbox
import CoreGraphics

private enum RegionOverlayColors {
    static let darkStroke = NSColor(srgbRed: 0x16 / 255.0, green: 0x18 / 255.0, blue: 0x1D / 255.0, alpha: 0.92)
    static let skyStroke = NSColor(srgbRed: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0, alpha: 0.96)
    static let hintFill = NSColor(srgbRed: 0x16 / 255.0, green: 0x18 / 255.0, blue: 0x1D / 255.0, alpha: 0.94)

    static func stroke(_ path: NSBezierPath, color: NSColor, width: CGFloat, dash: [CGFloat]? = nil) {
        color.setStroke()
        path.lineWidth = width
        if let dash { path.setLineDash(dash, count: dash.count, phase: 0) }
        path.stroke()
    }
}

final class RegionOverlayPanel: NSPanel {
    private let acceptsKey: Bool

    override var canBecomeKey: Bool { acceptsKey }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    init(
        contentRect: NSRect,
        level: NSWindow.Level,
        canBecomeKey: Bool,
        acceptsMouseMoved: Bool = false,
        contentView: NSView
    ) {
        self.acceptsKey = canBecomeKey
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = acceptsMouseMoved
        self.contentView = contentView
        setFrame(contentRect, display: false)
    }
}

final class RegionLockBorderView: NSView {
    var onMove: ((CGRect) -> Void)?
    var onClose: (() -> Void)?
    private var border: RegionSelectionSession.LockedBorder

    init(border: RegionSelectionSession.LockedBorder) {
        self.border = border
        super.init(frame: NSRect(origin: .zero, size: border.frame.size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var closeButtonRect: NSRect { RegionSelectionSession.LockedBorder.closeButtonRect(for: bounds.size) }

    func teardown() {
        onMove = nil
        onClose = nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        RegionOverlayColors.stroke(NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1)), color: RegionOverlayColors.darkStroke, width: 2)
        RegionOverlayColors.stroke(NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2)), color: RegionOverlayColors.skyStroke, width: 1, dash: [5, 3])

        let buttonRect = closeButtonRect
        RegionOverlayColors.darkStroke.setFill()
        NSBezierPath(ovalIn: buttonRect).fill()
        RegionOverlayColors.stroke(NSBezierPath(ovalIn: buttonRect.insetBy(dx: 0.5, dy: 0.5)), color: NSColor.white.withAlphaComponent(0.95), width: 1)

        let inset = max(4.5, buttonRect.width * 0.28)
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: buttonRect.minX + inset, y: buttonRect.minY + inset))
        cross.line(to: NSPoint(x: buttonRect.maxX - inset, y: buttonRect.maxY - inset))
        cross.move(to: NSPoint(x: buttonRect.minX + inset, y: buttonRect.maxY - inset))
        cross.line(to: NSPoint(x: buttonRect.maxX - inset, y: buttonRect.minY + inset))
        cross.lineCapStyle = .round
        RegionOverlayColors.stroke(cross, color: NSColor.white.withAlphaComponent(0.95), width: 1.5)
    }

    override func mouseDown(with event: NSEvent) {
        border.mouseDown(atLocalPoint: convert(event.locationInWindow, from: nil), locationInWindow: event.locationInWindow)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window,
              let moved = border.mouseDragged(
                  toGlobalPoint: window.convertPoint(toScreen: event.locationInWindow),
                  currentWindowFrame: window.frame
              ) else { return }
        window.setFrame(moved, display: true)
        onMove?(moved)
    }

    override func mouseUp(with event: NSEvent) {
        if border.mouseUp(atLocalPoint: convert(event.locationInWindow, from: nil)) { onClose?() }
    }
}

final class RegionSelectOverlayView: NSView {
    var onEvent: ((RegionSelectionSession.Input) -> Void)?
    private let display: CaptureDisplay?
    private var presentation: RegionSelectionSession.OverlayPresentation = .idle
    private var interactionEnabled = true
    private var frozenImage: CGImage?
    private let chromeView: OverlayChromeView

    init(frame frameRect: NSRect, display: CaptureDisplay? = nil, frozenImage: CGImage? = nil) {
        self.display = display
        self.frozenImage = frozenImage
        self.chromeView = OverlayChromeView(frame: NSRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.contents = frozenImage
        chromeView.autoresizingMask = [.width, .height]
        chromeView.frozenImage = frozenImage
        addSubview(chromeView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.contentsGravity = .resize
        layer?.contents = frozenImage
    }

    var highlightedRect: NSRect? { presentation.highlightedRect }
    var magnifierRect: NSRect? { frozenImage != nil ? presentation.magnifierRect : nil }
    var currentHintText: String { presentation.hintText }
    var showsHint: Bool { presentation.showsHint }

    func apply(_ next: RegionSelectionSession.OverlayPresentation) {
        guard interactionEnabled, presentation != next else { return }
        presentation = next
        chromeView.presentation = next
        chromeView.needsDisplay = true
    }

    func releaseImage() {
        frozenImage = nil
        presentation = .idle
        interactionEnabled = false
        onEvent = nil
        discardCursorRects()
        layer?.contents = nil
        chromeView.frozenImage = nil
        chromeView.presentation = .idle
        chromeView.needsDisplay = true
        chromeView.displayIfNeeded()
        chromeView.layer?.contents = nil
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func keyInput(for event: NSEvent) -> RegionSelectionSession.Input? {
        if event.type == .rightMouseDown { return .cancel }
        let hasCommandModifiers = !event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        if event.type == .keyDown {
            if event.keyCode == UInt16(kVK_Escape) { return .cancel }
            if !hasCommandModifiers, event.keyCode == UInt16(kVK_ANSI_D) { return .lock }
            if !hasCommandModifiers, event.keyCode == UInt16(kVK_Space) { return .spaceChanged(true) }
        } else if event.type == .keyUp, event.keyCode == UInt16(kVK_Space) {
            return .spaceChanged(false)
        }
        return nil
    }

    static func hintFrame(boxSize: CGSize, selection: CGRect?, magnifier: CGRect?, in screen: CGRect) -> CGRect {
        let margin: CGFloat = 10
        let gap: CGFloat = 10
        let width = min(boxSize.width, max(40, screen.width - margin * 2))
        let height = min(boxSize.height, max(24, screen.height - margin * 2))

        func clampedX(_ centerX: CGFloat) -> CGFloat {
            let minX = screen.minX + margin
            return min(max(centerX - width / 2, minX), max(minX, screen.maxX - margin - width))
        }
        func clampedY(_ y: CGFloat) -> CGFloat {
            let minY = screen.minY + margin
            return min(max(y, minY), max(minY, screen.maxY - margin - height))
        }
        func hitsMagnifier(_ rect: CGRect) -> Bool {
            magnifier.map { rect.intersects($0.insetBy(dx: -6, dy: -6)) } ?? false
        }
        func shifted(_ rect: CGRect) -> CGRect {
            guard let magnifier, hitsMagnifier(rect) else { return rect }
            let left = CGRect(x: magnifier.minX - gap - width, y: rect.minY, width: width, height: height)
            if left.minX >= screen.minX + margin, !hitsMagnifier(left) { return left }
            let right = CGRect(x: magnifier.maxX + gap, y: rect.minY, width: width, height: height)
            if right.maxX <= screen.maxX - margin, !hitsMagnifier(right) { return right }
            return rect
        }

        guard let selection else {
            let cx = clampedX(screen.midX)
            let top = CGRect(x: cx, y: clampedY(screen.maxY - 64 - height), width: width, height: height)
            let bottom = CGRect(x: cx, y: clampedY(screen.minY + 32), width: width, height: height)
            return [top, bottom].first { !hitsMagnifier($0) } ?? shifted(top)
        }

        let cx = clampedX(selection.midX)
        let below = CGRect(x: cx, y: selection.minY - gap - height, width: width, height: height)
        let above = CGRect(x: cx, y: selection.maxY + gap, width: width, height: height)
        let belowFits = below.minY >= screen.minY + margin
        let aboveFits = above.maxY <= screen.maxY - margin
        let outside = [(belowFits, below), (aboveFits, above)].compactMap { $0 ? $1 : nil }
        if let clear = (outside + outside.map(shifted)).first(where: { !hitsMagnifier($0) }) { return clear }
        if aboveFits { return above }
        if belowFits { return below }
        let insideBottom = CGRect(x: cx, y: clampedY(selection.minY + margin), width: width, height: height)
        if !hitsMagnifier(insideBottom) { return insideBottom }
        return shifted(CGRect(x: cx, y: clampedY(selection.maxY - margin - height), width: width, height: height))
    }

    private func emitPoint(_ event: NSEvent, _ make: (CGPoint, CGDirectDisplayID?) -> RegionSelectionSession.Input) {
        guard interactionEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        let origin = display?.frame.origin ?? .zero
        onEvent?(make(CGPoint(x: local.x + origin.x, y: local.y + origin.y), display?.id))
    }

    override func mouseMoved(with event: NSEvent) { emitPoint(event) { pt, _ in .hover(pt) } }
    override func mouseDown(with event: NSEvent) { emitPoint(event) { .mouseDown($0, displayID: $1) } }
    override func mouseDragged(with event: NSEvent) { emitPoint(event) { .mouseDragged($0, displayID: $1) } }
    override func mouseUp(with event: NSEvent) { emitPoint(event) { .mouseUp($0, displayID: $1) } }

    override func keyDown(with event: NSEvent) {
        if let input = Self.keyInput(for: event) { onEvent?(input); return }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if let input = Self.keyInput(for: event) { onEvent?(input); return }
        super.keyUp(with: event)
    }

    override func rightMouseDown(with event: NSEvent) { onEvent?(.cancel) }

    override func resetCursorRects() {
        guard interactionEnabled else { return }
        addCursorRect(bounds, cursor: .crosshair)
    }

    fileprivate static func dimmingBands(around selection: NSRect, in bounds: NSRect) -> [NSRect] {
        [
            NSRect(x: bounds.minX, y: selection.maxY, width: bounds.width, height: bounds.maxY - selection.maxY),
            NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: selection.minY - bounds.minY),
            NSRect(x: bounds.minX, y: selection.minY, width: selection.minX - bounds.minX, height: selection.height),
            NSRect(x: selection.maxX, y: selection.minY, width: bounds.maxX - selection.maxX, height: selection.height),
        ]
    }
}

private final class OverlayChromeView: NSView {
    var frozenImage: CGImage?
    var presentation: RegionSelectionSession.OverlayPresentation = .idle

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let frozenImage else {
            NSGraphicsContext.current?.cgContext.clear(bounds)
            return
        }
        NSColor.black.withAlphaComponent(0.28).setFill()
        let selection = presentation.highlightedRect.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
        if let selection {
            for band in RegionSelectOverlayView.dimmingBands(around: selection, in: bounds) { band.fill() }
            RegionOverlayColors.stroke(NSBezierPath(rect: selection.insetBy(dx: -1.5, dy: -1.5)), color: RegionOverlayColors.darkStroke, width: 2)
            RegionOverlayColors.stroke(NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5)), color: RegionOverlayColors.skyStroke, width: 1)
        } else {
            bounds.fill()
        }
        let magnifier = presentation.magnifierRect
        if presentation.showsHint && !presentation.hintText.isEmpty {
            drawHint(presentation.hintText, selection: selection, magnifier: magnifier, in: bounds)
        }
        drawMagnifierIfNeeded(from: frozenImage, frame: magnifier)
    }

    private func drawMagnifierIfNeeded(from frozenImage: CGImage, frame: NSRect?) {
        guard let frame,
              let samplePixelRect = presentation.magnifierSamplePixelRect,
              let cropped = frozenImage.cropping(to: samplePixelRect),
              let cgContext = NSGraphicsContext.current?.cgContext else { return }
        cgContext.saveGState()
        NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8).addClip()
        cgContext.interpolationQuality = .none
        cgContext.draw(cropped, in: frame)
        cgContext.restoreGState()

        RegionOverlayColors.stroke(NSBezierPath(roundedRect: frame.insetBy(dx: -1, dy: -1), xRadius: 9, yRadius: 9), color: RegionOverlayColors.darkStroke, width: 2)
        RegionOverlayColors.stroke(NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8), color: NSColor.white.withAlphaComponent(0.95), width: 1)

        let ticks = NSBezierPath()
        let len: CGFloat = 10
        for (a, b) in [
            (NSPoint(x: frame.minX + 2, y: frame.midY), NSPoint(x: frame.minX + 2 + len, y: frame.midY)),
            (NSPoint(x: frame.maxX - 2 - len, y: frame.midY), NSPoint(x: frame.maxX - 2, y: frame.midY)),
            (NSPoint(x: frame.midX, y: frame.minY + 2), NSPoint(x: frame.midX, y: frame.minY + 2 + len)),
            (NSPoint(x: frame.midX, y: frame.maxY - 2 - len), NSPoint(x: frame.midX, y: frame.maxY - 2)),
        ] {
            ticks.move(to: a)
            ticks.line(to: b)
        }
        RegionOverlayColors.stroke(ticks, color: RegionOverlayColors.darkStroke, width: 2.5)
        RegionOverlayColors.stroke(ticks, color: RegionOverlayColors.skyStroke, width: 1)
    }

    private func drawHint(_ message: String, selection: NSRect?, magnifier: NSRect?, in screen: NSRect) {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        paragraphStyle.lineBreakMode = .byWordWrapping
        let text = NSAttributedString(string: message, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: DesignTokens.Typography.bodyMeta, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraphStyle,
        ])
        let padX: CGFloat = 12
        let padY: CGFloat = 7
        let maxTextWidth = max(40, screen.width - 20 - padX * 2)
        let measured = text.boundingRect(
            with: NSSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let box = RegionSelectOverlayView.hintFrame(
            boxSize: CGSize(width: ceil(min(measured.width, maxTextWidth)) + padX * 2, height: ceil(measured.height) + padY * 2),
            selection: selection,
            magnifier: magnifier,
            in: screen
        )
        let radius = DesignTokens.Panel.cardRadius
        RegionOverlayColors.hintFill.setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        NSColor.white.withAlphaComponent(0.16).setStroke()
        let border = NSBezierPath(roundedRect: box.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        border.lineWidth = DesignTokens.Chrome.borderWidth
        border.stroke()
        text.draw(with: box.insetBy(dx: padX, dy: padY), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}
