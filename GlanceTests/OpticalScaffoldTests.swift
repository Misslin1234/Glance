import AppKit
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class OpticalScaffoldTests: XCTestCase {
    func testPanelScopedCopyStateFlashesAndAutoResets() async throws {
        let state = PanelScopedCopyState<UUID>(duration: .milliseconds(90))
        let first = UUID()
        let second = UUID()

        XCTAssertNil(state.copiedID)
        XCTAssertFalse(state.isCopied(first))

        state.flash(first)
        XCTAssertEqual(state.copiedID, first)
        XCTAssertTrue(state.isCopied(first))
        XCTAssertFalse(state.isCopied(second))

        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(state.copiedID)
        XCTAssertFalse(state.isCopied(first))
    }

    func testPanelScopedCopyStateOverrideCancelsPriorReset() async throws {
        let state = PanelScopedCopyState<String>(duration: .milliseconds(120))

        state.flash("first")
        try await Task.sleep(for: .milliseconds(60))
        state.flash("second")

        XCTAssertEqual(state.copiedID, "second")
        XCTAssertFalse(state.isCopied("first"))
        XCTAssertTrue(state.isCopied("second"))

        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(state.isCopied("second"), "Overriding flash must cancel the prior reset timer")

        try await Task.sleep(for: .milliseconds(90))
        XCTAssertNil(state.copiedID)
        XCTAssertFalse(state.isCopied("second"))
    }

    func testPanelScopedCopyStateClearCancelsPendingResetImmediately() async throws {
        let state = PanelScopedCopyState<String>(duration: .milliseconds(120))

        state.flash("first")
        state.clear()
        XCTAssertNil(state.copiedID)
        XCTAssertFalse(state.isCopied("first"))

        state.flash("second")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(state.isCopied("second"), "Cleared task must not wipe a subsequent flash")

        state.clear()
        XCTAssertNil(state.copiedID)
    }

    func testPanelCopyStateClearResetsImmediately() {
        let state = PanelCopyState(duration: .seconds(5))
        state.flash()
        XCTAssertTrue(state.isCopied)

        state.clear()
        XCTAssertFalse(state.isCopied)
    }

    func testFloatingPanelMotionCancelAndReducedMotionFadeOut() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView?.wantsLayer = true
        window.alphaValue = 0.25
        window.contentView?.layer?.transform = CATransform3DMakeScale(0.95, 0.95, 1)

        FloatingPanelMotion.cancelAnimations(on: window)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.001)
        XCTAssertTrue(CATransform3DIsIdentity(window.contentView?.layer?.transform ?? CATransform3DIdentity))

        var completionCalls = 0
        FloatingPanelMotion.fadeOutAndClose(window, duration: 0.16, reduceMotion: true) {
            completionCalls += 1
        }
        XCTAssertEqual(completionCalls, 1)
    }

    func testMeasuredHeightGrowsWithLinesWrappingFontAndInsets() throws {
        func measure(
            text: String,
            width: CGFloat,
            fontSize: CGFloat,
            lineSpacing: CGFloat = 4,
            verticalInset: CGFloat = OpticalTextEditor.defaultVerticalInset
        ) throws -> CGFloat {
            let textView = OpticalComposerTextView.makeEditor(verticalInset: verticalInset)
            textView.frame = NSRect(x: 0, y: 0, width: width, height: 80)
            textView.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            textView.applyTypography(fontSize: fontSize, lineSpacing: lineSpacing)
            textView.string = text
            textView.applyTypography(fontSize: fontSize, lineSpacing: lineSpacing)
            return try XCTUnwrap(textView.measuredHeight(fallbackFontSize: fontSize))
        }

        let emptyHeight = try measure(text: "", width: 320, fontSize: 16, lineSpacing: 4)
        let singleLine = try measure(text: "Hello world", width: 320, fontSize: 16, lineSpacing: 4)
        let trailingNewline = try measure(text: "Hello world\n", width: 320, fontSize: 16, lineSpacing: 4)
        let threeLines = try measure(text: "Line 1\nLine 2\nLine 3", width: 320, fontSize: 16, lineSpacing: 4)

        XCTAssertGreaterThan(emptyHeight, 16)
        XCTAssertEqual(emptyHeight, singleLine, accuracy: 2)
        XCTAssertGreaterThan(trailingNewline, singleLine)
        XCTAssertGreaterThan(threeLines, trailingNewline)

        let paragraph = String(repeating: "Optical glass typography wraps cleanly across narrow widths. ", count: 4)
        let wide = try measure(text: paragraph, width: 520, fontSize: 16, lineSpacing: 4)
        let narrow = try measure(text: paragraph, width: 180, fontSize: 16, lineSpacing: 4)
        XCTAssertGreaterThan(narrow, wide)

        let smallFont = try measure(text: "Line 1\nLine 2", width: 320, fontSize: 13, lineSpacing: 4)
        let largeFont = try measure(text: "Line 1\nLine 2", width: 320, fontSize: 18, lineSpacing: 4)
        XCTAssertGreaterThan(largeFont, smallFont)

        let tightSpacing = try measure(text: "Line 1\nLine 2\nLine 3", width: 320, fontSize: 16, lineSpacing: 2)
        let looseSpacing = try measure(text: "Line 1\nLine 2\nLine 3", width: 320, fontSize: 16, lineSpacing: 10)
        XCTAssertGreaterThan(looseSpacing, tightSpacing)

        let insetTwo = try measure(text: "Hello", width: 320, fontSize: 16, lineSpacing: 4, verticalInset: 2)
        let insetTen = try measure(text: "Hello", width: 320, fontSize: 16, lineSpacing: 4, verticalInset: 10)
        XCTAssertEqual(insetTen - insetTwo, 16, accuracy: 0.5)
    }

    func testComposerTextViewAlignsPlaceholderAtContainerOriginAndHidesFromAccessibility() {
        let textView = OpticalComposerTextView.makeEditor()
        textView.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        textView.placeholderText = "输入或粘贴需要翻译的内容…"
        textView.applyTypography(fontSize: 16, lineSpacing: 4)
        textView.setAccessibilityLabel("待翻译原文")

        XCTAssertEqual(textView.textContainer?.lineFragmentPadding, 0)
        XCTAssertEqual(textView.textContainerInset, NSSize(width: 0, height: 2))
        XCTAssertEqual(textView.placeholderDrawingRect.origin, textView.textContainerOrigin)
        XCTAssertTrue(textView.allowsUndo)
        XCTAssertFalse(textView.isRichText)
        XCTAssertFalse(textView.importsGraphics)
        XCTAssertFalse(textView.isAutomaticQuoteSubstitutionEnabled)
        XCTAssertFalse(textView.isAutomaticDashSubstitutionEnabled)
        XCTAssertFalse(textView.drawsBackground)
        XCTAssertTrue(textView.shouldDrawPlaceholder)

        XCTAssertEqual(textView.accessibilityLabel(), "待翻译原文")
        XCTAssertEqual(textView.accessibilityValue(), "")
        XCTAssertNil(textView.accessibilityPlaceholderValue())
        let children: [Any] = (textView as NSView).accessibilityChildren() ?? []
        let childStrings = children.compactMap {
            ($0 as? NSAccessibilityProtocol)?.accessibilityValue() as? String
        }
        XCTAssertFalse(childStrings.contains(textView.placeholderText), "Placeholder drawn in draw(_:) must stay invisible to accessibility")

        textView.string = "Hello"
        XCTAssertFalse(textView.shouldDrawPlaceholder)

        textView.string = ""
        XCTAssertTrue(textView.shouldDrawPlaceholder)

        textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertFalse(textView.shouldDrawPlaceholder, "Placeholder must stay hidden during IME composition")

        textView.unmarkText()
        textView.string = ""
        XCTAssertTrue(textView.shouldDrawPlaceholder)
    }

    func testCoordinatorHandlesReturnShiftReturnIMEAndEscape() {
        var boundText = "Hello"
        var submitCount = 0
        var escapeCount = 0
        var escapeReturnValue = true
        var submitEnabled = true

        let editor = OpticalTextEditor(
            text: Binding(get: { boundText }, set: { boundText = $0 }),
            placeholder: "Placeholder",
            fontSize: 16,
            isSubmitEnabled: { submitEnabled },
            accessibilityLabelText: "Editor",
            onSubmit: { submitCount += 1 },
            onEscape: {
                escapeCount += 1
                return escapeReturnValue
            }
        )
        let coordinator = editor.makeCoordinator()
        let textView = OpticalComposerTextView.makeEditor()
        textView.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        textView.delegate = coordinator
        textView.string = boundText
        textView.setSelectedRange(NSRange(location: boundText.utf16.count, length: 0))
        coordinator.textView = textView

        coordinator.modifierFlagsOverride = { [] }
        XCTAssertTrue(coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(submitCount, 1)
        XCTAssertEqual(textView.string, "Hello", "Plain Return submits without inserting a newline")

        submitEnabled = false
        XCTAssertTrue(coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(submitCount, 1)
        XCTAssertEqual(textView.string, "Hello", "Blocked Return swallows key without inserting a stray newline")

        submitEnabled = true
        coordinator.modifierFlagsOverride = { [.shift] }
        XCTAssertTrue(coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(submitCount, 1, "Shift+Return inserts a newline instead of submitting")
        XCTAssertEqual(textView.string, "Hello\n")
        XCTAssertEqual(boundText, "Hello\n")

        coordinator.modifierFlagsOverride = { [] }
        textView.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0), replacementRange: textView.selectedRange())
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertFalse(
            coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))),
            "IME marked text must receive Return directly"
        )
        XCTAssertEqual(submitCount, 1)
        textView.unmarkText()

        XCTAssertTrue(coordinator.textView(textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(escapeCount, 1)

        escapeReturnValue = false
        XCTAssertFalse(coordinator.textView(textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(escapeCount, 2)
    }

    func testLiveSubmitPredicateAndIMECancelOperation() {
        var boundText = ""
        var canSubmit = false
        var submitCount = 0
        var escapeCount = 0

        let editor = OpticalTextEditor(
            text: Binding(get: { boundText }, set: { boundText = $0 }),
            placeholder: "Placeholder",
            fontSize: 16,
            isSubmitEnabled: { canSubmit },
            accessibilityLabelText: "Editor",
            onSubmit: { submitCount += 1 },
            onEscape: {
                escapeCount += 1
                return true
            }
        )
        let coordinator = editor.makeCoordinator()
        let textView = OpticalComposerTextView.makeEditor()
        textView.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        textView.delegate = coordinator
        coordinator.textView = textView
        coordinator.modifierFlagsOverride = { [] }

        XCTAssertTrue(coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        coordinator.handleCommandReturn()
        XCTAssertEqual(submitCount, 0, "Submit stays blocked while live predicate returns false")

        canSubmit = true
        XCTAssertTrue(coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(submitCount, 1, "Plain Return reads updated live predicate without updateNSView")
        coordinator.handleCommandReturn()
        XCTAssertEqual(submitCount, 2, "Command+Return reads updated live predicate without updateNSView")

        textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertFalse(
            coordinator.textView(textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))),
            "Escape during IME composition must pass through to AppKit instead of firing onEscape"
        )
        XCTAssertEqual(escapeCount, 0)

        textView.unmarkText()
        XCTAssertTrue(coordinator.textView(textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(escapeCount, 1)
    }

    func testComposerCommandReturnAndStandardKeyEquivalents() throws {
        let textView = OpticalComposerTextView.makeEditor()
        textView.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        var commandReturnCount = 0
        textView.onCommandReturn = { commandReturnCount += 1 }

        let cmdReturn = try makeKeyEvent(keyCode: 36, modifiers: [.command], characters: "\r")
        XCTAssertTrue(textView.performKeyEquivalent(with: cmdReturn))
        XCTAssertEqual(commandReturnCount, 1)

        let cmdReturnCaps = try makeKeyEvent(keyCode: 36, modifiers: [.command, .capsLock], characters: "\r")
        XCTAssertTrue(textView.performKeyEquivalent(with: cmdReturnCaps))
        XCTAssertEqual(commandReturnCount, 2)

        let cmdShiftReturn = try makeKeyEvent(keyCode: 36, modifiers: [.command, .shift], characters: "\r")
        XCTAssertFalse(textView.performKeyEquivalent(with: cmdShiftReturn))
        XCTAssertEqual(commandReturnCount, 2)

        let cmdA = try makeKeyEvent(keyCode: 0, modifiers: [.command], characters: "a")
        _ = textView.performKeyEquivalent(with: cmdA)
        XCTAssertEqual(commandReturnCount, 2, "Command+A must not trigger Command+Return")

        textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 0))
        XCTAssertFalse(textView.performKeyEquivalent(with: cmdReturn), "Command+Return must not fire during IME composition")
        XCTAssertEqual(commandReturnCount, 2)
    }

    func testCoordinatorHeightHysteresisAndNoOpModelSync() {
        var boundText = ""
        var reportedHeights: [CGFloat] = []

        let editor = OpticalTextEditor(
            text: Binding(get: { boundText }, set: { boundText = $0 }),
            placeholder: "Type here",
            fontSize: 16,
            lineSpacing: 4,
            accessibilityLabelText: "Editor",
            onSubmit: {},
            onHeightChange: { reportedHeights.append($0) }
        )
        let coordinator = editor.makeCoordinator()
        let textView = OpticalComposerTextView.makeEditor()
        textView.frame = NSRect(x: 0, y: 0, width: 240, height: 80)
        textView.textContainer?.containerSize = NSSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        textView.applyTypography(fontSize: 16, lineSpacing: 4)
        textView.delegate = coordinator
        coordinator.textView = textView

        coordinator.reportMeasuredHeight(deferCallback: false)
        XCTAssertEqual(reportedHeights.count, 1)
        let initialHeight = reportedHeights[0]

        coordinator.reportMeasuredHeight(deferCallback: false)
        XCTAssertEqual(reportedHeights.count, 1, "Identical measurement must be suppressed by >0.5pt hysteresis")

        textView.insertText("First line\nSecond line\nThird line", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(boundText, "First line\nSecond line\nThird line")
        XCTAssertEqual(reportedHeights.count, 2)
        XCTAssertGreaterThan(reportedHeights[1], initialHeight)
        XCTAssertEqual(reportedHeights[1], ceil(reportedHeights[1]))

        let selectionBeforeSync = NSRange(location: 5, length: 4)
        textView.setSelectedRange(selectionBeforeSync)
        XCTAssertFalse(coordinator.syncTextFromModelIfNeeded(boundText))
        XCTAssertEqual(textView.selectedRange(), selectionBeforeSync)
    }

    func testDismissForCompetingIntentInvokesOnWillPresent() {
        let controller = TranslationPanelController()
        var willPresentCalls = 0
        controller.onWillPresent = { willPresentCalls += 1 }

        controller.dismissForCompetingIntent()
        XCTAssertEqual(willPresentCalls, 1)
        XCTAssertNil(controller.panelFrame)
    }

    func testScrollEdgeFadeStateTracksOverflowEdgesAndInsets() {
        XCTAssertEqual(
            ScrollEdgeFadeState.evaluate(contentOffsetY: 0, contentHeight: 180, visibleHeight: 300),
            ScrollEdgeFadeState(showTop: false, showBottom: false),
            "Non-scrollable content disables both edge fades"
        )
        XCTAssertEqual(
            ScrollEdgeFadeState.evaluate(contentOffsetY: 0, contentHeight: 600, visibleHeight: 300),
            ScrollEdgeFadeState(showTop: false, showBottom: true)
        )
        XCTAssertEqual(
            ScrollEdgeFadeState.evaluate(contentOffsetY: 150, contentHeight: 600, visibleHeight: 300),
            ScrollEdgeFadeState(showTop: true, showBottom: true)
        )
        XCTAssertEqual(
            ScrollEdgeFadeState.evaluate(contentOffsetY: 300, contentHeight: 600, visibleHeight: 300),
            ScrollEdgeFadeState(showTop: true, showBottom: false)
        )
        XCTAssertEqual(
            ScrollEdgeFadeState.evaluate(
                contentOffsetY: -20,
                contentHeight: 1000,
                visibleHeight: 300,
                contentInsetTop: 20,
                contentInsetBottom: 40
            ),
            ScrollEdgeFadeState(showTop: false, showBottom: true),
            "At-top offset with top inset disables top fade"
        )
        XCTAssertEqual(
            ScrollEdgeFadeState.evaluate(
                contentOffsetY: 740,
                contentHeight: 1000,
                visibleHeight: 300,
                contentInsetTop: 20,
                contentInsetBottom: 40
            ),
            ScrollEdgeFadeState(showTop: true, showBottom: false),
            "At-bottom offset with bottom inset disables bottom fade"
        )
        XCTAssertEqual(
            ScrollEdgeFadeState.evaluate(
                contentOffsetY: -32,
                contentHeight: 1000,
                visibleHeight: 300,
                contentInsetTop: 20,
                contentInsetBottom: 40
            ),
            ScrollEdgeFadeState(showTop: false, showBottom: true),
            "Top rubber-band overscroll keeps top fade off"
        )
        XCTAssertEqual(
            ScrollEdgeFadeState.evaluate(
                contentOffsetY: 755,
                contentHeight: 1000,
                visibleHeight: 300,
                contentInsetTop: 20,
                contentInsetBottom: 40
            ),
            ScrollEdgeFadeState(showTop: true, showBottom: false),
            "Bottom rubber-band overscroll keeps bottom fade off"
        )
    }

    func testDesignTokensOpticalCrispTypographyMotionAndContrastInvariants() throws {
        XCTAssertGreaterThanOrEqual(DesignTokens.Typography.chromeFloor, 13)
        XCTAssertEqual(DesignTokens.Typography.displayHeadword, 26)
        XCTAssertEqual(DesignTokens.Typography.displayHeading, 20)
        XCTAssertEqual(DesignTokens.Typography.displaySubheading, 17)
        XCTAssertEqual(DesignTokens.Typography.bodyReading, 15.5)
        XCTAssertEqual(DesignTokens.Typography.bodyControl, 13)
        XCTAssertEqual(DesignTokens.Typography.bodyMeta, 13)
        XCTAssertEqual(DesignTokens.Typography.monoMeta, 11)
        XCTAssertEqual(DesignTokens.Typography.heading1Offset, 4.5)
        XCTAssertEqual(DesignTokens.Typography.heading2Offset, 1.5)
        XCTAssertEqual(DesignTokens.Typography.translationLineSpacing, 7.0)
        XCTAssertEqual(DesignTokens.Typography.originalLineSpacing, 4.5)
        XCTAssertEqual(DesignTokens.Typography.translation, DesignTokens.Typography.panelTranslation)
        XCTAssertEqual(DesignTokens.Typography.panelOriginal, DesignTokens.Typography.bodyControl)
        XCTAssertEqual(DesignTokens.Typography.monoMetaFont(size: 9), DesignTokens.Typography.monoMetaFont())
        XCTAssertEqual(
            DesignTokens.Typography.monoMetaFont(size: 10.5, weight: .medium),
            DesignTokens.Typography.monoMetaFont(weight: .medium)
        )

        XCTAssertEqual(ReadingTextSize.allSteps.map(\.pointOffset), Array(-2...8))
        XCTAssertEqual(ReadingTextSize(pointOffset: -99), ReadingTextSize(pointOffset: -2))
        XCTAssertEqual(ReadingTextSize(pointOffset: 99), ReadingTextSize(pointOffset: 8))
        XCTAssertEqual(ReadingTextSize(pointOffset: -2).formattedBodySize, "13.5 pt")
        XCTAssertEqual(ReadingTextSize.standard.formattedBodySize, "15.5 pt")
        XCTAssertEqual(ReadingTextSize(pointOffset: 8).formattedBodySize, "23.5 pt")
        XCTAssertFalse(ReadingTextSize(pointOffset: -2).canDecrement)
        XCTAssertTrue(ReadingTextSize(pointOffset: -2).canIncrement)
        XCTAssertTrue(ReadingTextSize.standard.isStandard)
        XCTAssertFalse(ReadingTextSize(pointOffset: 8).canIncrement)
        XCTAssertTrue(ReadingTextSize(pointOffset: 8).canDecrement)

        XCTAssertEqual(DesignTokens.Settings.initialWidth, 860)
        XCTAssertEqual(DesignTokens.Settings.initialHeight, 620)
        XCTAssertEqual(DesignTokens.Settings.minimumWidth, 780)
        XCTAssertEqual(DesignTokens.Settings.minimumHeight, 540)
        XCTAssertEqual(DesignTokens.Settings.sidebarWidth, 172)
        XCTAssertEqual(DesignTokens.Settings.providerListWidth, 204)
        XCTAssertEqual(DesignTokens.Settings.contentWidth, 640)
        XCTAssertEqual(DesignTokens.Settings.pageHorizontalPadding, 32)
        XCTAssertEqual(DesignTokens.Settings.cardHorizontalPadding, 16)
        XCTAssertEqual(DesignTokens.Settings.cardVerticalPadding, 4)
        XCTAssertEqual(DesignTokens.Settings.rowMinHeight, 42)
        XCTAssertEqual(DesignTokens.Settings.rowVerticalPadding, 9)
        XCTAssertEqual(DesignTokens.Settings.sectionSpacing, 22)

        XCTAssertEqual(DesignTokens.Input.compactWidth, 580)
        XCTAssertEqual(DesignTokens.Input.splitWidth, 800)
        XCTAssertEqual(DesignTokens.Input.splitSourcePaneWidth, 388)
        XCTAssertEqual(DesignTokens.Input.idleMinHeight, 152)
        XCTAssertEqual(DesignTokens.Input.expandedMinHeight, 224)
        XCTAssertEqual(DesignTokens.Input.horizontalInset, 18)

        XCTAssertEqual(DesignTokens.FollowUp.initialSize, NSSize(width: 780, height: 620))
        XCTAssertEqual(DesignTokens.FollowUp.minimumSize, NSSize(width: 480, height: 460))
        XCTAssertEqual(DesignTokens.FollowUp.readingWidth, 600)

        XCTAssertEqual(DesignTokens.Favorites.initialSize, NSSize(width: 880, height: 600))
        XCTAssertEqual(DesignTokens.Favorites.minimumSize, NSSize(width: 720, height: 480))
        XCTAssertEqual(DesignTokens.Favorites.sidebarIdeal, 272)
        XCTAssertEqual(DesignTokens.Favorites.detailMinimum, 440)
        XCTAssertEqual(DesignTokens.Favorites.readingWidth, 560)

        XCTAssertEqual(PanelSizing.proseMaxWidth, 620)
        XCTAssertEqual(PanelSizing.regularVerticalPadding, 16)
        XCTAssertEqual(ScreenAnchor.screenInset, 12)
        XCTAssertEqual(HintBarGeometry.gap, 8)
        XCTAssertEqual(HintBarGeometry.screenInset, 10)
        XCTAssertEqual(TranslationPanelGeometry.selectionGap, 10)
        XCTAssertEqual(TranslationPanelGeometry.mouseOffset, 16)

        var previousTranslationSpacing: CGFloat = 0
        var previousOriginalSpacing: CGFloat = 0
        for textSize in ReadingTextSize.allSteps {
            for base: CGFloat in [11, 12, 13, 13.5, 15.5] {
                XCTAssertGreaterThanOrEqual(
                    DesignTokens.Typography.size(base, textSize: textSize),
                    13,
                    "No scaled typography size may drop below 13pt"
                )
            }
            let translationSpacing = DesignTokens.Typography.lineSpacing(
                DesignTokens.Typography.translationLineSpacing,
                textSize: textSize
            )
            let originalSpacing = DesignTokens.Typography.lineSpacing(
                DesignTokens.Typography.originalLineSpacing,
                textSize: textSize
            )
            XCTAssertGreaterThan(translationSpacing, previousTranslationSpacing)
            XCTAssertGreaterThan(originalSpacing, previousOriginalSpacing)
            previousTranslationSpacing = translationSpacing
            previousOriginalSpacing = originalSpacing
        }
        XCTAssertEqual(
            DesignTokens.Typography.lineSpacing(DesignTokens.Typography.translationLineSpacing, textSize: .standard),
            DesignTokens.Typography.translationLineSpacing,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            DesignTokens.Typography.lineSpacing(DesignTokens.Typography.originalLineSpacing, textSize: .standard),
            DesignTokens.Typography.originalLineSpacing,
            accuracy: 0.0001
        )

        let durations = [
            DesignTokens.Motion.panelAppearDuration,
            DesignTokens.Motion.panelDismissDuration,
            DesignTokens.Motion.discreteHeightDuration,
            DesignTokens.Motion.hintBarAppearDuration,
            DesignTokens.Motion.hintBarDismissDuration,
            DesignTokens.Motion.controlHoverDuration,
            DesignTokens.Motion.controlStateDuration,
            DesignTokens.Motion.panelReplaceDuration,
        ]
        for duration in durations {
            XCTAssertGreaterThanOrEqual(duration, 0.14)
            XCTAssertLessThanOrEqual(duration, 0.20)
        }

        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        XCTAssertNotEqual(
            resolveSRGB(NSColor(DesignTokens.Chrome.background), for: light),
            resolveSRGB(NSColor(DesignTokens.Chrome.background), for: dark)
        )

        for appearance in [light, dark] {
            let surface = resolveSRGB(NSColor(DesignTokens.Chrome.background), for: appearance)
            let primaryAction = resolveSRGB(NSColor(DesignTokens.Brand.primaryAction), for: appearance)
            let primaryActionInk = resolveSRGB(NSColor(DesignTokens.Brand.primaryActionInk), for: appearance)
            XCTAssertGreaterThanOrEqual(
                wcagContrastRatio(primaryActionInk, primaryAction),
                7.0,
                "Primary action label must hit WCAG AAA on primary action fill"
            )

            for ink in [
                DesignTokens.textPrimary,
                DesignTokens.textSecondary,
                DesignTokens.textTertiary,
            ] {
                XCTAssertGreaterThanOrEqual(
                    wcagContrastRatio(resolveSRGB(NSColor(ink), for: appearance), surface),
                    5.4,
                    "Text tokens must maintain >= 5.4:1 contrast on chrome surface"
                )
            }

            for status in [
                DesignTokens.Status.success,
                DesignTokens.Status.warning,
                DesignTokens.Status.danger,
            ] {
                XCTAssertGreaterThanOrEqual(
                    wcagContrastRatio(resolveSRGB(NSColor(status), for: appearance), surface),
                    4.5,
                    "Status tokens must hit WCAG AA on chrome surface"
                )
            }
        }

        XCTAssertEqual(OpticalPanelSurfaceModifier.translucentBarTintOpacity, 0.88)
        let worstBackdropByAppearance: [(NSAppearance, NSColor)] = [
            (light, NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)),
            (dark, NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)),
        ]
        for (appearance, worstBackdrop) in worstBackdropByAppearance {
            let surface = resolveSRGB(NSColor(DesignTokens.Chrome.background), for: appearance)
            let blendedSurface = alphaComposite(
                foreground: surface,
                background: worstBackdrop,
                alpha: OpticalPanelSurfaceModifier.translucentBarTintOpacity
            )
            let secondaryInk = resolveSRGB(NSColor(DesignTokens.textSecondary), for: appearance)
            let primaryInk = resolveSRGB(NSColor(DesignTokens.textPrimary), for: appearance)
            XCTAssertGreaterThanOrEqual(
                wcagContrastRatio(secondaryInk, blendedSurface),
                4.5,
                "HintBar secondary label must maintain WCAG AA >= 4.5:1 even over worst-case backdrop"
            )
            XCTAssertGreaterThanOrEqual(
                wcagContrastRatio(primaryInk, blendedSurface),
                7.0,
                "HintBar primary label must maintain WCAG AAA >= 7.0:1 even over worst-case backdrop"
            )
        }
    }

    func testComposerTextViewResolvesAppearanceColorsAndClipsScrolledTopSliver() throws {
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))

        for appearance in [light, dark] {
            let surface = resolveSRGB(NSColor(DesignTokens.Chrome.background), for: appearance)
            let textInk = OpticalComposerTextView.resolvedTextColor(for: appearance)
            let caretInk = OpticalComposerTextView.resolvedInsertionPointColor(for: appearance)
            let placeholderInk = OpticalComposerTextView.resolvedPlaceholderColor(for: appearance)

            XCTAssertEqual(textInk, resolveSRGB(NSColor(DesignTokens.textPrimary), for: appearance))
            XCTAssertEqual(caretInk, resolveSRGB(NSColor(DesignTokens.Brand.accentInk), for: appearance))
            XCTAssertEqual(placeholderInk, resolveSRGB(NSColor(DesignTokens.textTertiary), for: appearance))
            XCTAssertGreaterThanOrEqual(wcagContrastRatio(textInk, surface), 5.4)
            XCTAssertGreaterThanOrEqual(wcagContrastRatio(caretInk, surface), 5.4)
            XCTAssertGreaterThanOrEqual(wcagContrastRatio(placeholderInk, surface), 5.4)
        }

        let textView = OpticalComposerTextView.makeEditor()
        XCTAssertTrue(textView.clipsToBounds)
        textView.appearance = dark
        textView.applyAppearanceColors()
        XCTAssertEqual(textView.textColor, OpticalComposerTextView.resolvedTextColor(for: dark))
        XCTAssertEqual(textView.insertionPointColor, OpticalComposerTextView.resolvedInsertionPointColor(for: dark))
        XCTAssertEqual(
            textView.placeholderAttributes[.foregroundColor] as? NSColor,
            OpticalComposerTextView.resolvedPlaceholderColor(for: dark)
        )

        let lineRect = NSRect(x: 0, y: 80.5, width: 320, height: 22)
        XCTAssertNil(
            OpticalComposerTextView.topEdgeClipY(
                visibleMinY: 0,
                textContainerOriginY: 2,
                lineFragmentRect: NSRect(x: 0, y: 0, width: 320, height: 22),
                lineGlyphMaxY: 17
            ),
            "Unscrolled top line is never clipped"
        )
        XCTAssertEqual(
            OpticalComposerTextView.topEdgeClipY(
                visibleMinY: 97,
                textContainerOriginY: 2,
                lineFragmentRect: lineRect,
                lineGlyphMaxY: 97.5
            ),
            100,
            "Stray <=3pt bottom glyph sliver of scrolled-above line is clipped before next line"
        )
        XCTAssertNil(
            OpticalComposerTextView.topEdgeClipY(
                visibleMinY: 90,
                textContainerOriginY: 2,
                lineFragmentRect: lineRect,
                lineGlyphMaxY: 97.5
            ),
            "Partially visible scrolled line exceeding 3pt keeps smooth scrolling"
        )
    }

    private func resolveSRGB(_ color: NSColor, for appearance: NSAppearance) -> NSColor {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }

    private func alphaComposite(foreground: NSColor, background: NSColor, alpha: Double) -> NSColor {
        let fg = foreground.usingColorSpace(.sRGB) ?? foreground
        let bg = background.usingColorSpace(.sRGB) ?? background
        let a = CGFloat(alpha)
        return NSColor(
            srgbRed: a * fg.redComponent + (1 - a) * bg.redComponent,
            green: a * fg.greenComponent + (1 - a) * bg.greenComponent,
            blue: a * fg.blueComponent + (1 - a) * bg.blueComponent,
            alpha: 1
        )
    }

    private func wcagContrastRatio(_ lhs: NSColor, _ rhs: NSColor) -> Double {
        let l1 = relativeLuminance(lhs)
        let l2 = relativeLuminance(rhs)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func relativeLuminance(_ color: NSColor) -> Double {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        func linearize(_ channel: CGFloat) -> Double {
            let value = Double(channel)
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(srgb.redComponent)
            + 0.7152 * linearize(srgb.greenComponent)
            + 0.0722 * linearize(srgb.blueComponent)
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }
}
