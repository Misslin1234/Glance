import AppKit
import XCTest
@testable import Glance

@MainActor
final class PanelSizingModuleTests: XCTestCase {
    private let top: CGFloat = 60
    private let bottom: CGFloat = 40
    private let current = CGRect(x: 100, y: 300, width: 440, height: 320)

    private func makeMeasured(content: CGFloat) -> PanelSizingModule {
        let module = PanelSizingModule()
        module.recordTopChrome(top)
        module.recordBottomChrome(bottom)
        module.recordTranslationContent(content)
        return module
    }

    private func target(
        _ module: PanelSizingModule, current currentOverride: CGRect? = nil, visibleMinY: CGFloat = 0
    ) -> CGRect? {
        module.targetFrame(current: currentOverride ?? current, visibleMinY: visibleMinY)
    }


    func testFirstSettleWaitsForAllMeasurements() throws {
        let module = PanelSizingModule()
        XCTAssertNil(module.targetFrame(current: current, visibleMinY: 0))
        XCTAssertNil(module.minimumFitHeight)
        module.recordTopChrome(top)
        XCTAssertNil(module.targetFrame(current: current, visibleMinY: 0))
        module.recordBottomChrome(bottom)
        XCTAssertNil(module.targetFrame(current: current, visibleMinY: 0))
        module.recordTranslationContent(30)

        let frame = try XCTUnwrap(module.targetFrame(current: current, visibleMinY: 0))
        XCTAssertEqual(frame.height, 186, "短译文按 chrome(156)+内容(30) 贴合")
        XCTAssertEqual(frame.maxY, current.maxY, "顶边锚定，向下生长")
        XCTAssertEqual(frame.minX, current.minX)
        XCTAssertEqual(module.minimumFitHeight, 184, "chrome(156)+最小译文区(28)")

        let compactModule = PanelSizingModule()
        compactModule.recordTopChrome(0)
        compactModule.recordBottomChrome(28)
        compactModule.recordResultHeader(40)
        compactModule.recordTranslationContent(20)
        XCTAssertEqual(compactModule.minimumFitHeight, 140, "无原文区短译文不带幽灵空隙，按 chrome(112)+最小译文区(28) 贴合")
        XCTAssertEqual(compactModule.targetFrame(current: current, visibleMinY: 0)?.height, 140)

        compactModule.recordResultHeader(36)
        XCTAssertEqual(compactModule.minimumFitHeight, PanelSizing.minHeight)
        XCTAssertEqual(
            compactModule.targetFrame(current: current, visibleMinY: 0)?.height,
            PanelSizing.minHeight,
            "chrome(108)+最小译文区(28) 收至 minHeight(136)"
        )
    }

    func testLaterRoundsMergeUsingLatestPerArea() throws {
        let module = makeMeasured(content: 30)
        module.recordTranslationContent(600)
        XCTAssertEqual(try XCTUnwrap(target(module)).height, PanelSizing.defaultMaxHeight, "只有译文重报也照常结算")

        module.recordTopChrome(80)
        XCTAssertEqual(try XCTUnwrap(target(module)).height, PanelSizing.defaultMaxHeight, "顶部重报，其余沿用旧值")

        module.recordTranslationContent(10)
        XCTAssertEqual(try XCTUnwrap(target(module)).height, 204, "chrome(176)+最小译文区(28)")
    }

    func testAutoGrowthStopsAtDefaultCap() throws {
        let module = makeMeasured(content: 2000)
        XCTAssertEqual(try XCTUnwrap(target(module)).height, PanelSizing.defaultMaxHeight)
    }

    func testScreenSpaceCapsGrowthAndMinHeightWinsAtTheEdge() throws {
        let module = makeMeasured(content: 2000)
        let capped = try XCTUnwrap(target(module, visibleMinY: current.maxY - 200))
        XCTAssertEqual(capped.height, 200, "屏内空间不足上限时按可用空间收")

        let cramped = try XCTUnwrap(target(module, visibleMinY: current.maxY - 100))
        XCTAssertEqual(cramped.height, PanelSizing.minHeight, "最小高度优先于屏幕底缘")
        XCTAssertLessThan(cramped.minY, current.maxY - 100, "底边暂时出屏（取舍：顶边与最小高度优先）")
    }


