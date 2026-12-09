import AppKit
import Observation

enum PanelSizeMode: Equatable {
    case auto
    case dragging
    case manual
}

@MainActor
@Observable
final class PanelSizingModule {
    private static let realDragThreshold: CGFloat = 1

    var onInvalidate: (() -> Void)?
    private(set) var mode: PanelSizeMode = .auto
    private(set) var topChromeHeight: CGFloat?
    private(set) var bottomChromeHeight: CGFloat?
    private(set) var translationContentHeight: CGFloat?
    private(set) var resultHeaderHeight: CGFloat = 0
    private(set) var hasRecordedResultHeader = false
    private var dragStartHeight: CGFloat?
    private var dragAdjusted = false
    private var dragStartedFromManual = false

    func recordTopChrome(_ height: CGFloat) {
        topChromeHeight = height
        onInvalidate?()
    }

    func recordBottomChrome(_ height: CGFloat) {
        bottomChromeHeight = height
        onInvalidate?()
    }

    func recordResultHeader(_ height: CGFloat) {
        resultHeaderHeight = height
        hasRecordedResultHeader = true
        onInvalidate?()
    }

    func recordTranslationContent(_ height: CGFloat) {
        let previous = translationContentHeight
        translationContentHeight = height
        if mode == .auto, hasRecordedResultHeader,
           let previous, let top = topChromeHeight, let bottom = bottomChromeHeight {
            let capThreshold = PanelSizing.defaultMaxHeight - chromeHeight(top: top, bottom: bottom)
            if previous >= capThreshold, height >= capThreshold { return }
        }
        onInvalidate?()
    }

    var minimumFitHeight: CGFloat? {
        guard let top = topChromeHeight, let bottom = bottomChromeHeight else { return nil }
        return max(PanelSizing.minHeight, chromeHeight(top: top, bottom: bottom) + PanelSizing.minTranslationHeight)
    }

    func targetFrame(current frame: CGRect, visibleMinY: CGFloat) -> CGRect? {
        let cap = min(PanelSizing.defaultMaxHeight, max(PanelSizing.minHeight, frame.maxY - visibleMinY))
        guard mode == .auto,
              let height = clampedAutoHeight(cap: cap),
              abs(height - frame.height) > 0.5 else { return nil }
        var target = frame
        target.origin.y = frame.maxY - height
        target.size.height = height
        return target
    }

    private func clampedAutoHeight(cap: CGFloat) -> CGFloat? {
        guard let content = translationContentHeight,
              let top = topChromeHeight,
              let bottom = bottomChromeHeight else { return nil }
        let chrome = chromeHeight(top: top, bottom: bottom)
        let minimum = max(PanelSizing.minHeight, chrome + PanelSizing.minTranslationHeight)
        return min(max(content + chrome, minimum), cap)
    }

    private func chromeHeight(top: CGFloat, bottom: CGFloat) -> CGFloat {
        top + bottom
            + resultHeaderHeight
            + (top > 0 ? PanelSizing.regularSpacing : 0)
            + PanelSizing.regularSpacing
            + 2 * PanelSizing.regularVerticalPadding
    }

    func beginBottomDrag(startHeight: CGFloat) {
        dragStartedFromManual = mode == .manual
        mode = .dragging
        dragStartHeight = startHeight
        dragAdjusted = false
    }

    func draggedHeight(dragDeltaY: CGFloat, topY: CGFloat, screenMinY: CGFloat) -> CGFloat {
        guard let startHeight = dragStartHeight else { return PanelSizing.minHeight }
        let height = clampedHeight(startHeight - dragDeltaY, topY: topY, screenMinY: screenMinY)
        if abs(height - startHeight) > Self.realDragThreshold { dragAdjusted = true }
        return height
    }

    @discardableResult
    func endBottomDrag(finalHeight: CGFloat) -> Bool {
        let startHeight = dragStartHeight ?? finalHeight
        dragStartHeight = nil
        dragAdjusted = false
        dragStartedFromManual = false
        if abs(finalHeight - startHeight) > Self.realDragThreshold {
            mode = .manual
            return false
        }
        mode = .auto
        return true
    }

