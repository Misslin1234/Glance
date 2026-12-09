import AppKit
import SwiftUI

struct OpticalTextEditor: NSViewRepresentable {
    static let defaultVerticalInset: CGFloat = 2

    @Binding var text: String
    let placeholder: String
    let fontSize: CGFloat
    var lineSpacing: CGFloat = 4
    var focusGeneration: Int = 0
    var selectAllGeneration: Int = 0
    var isSubmitEnabled: () -> Bool = { true }
    var accessibilityLabelText: String
    var onFocusChange: (Bool) -> Void = { _ in }
    var onSubmit: () -> Void
    var onEscape: (() -> Bool)? = nil
    var onHeightChange: ((CGFloat) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = OpticalComposerScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.clipsToBounds = true
        scrollView.contentView.drawsBackground = false
        scrollView.contentView.clipsToBounds = true

        let coordinator = context.coordinator
        let textView = OpticalComposerTextView.makeEditor(verticalInset: Self.defaultVerticalInset)
        textView.delegate = coordinator
        coordinator.textView = textView

        textView.onFocusStateChange = { [weak coordinator] in coordinator?.reportFocus($0) }
        textView.onCommandReturn = { [weak coordinator] in coordinator?.handleCommandReturn() }
        textView.onWindowAttached = { [weak coordinator] in coordinator?.applyPendingFocusIfNeeded() }
        scrollView.onLayoutWidthChange = { [weak coordinator] in coordinator?.reportMeasuredHeight(deferCallback: true) }

        sync(textView, coordinator: coordinator, reportHeight: false)
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = coordinator.textView else { return }
        sync(textView, coordinator: coordinator, reportHeight: true)
    }