    func testDragClampsToMinHeightAndScreenEdge() {
        let module = PanelSizingModule()
        module.beginBottomDrag(startHeight: 400)
        XCTAssertEqual(module.draggedHeight(dragDeltaY: 100, topY: 500, screenMinY: 0), 300)
        XCTAssertEqual(module.draggedHeight(dragDeltaY: -100, topY: 500, screenMinY: 0), 500)
        XCTAssertEqual(module.draggedHeight(dragDeltaY: 900, topY: 500, screenMinY: 0), PanelSizing.minHeight)
        XCTAssertEqual(module.draggedHeight(dragDeltaY: -900, topY: 500, screenMinY: 0), 500)
        XCTAssertEqual(module.draggedHeight(dragDeltaY: -900, topY: 50, screenMinY: 100), PanelSizing.minHeight)
    }

    func testDraggingFreezesAutoApply() {
        let module = makeMeasured(content: 50)
        module.beginBottomDrag(startHeight: current.height)
        module.recordTranslationContent(2000)
        XCTAssertNil(target(module), "拖拽与结算窗口不抢 frame")
    }

    func testRealDragEndsManualAndStopsAutoGrowth() {
        let module = makeMeasured(content: 50)
        module.beginBottomDrag(startHeight: current.height)
        XCTAssertFalse(module.compactsLayout, "按住未动不压缩排版")
        _ = module.draggedHeight(dragDeltaY: -100, topY: current.maxY, screenMinY: 0)
        XCTAssertTrue(module.compactsLayout, "拖拽中已实际改高：排版先收紧")

        XCTAssertFalse(module.endBottomDrag(finalHeight: 420))
        XCTAssertEqual(module.mode, .manual)
        XCTAssertTrue(module.compactsLayout)
        module.recordTranslationContent(2000)
        XCTAssertNil(target(module), "手调后本面板停用自动增长")
    }

    func testMisTouchRestoresAutoAndRecomputes() {
        let module = makeMeasured(content: 50)
        module.beginBottomDrag(startHeight: current.height)
        module.recordTranslationContent(2000)
        XCTAssertTrue(module.endBottomDrag(finalHeight: current.height), "误触恢复自动增长")
        XCTAssertEqual(module.mode, .auto)
        XCTAssertFalse(module.compactsLayout)
        XCTAssertEqual(target(module)?.height, PanelSizing.defaultMaxHeight, "立即按最新测量补算")
    }

    func testMisTouchOnManualPanelRestoresAuto() {
        let module = makeMeasured(content: 50)
        _ = module.applyManualHeight(260, topY: current.maxY, screenMinY: 0)
        module.beginBottomDrag(startHeight: 260)
        XCTAssertTrue(module.endBottomDrag(finalHeight: 260))
        XCTAssertEqual(module.mode, .auto)
    }

    func testApplyManualClampsToMinimum() {
        let module = PanelSizingModule()
        XCTAssertEqual(module.applyManualHeight(50, topY: current.maxY, screenMinY: 0), PanelSizing.minHeight)
        XCTAssertEqual(module.mode, .manual)
    }

    func testManualHeightSurvivesNewMeasurements() {
        let module = makeMeasured(content: 50)
        XCTAssertEqual(module.applyManualHeight(260, topY: current.maxY, screenMinY: 0), 260)
        module.recordTranslationContent(2000)
        module.recordTopChrome(90)
        XCTAssertNil(target(module), "手调高度只由下一次拖拽改变")
    }

    func testFreshModuleStartsAutoWithoutMeasurements() {
        let fresh = PanelSizingModule()
        XCTAssertEqual(fresh.mode, .auto)
        XCTAssertFalse(fresh.compactsLayout)
        XCTAssertNil(fresh.targetFrame(current: current, visibleMinY: 0))
        XCTAssertNil(fresh.minimumFitHeight)
    }

    func testRecordingNotifiesInvalidation() {
        var invalidations = 0
        let module = PanelSizingModule()
        module.onInvalidate = { invalidations += 1 }
        module.recordTopChrome(60)
        module.recordBottomChrome(40)
        XCTAssertEqual(invalidations, 2)
        module.recordTranslationContent(50)
        XCTAssertEqual(invalidations, 3)
    }