    func applyManualHeight(_ height: CGFloat, topY: CGFloat, screenMinY: CGFloat) -> CGFloat {
        mode = .manual
        return clampedHeight(height, topY: topY, screenMinY: screenMinY)
    }

    func applyPreset(_ preset: PanelSizePreset, current frame: CGRect, visible: CGRect) -> CGRect {
        dragStartHeight = nil
        dragAdjusted = false
        dragStartedFromManual = false
        switch preset {
        case .compact:
            mode = .manual
            return PanelSizing.presetFrame(
                width: PanelSizing.minWidth, height: PanelSizing.minHeight, frame: frame, visible: visible
            )
        case .spacious:
            mode = .manual
            return PanelSizing.presetFrame(
                width: PanelSizing.spaciousWidth, height: PanelSizing.defaultMaxHeight, frame: frame, visible: visible
            )
        case .standard:
            mode = .auto
            let height = clampedAutoHeight(cap: PanelSizing.defaultMaxHeight) ?? PanelSizing.initialHeight
            let result = PanelSizing.presetFrame(
                width: PanelSizing.initialWidth, height: height, frame: frame, visible: visible
            )
            onInvalidate?()
            return result
        }
    }

    private func clampedHeight(_ height: CGFloat, topY: CGFloat, screenMinY: CGFloat) -> CGFloat {
        min(max(height, PanelSizing.minHeight), max(PanelSizing.minHeight, topY - screenMinY))
    }

    var compactsLayout: Bool {
        mode == .manual || (mode == .dragging && (dragStartedFromManual || dragAdjusted))
    }

    func contentLayout(at height: CGFloat, textSize: ReadingTextSize = .standard) -> PanelContentLayout {
        PanelContentLayout(height: height, isCompacted: compactsLayout, textSize: textSize)
    }
}

struct PanelContentLayout {
    let verticalPadding: CGFloat
    let spacing: CGFloat
    let originalFontSize: CGFloat
    let translationFontSize: CGFloat
    let chromeFontSize: CGFloat
    let fontScale: CGFloat
    let translationLineSpacing: CGFloat
    let originalLineSpacing: CGFloat
    let minTranslationHeight: CGFloat
    let originalLineLimit: Int
    let showsStackedOriginal: Bool

    init(height: CGFloat, isCompacted: Bool, textSize: ReadingTextSize = .standard) {
        let fraction = isCompacted
            ? min(max((height - PanelSizing.minHeight) / (PanelSizing.regularLayoutHeight - PanelSizing.minHeight), 0), 1)
            : 1
        func scaled(_ compact: CGFloat, _ regular: CGFloat) -> CGFloat {
            compact + (regular - compact) * fraction
        }
        verticalPadding = scaled(8, PanelSizing.regularVerticalPadding)
        spacing = scaled(6, PanelSizing.regularSpacing)
        translationFontSize = DesignTokens.Typography.size(
            scaled(DesignTokens.Typography.bodyControl, DesignTokens.Typography.panelTranslation), textSize: textSize
        )
        originalFontSize = DesignTokens.Typography.size(
            scaled(DesignTokens.Typography.chromeFloor, DesignTokens.Typography.panelOriginal), textSize: textSize
        )
        chromeFontSize = DesignTokens.Typography.chrome
        fontScale = translationFontSize / DesignTokens.Typography.bodyReading
        translationLineSpacing = DesignTokens.Typography.lineSpacing(
            DesignTokens.Typography.translationLineSpacing,
            scale: fontScale
        )
        originalLineSpacing = DesignTokens.Typography.lineSpacing(
            DesignTokens.Typography.originalLineSpacing,
            scale: fontScale
        )
        minTranslationHeight = scaled(24, PanelSizing.minTranslationHeight)
        originalLineLimit = fraction < 0.5 ? 1 : 2
        showsStackedOriginal = !isCompacted || height >= PanelSizing.compactOriginalMinHeight
    }
}