    private func sync(_ textView: OpticalComposerTextView, coordinator: Coordinator, reportHeight: Bool) {
        if coordinator.appliedAccessibilityLabel != accessibilityLabelText {
            coordinator.appliedAccessibilityLabel = accessibilityLabelText
            textView.setAccessibilityLabel(accessibilityLabelText)
        }
        if textView.placeholderText != placeholder {
            textView.placeholderText = placeholder
        }

        let typographyChanged = coordinator.appliedFontSize != fontSize
            || coordinator.appliedLineSpacing != lineSpacing
        if typographyChanged {
            coordinator.appliedFontSize = fontSize
            coordinator.appliedLineSpacing = lineSpacing
            textView.applyTypography(fontSize: fontSize, lineSpacing: lineSpacing)
        }

        let textChanged = coordinator.syncTextFromModelIfNeeded(text)
        if reportHeight, typographyChanged || textChanged {
            coordinator.reportMeasuredHeight(deferCallback: true)
        }

        let needsFocus = focusGeneration != coordinator.lastFocusGeneration
        let needsSelectAll = selectAllGeneration != coordinator.lastSelectAllGeneration
        if needsFocus { coordinator.lastFocusGeneration = focusGeneration }
        if needsSelectAll { coordinator.lastSelectAllGeneration = selectAllGeneration }
        if needsFocus || needsSelectAll {
            coordinator.requestFocus(selectAll: needsSelectAll)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: OpticalTextEditor
        weak var textView: OpticalComposerTextView?
        var lastFocusGeneration = 0
        var lastSelectAllGeneration = 0
        var lastReportedHeight: CGFloat = 0
        var appliedFontSize: CGFloat?
        var appliedLineSpacing: CGFloat?
        var appliedAccessibilityLabel: String?
        var modifierFlagsOverride: (() -> NSEvent.ModifierFlags)?

        private var isSyncingFromModel = false
        private var isSyncingFromTextView = false
        private var lastReportedFocus: Bool?
        private var pendingFocus = false
        private var pendingSelectAll = false

        init(_ parent: OpticalTextEditor) {
            self.parent = parent
            self.lastSelectAllGeneration = parent.selectAllGeneration
        }

        @discardableResult
        func syncTextFromModelIfNeeded(_ newText: String) -> Bool {
            guard !isSyncingFromTextView,
                  let textView,
                  !textView.hasMarkedText(),
                  textView.string != newText
            else { return false }

            isSyncingFromModel = true
            textView.string = newText
            textView.undoManager?.removeAllActions()
            textView.applyTypography(fontSize: parent.fontSize, lineSpacing: parent.lineSpacing)
            textView.needsDisplay = true
            isSyncingFromModel = false
            return true
        }

        func handleCommandReturn() {
            guard parent.isSubmitEnabled() else { return }
            parent.onSubmit()
        }

        func reportFocus(_ focused: Bool) {
            guard lastReportedFocus != focused else { return }
            lastReportedFocus = focused
            parent.onFocusChange(focused)
        }

        func requestFocus(selectAll: Bool) {
            pendingFocus = true
            if selectAll {
                pendingSelectAll = true
            }
            applyPendingFocusIfNeeded()
        }

        func applyPendingFocusIfNeeded() {
            guard pendingFocus, let textView, let window = textView.window else { return }
            let shouldSelectAll = pendingSelectAll
            pendingFocus = false
            pendingSelectAll = false
            DispatchQueue.main.async { [weak textView, weak window] in
                guard let textView, let window, textView.window === window else { return }
                if window.firstResponder !== textView {
                    window.makeFirstResponder(textView)
                }
                if shouldSelectAll {
                    textView.selectAll(nil)
                }
            }
        }

        func reportMeasuredHeight(deferCallback: Bool) {
            guard let textView,
                  let onHeightChange = parent.onHeightChange,
                  let measured = textView.measuredHeight(fallbackFontSize: parent.fontSize)
            else { return }

            guard abs(measured - lastReportedHeight) > 0.5 else { return }
            lastReportedHeight = measured

            if deferCallback {
                DispatchQueue.main.async { [weak self] in
                    guard let self, abs(self.lastReportedHeight - measured) <= 0.5 else { return }
                    self.parent.onHeightChange?(measured)
                }
            } else {
                onHeightChange(measured)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isSyncingFromModel, let textView else { return }
            isSyncingFromTextView = true
            if parent.text != textView.string {
                parent.text = textView.string
            }
            isSyncingFromTextView = false
            textView.needsDisplay = true
            reportMeasuredHeight(deferCallback: false)
        }

        func textDidBeginEditing(_ notification: Notification) {
            reportFocus(true)
        }

        func textDidEndEditing(_ notification: Notification) {
            if textView?.window?.firstResponder !== textView {
                reportFocus(false)
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if textView.hasMarkedText() {
                    return false
                }
                return parent.onEscape?() ?? false
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if textView.hasMarkedText() {
                    return false
                }
                if activeModifierFlags(for: textView).contains(.shift) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                if parent.isSubmitEnabled() {
                    parent.onSubmit()
                }
                return true
            }
            return false
        }

        private func activeModifierFlags(for textView: NSTextView) -> NSEvent.ModifierFlags {
            if let modifierFlagsOverride {
                return modifierFlagsOverride()
            }
            if let composer = textView as? OpticalComposerTextView,
               let event = composer.activeKeyDownEvent {
                return event.modifierFlags
            }
            return NSApp.currentEvent?.modifierFlags ?? []
        }
    }
}

final class OpticalComposerTextView: NSTextView {
    var placeholderText: String = "" {
        didSet {
            if placeholderText != oldValue {
                needsDisplay = true
            }
        }
    }

    var placeholderAttributes: [NSAttributedString.Key: Any] = [:] {
        didSet { needsDisplay = true }
    }

    var onCommandReturn: (() -> Void)?
    var onFocusStateChange: ((Bool) -> Void)?
    var onWindowAttached: (() -> Void)?
    private(set) var activeKeyDownEvent: NSEvent?
    private var needsDeferredColorSyncAfterIME = false

    static func makeEditor(verticalInset: CGFloat = OpticalTextEditor.defaultVerticalInset) -> OpticalComposerTextView {
        // Explicit TextKit 1 stack keeps layoutManager.usedRect deterministic without runtime fallback.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)

        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let textView = OpticalComposerTextView(frame: .zero, textContainer: container)
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFindBar = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.clipsToBounds = true
        textView.textContainerInset = NSSize(width: 0, height: verticalInset)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.applyAppearanceColors()
        return textView
    }

    static func resolvedTextColor(for appearance: NSAppearance) -> NSColor {
        resolveColor(NSColor(DesignTokens.textPrimary), for: appearance)
    }

    static func resolvedInsertionPointColor(for appearance: NSAppearance) -> NSColor {
        resolveColor(NSColor(DesignTokens.Brand.accentInk), for: appearance)
    }

    static func resolvedPlaceholderColor(for appearance: NSAppearance) -> NSColor {
        resolveColor(NSColor(DesignTokens.textTertiary), for: appearance)
    }

    private static func resolveColor(_ color: NSColor, for appearance: NSAppearance) -> NSColor {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }

    static func topEdgeClipY(
        visibleMinY: CGFloat,
        textContainerOriginY: CGFloat,
        lineFragmentRect: NSRect,
        lineGlyphMaxY: CGFloat,
        sliverThreshold: CGFloat = 3
    ) -> CGFloat? {
        guard visibleMinY > textContainerOriginY else { return nil }
        let lineTopY = lineFragmentRect.minY + textContainerOriginY
        guard lineTopY < visibleMinY else { return nil }
        let clampedBottomY = min(lineGlyphMaxY + textContainerOriginY, lineFragmentRect.maxY + textContainerOriginY)
        let visibleSliver = clampedBottomY - visibleMinY
        guard visibleSliver > 0, visibleSliver <= sliverThreshold else { return nil }
        return min(ceil(clampedBottomY), lineFragmentRect.maxY + textContainerOriginY)
    }

    var shouldDrawPlaceholder: Bool {
        string.isEmpty && !hasMarkedText() && !placeholderText.isEmpty
    }

    var placeholderDrawingRect: NSRect {
        let origin = textContainerOrigin
        let width = max(0, bounds.width - origin.x - textContainerInset.width)
        let height = max(0, bounds.height - origin.y - textContainerInset.height)
        return NSRect(x: origin.x, y: origin.y, width: width, height: height)
    }

    func measuredHeight(fallbackFontSize: CGFloat) -> CGFloat? {
        guard let layoutManager, let textContainer, textContainer.containerSize.width > 1 else { return nil }
        let font = self.font ?? NSFont.systemFont(ofSize: fallbackFontSize)
        let singleLineHeight = layoutManager.defaultLineHeight(for: font)
        let contentHeight: CGFloat
        if string.isEmpty && !hasMarkedText() {
            contentHeight = singleLineHeight
        } else {
            layoutManager.ensureLayout(for: textContainer)
            contentHeight = max(layoutManager.usedRect(for: textContainer).height, singleLineHeight)
        }
        return ceil(contentHeight + textContainerInset.height * 2)
    }

    func applyAppearanceColors() {
        applyResolvedAttributes(font: nil, paragraphStyle: nil)
        needsDisplay = true
    }

    func applyTypography(fontSize: CGFloat, lineSpacing: CGFloat) {
        let font = NSFont.systemFont(ofSize: fontSize)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        self.font = font
        self.defaultParagraphStyle = paragraphStyle
        applyResolvedAttributes(font: font, paragraphStyle: paragraphStyle)
    }

    private func applyResolvedAttributes(font: NSFont?, paragraphStyle: NSParagraphStyle?) {
        let appearance = effectiveAppearance
        let textInk = Self.resolvedTextColor(for: appearance)
        let placeholderInk = Self.resolvedPlaceholderColor(for: appearance)

        textColor = textInk
        insertionPointColor = Self.resolvedInsertionPointColor(for: appearance)

        var storageAttributes: [NSAttributedString.Key: Any] = [.foregroundColor: textInk]
        if let font { storageAttributes[.font] = font }
        if let paragraphStyle { storageAttributes[.paragraphStyle] = paragraphStyle }

        if font != nil {
            typingAttributes = storageAttributes
            placeholderAttributes = storageAttributes.merging([.foregroundColor: placeholderInk]) { _, new in new }
        } else {
            typingAttributes[.foregroundColor] = textInk
            placeholderAttributes[.foregroundColor] = placeholderInk
        }

        if let storage = textStorage, storage.length > 0 {
            if hasMarkedText() {
                needsDeferredColorSyncAfterIME = true
                let marked = markedRange()
                if marked.location != NSNotFound {
                    storage.beginEditing()
                    if marked.location > 0 {
                        storage.addAttributes(storageAttributes, range: NSRange(location: 0, length: marked.location))
                    }
                    let tailStart = marked.location + marked.length
                    if tailStart < storage.length {
                        storage.addAttributes(storageAttributes, range: NSRange(location: tailStart, length: storage.length - tailStart))
                    }
                    storage.endEditing()
                }
            } else {
                needsDeferredColorSyncAfterIME = false
                storage.beginEditing()
                storage.addAttributes(storageAttributes, range: NSRange(location: 0, length: storage.length))
                storage.endEditing()
            }
        } else if !hasMarkedText() {
            needsDeferredColorSyncAfterIME = false
        }
    }

    private func scrolledTopEdgeClipY() -> CGFloat? {
        guard let layoutManager, let textContainer, layoutManager.numberOfGlyphs > 0 else { return nil }
        let origin = textContainerOrigin
        let visibleMinY = visibleRect.minY
        guard visibleMinY > origin.y else { return nil }

        let probePoint = NSPoint(x: 0, y: max(0, visibleMinY - origin.y))
        let glyphIndex = layoutManager.glyphIndex(
            for: probePoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: nil
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }

        var lineGlyphRange = NSRange()
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineGlyphRange)
        let glyphBounds = layoutManager.boundingRect(forGlyphRange: lineGlyphRange, in: textContainer)
        return Self.topEdgeClipY(
            visibleMinY: visibleMinY,
            textContainerOriginY: origin.y,
            lineFragmentRect: lineRect,
            lineGlyphMaxY: glyphBounds.maxY
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        if let clipY = scrolledTopEdgeClipY() {
            let clipBounds = NSRect(
                x: bounds.minX,
                y: clipY,
                width: bounds.width,
                height: max(0, bounds.maxY - clipY)
            )
            let clippedDirty = dirtyRect.intersection(clipBounds)
            if !clippedDirty.isEmpty {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath.clip(clipBounds)
                super.draw(clippedDirty)
                NSGraphicsContext.restoreGraphicsState()
            }
        } else {
            super.draw(dirtyRect)
        }

        guard shouldDrawPlaceholder else { return }
        let rect = placeholderDrawingRect
        guard rect.width > 0, rect.height > 0 else { return }
        var resolvedAttributes = placeholderAttributes
        resolvedAttributes[.foregroundColor] = Self.resolvedPlaceholderColor(for: effectiveAppearance)
        NSAttributedString(string: placeholderText, attributes: resolvedAttributes).draw(in: rect)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    override func keyDown(with event: NSEvent) {
        let previous = activeKeyDownEvent
        activeKeyDownEvent = event
        defer { activeKeyDownEvent = previous }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let window, window.firstResponder !== self {
            return super.performKeyEquivalent(with: event)
        }
        let relevantModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .keyDown,
           (event.keyCode == 36 || event.keyCode == 76),
           relevantModifiers == .command,
           !hasMarkedText() {
            onCommandReturn?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        if needsDeferredColorSyncAfterIME, !hasMarkedText() {
            needsDeferredColorSyncAfterIME = false
            applyAppearanceColors()
            return
        }
        needsDisplay = true
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        if needsDeferredColorSyncAfterIME, !hasMarkedText() {
            needsDeferredColorSyncAfterIME = false
            applyAppearanceColors()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            onFocusStateChange?(true)
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFocusStateChange?(false)
        }
        return resigned
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            applyAppearanceColors()
            onWindowAttached?()
        }
    }
}

private final class OpticalComposerScrollView: NSScrollView {
    var onLayoutWidthChange: (() -> Void)?
    private var lastContentWidth: CGFloat = 0

    override func layout() {
        super.layout()
        let contentSize = self.contentSize
        if let textView = documentView as? OpticalComposerTextView {
            if textView.minSize.height != contentSize.height {
                textView.minSize = NSSize(width: 0, height: contentSize.height)
            }
            if contentSize.width > 1, abs(textView.frame.width - contentSize.width) > 0.5 {
                textView.setFrameSize(
                    NSSize(width: contentSize.width, height: max(textView.frame.height, contentSize.height))
                )
            }
        }
        if contentSize.width > 1, abs(contentSize.width - lastContentWidth) > 0.5 {
            lastContentWidth = contentSize.width
            onLayoutWidthChange?()
        }
    }
}