    func testAutoModeShortCircuitsInvalidationOnceCappedAtDefaultMaxHeight() {
        var invalidations = 0
        let module = PanelSizingModule()
        module.onInvalidate = { invalidations += 1 }
        module.recordTopChrome(top)
        module.recordBottomChrome(bottom)
        XCTAssertEqual(invalidations, 2)

        module.recordTranslationContent(500)
        XCTAssertEqual(invalidations, 3)
        module.recordTranslationContent(600)
        XCTAssertEqual(invalidations, 4, "结果头尚未回报时不短路结算通知")

        module.recordResultHeader(24)
        XCTAssertEqual(invalidations, 5)

        module.recordTranslationContent(200)
        XCTAssertEqual(invalidations, 6, "未达上限时触发结算")

        module.recordTranslationContent(380)
        XCTAssertEqual(invalidations, 7, "首次触及默认上限时仍须触发结算以使面板涨到 560pt")
        XCTAssertEqual(module.translationContentHeight, 380)

        module.recordTranslationContent(600)
        XCTAssertEqual(invalidations, 7, "三处固定区就绪且已达默认上限后继续追加内容不再重复触发 onInvalidate")
        XCTAssertEqual(module.translationContentHeight, 600, "仍记录最新内容高度")

        module.recordTranslationContent(1200)
        XCTAssertEqual(invalidations, 7, "继续流式增长仍短路无效结算")
        XCTAssertEqual(module.translationContentHeight, 1200)

        module.recordTranslationContent(300)
        XCTAssertEqual(invalidations, 8, "回落至默认上限以下（如重译短文）时恢复触发结算")
        XCTAssertEqual(module.translationContentHeight, 300)
    }


    func testInitialHeightDoesNotChangeCompactLayoutBaseline() {
        XCTAssertEqual(PanelSizing.initialHeight, 360)
        XCTAssertEqual(PanelSizing.regularLayoutHeight, 420)
    }

    func testCompactLayoutTightensOnlyWhenManual() {
        let module = PanelSizingModule()
        var layout = module.contentLayout(at: 200)
        XCTAssertEqual(layout.verticalPadding, PanelSizing.regularVerticalPadding, "自动模式任何高度都不压缩")
        XCTAssertEqual(layout.originalLineLimit, 2)

        _ = module.applyManualHeight(420, topY: 1_000_000, screenMinY: 0)
        layout = module.contentLayout(at: 420)
        XCTAssertEqual(layout.verticalPadding, PanelSizing.regularVerticalPadding, "手调回基准高度仍常规")
        XCTAssertEqual(layout.originalLineLimit, 2)

        let midHeight = (PanelSizing.minHeight + PanelSizing.regularLayoutHeight) / 2
        _ = module.applyManualHeight(midHeight, topY: 1_000_000, screenMinY: 0)
        layout = module.contentLayout(at: midHeight)
        XCTAssertEqual(layout.verticalPadding, 12)
        XCTAssertEqual(layout.spacing, 9)
        XCTAssertEqual(layout.originalFontSize, 13)
        XCTAssertEqual(layout.translationFontSize, 14.25)
        XCTAssertEqual(layout.originalLineLimit, 2, "行数到半程以下才收 1 行")

        _ = module.applyManualHeight(PanelSizing.minHeight, topY: 1_000_000, screenMinY: 0)
        layout = module.contentLayout(at: PanelSizing.minHeight)
        XCTAssertEqual(layout.verticalPadding, 8)
        XCTAssertEqual(layout.spacing, 6)
        XCTAssertEqual(layout.originalFontSize, 13)
        XCTAssertEqual(layout.translationFontSize, 13)
        XCTAssertEqual(layout.chromeFontSize, 13)
        XCTAssertEqual(layout.minTranslationHeight, 24)
        XCTAssertEqual(layout.originalLineLimit, 1)

        let compactMin = module.contentLayout(at: PanelSizing.minHeight, textSize: ReadingTextSize(pointOffset: ReadingTextSize.minOffset))
        XCTAssertGreaterThanOrEqual(compactMin.translationFontSize, DesignTokens.Typography.chromeFloor)
        XCTAssertGreaterThanOrEqual(compactMin.originalFontSize, DesignTokens.Typography.chromeFloor)
        XCTAssertEqual(compactMin.chromeFontSize, DesignTokens.Typography.chrome)
    }

    func testEnlargingPanelDoesNotEnlargeReadingFont() {
        for textSize in ReadingTextSize.allSteps {
            let standard = PanelContentLayout(height: 420, isCompacted: false, textSize: textSize)
            let enlarged = PanelContentLayout(height: 700, isCompacted: true, textSize: textSize)
            XCTAssertEqual(enlarged.translationFontSize, standard.translationFontSize)
            XCTAssertEqual(enlarged.originalFontSize, standard.originalFontSize)
            XCTAssertEqual(standard.chromeFontSize, DesignTokens.Typography.chrome)
            XCTAssertEqual(enlarged.chromeFontSize, DesignTokens.Typography.chrome)
        }
        XCTAssertEqual(
            PanelContentLayout(height: 420, isCompacted: false).translationFontSize,
            DesignTokens.Typography.panelTranslation
        )
    }

    func testReadingTextSizeScalesContentAndLineSpacingWhileLockingChromeAndDefaultWidth() {
        XCTAssertEqual(PanelSizing.initialWidth, 468)

        var previousTranslation: CGFloat = 0
        var previousTranslationSpacing: CGFloat = 0
        var previousOriginalSpacing: CGFloat = 0

        for textSize in ReadingTextSize.allSteps {
            let regular = PanelContentLayout(height: 420, isCompacted: false, textSize: textSize)
            let compacted = PanelContentLayout(height: PanelSizing.minHeight, isCompacted: true, textSize: textSize)

            XCTAssertEqual(regular.chromeFontSize, 13, "Chrome stays locked at 13pt at offset \(textSize.pointOffset)")
            XCTAssertEqual(compacted.chromeFontSize, 13, "Compacted chrome stays locked at 13pt at offset \(textSize.pointOffset)")
            XCTAssertEqual(regular.translationFontSize, 15.5 + CGFloat(textSize.pointOffset))
            XCTAssertEqual(regular.originalFontSize, max(13 + CGFloat(textSize.pointOffset), 13))
            XCTAssertEqual(regular.fontScale, regular.translationFontSize / DesignTokens.Typography.bodyReading, accuracy: 0.0001)
            XCTAssertEqual(
                regular.translationLineSpacing,
                DesignTokens.Typography.translationLineSpacing * regular.fontScale,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                regular.originalLineSpacing,
                DesignTokens.Typography.originalLineSpacing * regular.fontScale,
                accuracy: 0.0001
            )
            XCTAssertGreaterThan(regular.translationFontSize, previousTranslation)
            XCTAssertGreaterThan(regular.translationLineSpacing, previousTranslationSpacing)
            XCTAssertGreaterThan(regular.originalLineSpacing, previousOriginalSpacing)

            previousTranslation = regular.translationFontSize
            previousTranslationSpacing = regular.translationLineSpacing
            previousOriginalSpacing = regular.originalLineSpacing
        }
    }

    func testTextAndScreenshotShareTheSameRules() throws {
        let module = makeMeasured(content: 250)
        XCTAssertEqual(try XCTUnwrap(target(module)).height, 406)
    }

    func testOriginalTextMetricsShortSingleLineDoesNotNeedExpansion() {
        let metrics = OriginalTextMetrics(
            text: "Prev",
            availableWidth: 384,
            fontSize: DesignTokens.Typography.panelOriginal,
            lineLimit: 2,
            lineSpacing: DesignTokens.Typography.originalLineSpacing
        )

        XCTAssertFalse(metrics.needsExpansion)
        XCTAssertGreaterThan(metrics.fullHeight, 0)
        XCTAssertEqual(metrics.collapsedHeight(measured: 0), metrics.fullHeight)
        XCTAssertLessThan(metrics.collapsedHeight(measured: 0), metrics.collapsedLimitHeight)

        let empty = OriginalTextMetrics(
            text: "",
            availableWidth: 384,
            fontSize: DesignTokens.Typography.panelOriginal,
            lineLimit: 2,
            lineSpacing: DesignTokens.Typography.originalLineSpacing
        )
        XCTAssertFalse(empty.needsExpansion)
        XCTAssertEqual(empty.fullHeight, 0)
        XCTAssertEqual(empty.collapsedHeight(measured: 0), 0)
        XCTAssertEqual(empty.expandedHeight(measured: 0, maxHeight: 144), 0)
    }

    func testOriginalTextMetricsLongTextFirstExpandNeverCollapsesToZeroAndClamps() {
        let maxExpandedHeight: CGFloat = max(PanelSizing.minTranslationHeight * 2.5, 144)
        let mediumText = String(
            repeating: "A four-line sample sentence wraps cleanly across the original card width. ",
            count: 3
        )
        let medium = OriginalTextMetrics(
            text: mediumText,
            availableWidth: 384,
            fontSize: DesignTokens.Typography.panelOriginal,
            lineLimit: 2,
            lineSpacing: DesignTokens.Typography.originalLineSpacing
        )

        XCTAssertTrue(medium.needsExpansion)
        let mediumCollapsed = medium.targetHeight(
            isExpanded: false,
            measuredCollapsed: 0,
            measuredExpanded: 0,
            maxExpandedHeight: maxExpandedHeight
        )
        let mediumFirstExpand = medium.targetHeight(
            isExpanded: true,
            measuredCollapsed: mediumCollapsed,
            measuredExpanded: 0,
            maxExpandedHeight: maxExpandedHeight
        )
        XCTAssertGreaterThan(mediumFirstExpand, mediumCollapsed)
        XCTAssertLessThanOrEqual(mediumFirstExpand, maxExpandedHeight)

        let longText = String(
            repeating: "A very long paragraph keeps overflowing well beyond the expanded scroll cap.\n",
            count: 20
        )
        let long = OriginalTextMetrics(
            text: longText,
            availableWidth: 384,
            fontSize: DesignTokens.Typography.panelOriginal,
            lineLimit: 2,
            lineSpacing: DesignTokens.Typography.originalLineSpacing
        )

        XCTAssertTrue(long.needsExpansion)
        XCTAssertGreaterThan(long.fullHeight, maxExpandedHeight)
        let longCollapsed = long.targetHeight(
            isExpanded: false,
            measuredCollapsed: 0,
            measuredExpanded: 0,
            maxExpandedHeight: maxExpandedHeight
        )
        let longFirstExpand = long.targetHeight(
            isExpanded: true,
            measuredCollapsed: longCollapsed,
            measuredExpanded: 0,
            maxExpandedHeight: maxExpandedHeight
        )
        XCTAssertGreaterThan(longFirstExpand, longCollapsed)
        XCTAssertEqual(longFirstExpand, maxExpandedHeight)
        XCTAssertEqual(long.expandedHeight(measured: 240, maxHeight: maxExpandedHeight), maxExpandedHeight)
        XCTAssertEqual(long.expandedHeight(measured: 90, maxHeight: maxExpandedHeight), 90)
    }

    func testOriginalTextMetricsCollapsedTargetPrefersMeasuredAndFallsBackWhenZero() {
        let longText = String(
            repeating: "Measured collapsed height should win over the fallback estimate when available. ",
            count: 8
        )
        let metrics = OriginalTextMetrics(
            text: longText,
            availableWidth: 384,
            fontSize: DesignTokens.Typography.panelOriginal,
            lineLimit: 2,
            lineSpacing: DesignTokens.Typography.originalLineSpacing
        )

        XCTAssertTrue(metrics.needsExpansion)
        XCTAssertEqual(
            metrics.targetHeight(
                isExpanded: false,
                measuredCollapsed: 0,
                measuredExpanded: 120,
                maxExpandedHeight: 144
            ),
            metrics.collapsedLimitHeight
        )
        XCTAssertEqual(
            metrics.targetHeight(
                isExpanded: false,
                measuredCollapsed: 39,
                measuredExpanded: 120,
                maxExpandedHeight: 144
            ),
            39
        )
    }

    func testCompactCornerResizeHeightClampsToVerticalPaddingWithoutOverlappingActionBar() {
        let compactPadding = PanelContentLayout(height: PanelSizing.minHeight, isCompacted: true).verticalPadding
        XCTAssertLessThan(compactPadding, PanelSizing.cornerResizeBandSize)
        XCTAssertEqual(
            PanelFrameGestureHandler.effectiveCornerResizeBandHeight(verticalPadding: compactPadding),
            compactPadding
        )
        XCTAssertEqual(
            PanelFrameGestureHandler.effectiveCornerResizeBandHeight(verticalPadding: PanelSizing.regularVerticalPadding),
            PanelSizing.cornerResizeBandSize
        )
    }

    func testShowsStackedOriginalHidesOnlyWhenCompactedBelowThreshold() {
        for textSize in ReadingTextSize.allSteps {
            XCTAssertTrue(
                PanelContentLayout(height: PanelSizing.minHeight, isCompacted: false, textSize: textSize).showsStackedOriginal,
                "自动模式在任意高度都应保留堆叠原文区（offset=\(textSize.pointOffset)）"
            )
            XCTAssertTrue(
                PanelContentLayout(height: PanelSizing.compactOriginalMinHeight - 1, isCompacted: false, textSize: textSize).showsStackedOriginal
            )
            XCTAssertFalse(
                PanelContentLayout(height: PanelSizing.minHeight, isCompacted: true, textSize: textSize).showsStackedOriginal,
                "手动压缩到最小高度(136pt)应隐藏堆叠原文区（offset=\(textSize.pointOffset)）"
            )
            XCTAssertFalse(
                PanelContentLayout(height: PanelSizing.compactOriginalMinHeight - 0.5, isCompacted: true, textSize: textSize).showsStackedOriginal
            )
            XCTAssertTrue(
                PanelContentLayout(height: PanelSizing.compactOriginalMinHeight, isCompacted: true, textSize: textSize).showsStackedOriginal,
                "手动压缩高度达到 180pt 阈值应恢复堆叠原文区（offset=\(textSize.pointOffset)）"
            )
            XCTAssertTrue(
                PanelContentLayout(height: PanelSizing.regularLayoutHeight, isCompacted: true, textSize: textSize).showsStackedOriginal
            )
        }
    }

    func testBeginBottomDragFromManualMinimumKeepsCompactedLayout() {
        let module = makeMeasured(content: 50)
        _ = module.applyManualHeight(PanelSizing.minHeight, topY: current.maxY, screenMinY: 0)
        XCTAssertTrue(module.compactsLayout)
        XCTAssertFalse(module.contentLayout(at: PanelSizing.minHeight).showsStackedOriginal)

        module.beginBottomDrag(startHeight: PanelSizing.minHeight)
        XCTAssertEqual(module.mode, .dragging)
        XCTAssertTrue(module.compactsLayout, "从手动压缩态开始底边拖拽时，未移动前应保持紧凑布局")
        XCTAssertFalse(
            module.contentLayout(at: PanelSizing.minHeight).showsStackedOriginal,
            "按下手柄瞬间不应把堆叠原文区闪回视图"
        )

        let flooredHeight = module.draggedHeight(dragDeltaY: 50, topY: current.maxY, screenMinY: 0)
        XCTAssertEqual(flooredHeight, PanelSizing.minHeight)
        XCTAssertTrue(module.compactsLayout, "顶着 136pt 底限向上拖时应持续保持紧凑布局")
        XCTAssertFalse(module.contentLayout(at: flooredHeight).showsStackedOriginal)

        XCTAssertTrue(module.endBottomDrag(finalHeight: flooredHeight), "未实际改高松手仍恢复自动模式")
        XCTAssertEqual(module.mode, .auto)
        XCTAssertFalse(module.compactsLayout)
        XCTAssertTrue(module.contentLayout(at: PanelSizing.minHeight).showsStackedOriginal)
    }

    func testCompactToStandardPresetPreservesTopChromeHeight() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let module = makeMeasured(content: 40)
        module.recordResultHeader(24)

        let expectedStandardHeight: CGFloat = 220
        let compactFrame = module.applyPreset(.compact, current: current, visible: visible)
        XCTAssertEqual(compactFrame.width, PanelSizing.minWidth)
        XCTAssertEqual(compactFrame.height, PanelSizing.minHeight)
        XCTAssertEqual(module.mode, .manual)
        XCTAssertEqual(module.topChromeHeight, top)

        let standardFrame = module.applyPreset(.standard, current: compactFrame, visible: visible)
        XCTAssertEqual(module.mode, .auto)
        XCTAssertEqual(standardFrame.width, PanelSizing.initialWidth)
        XCTAssertEqual(
            standardFrame.height, expectedStandardHeight,
            "从紧凑预设切回标准预设应同步带回已测量的 topChromeHeight，避免漏算高度"
        )

        let bottomCompact = CGRect(
            x: 100,
            y: ScreenAnchor.screenInset,
            width: PanelSizing.minWidth,
            height: PanelSizing.minHeight
        )
        _ = module.applyPreset(.compact, current: bottomCompact, visible: visible)
        let recoveredAtBottom = module.applyPreset(.standard, current: bottomCompact, visible: visible)
        XCTAssertEqual(recoveredAtBottom.height, expectedStandardHeight)
        XCTAssertEqual(recoveredAtBottom.minY, ScreenAnchor.screenInset)
    }
}
