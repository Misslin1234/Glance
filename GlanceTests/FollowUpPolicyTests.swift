import XCTest
@testable import Glance

final class FollowUpPolicyTests: XCTestCase {
    func testSourcePresentationHiddenUsesAdaptiveIcons() {
        let wide = FollowUpSourcePresentation(
            windowWidth: DesignTokens.FollowUp.wideLayoutBreakpoint,
            isSourceOpen: false,
            isStripExpanded: false
        )
        XCTAssertEqual(wide.placement, .hidden)
        XCTAssertEqual(wide.toggleButtonTitle, "查看原文")
        XCTAssertEqual(wide.toggleIconName, "sidebar.left")

        let narrow = FollowUpSourcePresentation(
            windowWidth: DesignTokens.FollowUp.wideLayoutBreakpoint - 1,
            isSourceOpen: false,
            isStripExpanded: true
        )
        XCTAssertEqual(narrow.placement, .hidden)
        XCTAssertEqual(narrow.toggleButtonTitle, "查看原文")
        XCTAssertEqual(narrow.toggleIconName, "doc.plaintext")
    }

    func testSourcePresentationSwitchesBetweenStickyStripAndLeftDrawerAtBreakpoint() {
        let narrowCollapsed = FollowUpSourcePresentation(
            windowWidth: DesignTokens.FollowUp.wideLayoutBreakpoint - 0.5,
            isSourceOpen: true,
            isStripExpanded: false
        )
        XCTAssertEqual(narrowCollapsed.placement, .stickyTopStrip(expanded: false))
        XCTAssertEqual(narrowCollapsed.toggleButtonTitle, "收起原文")
        XCTAssertEqual(narrowCollapsed.toggleIconName, "chevron.up")

        let narrowExpanded = FollowUpSourcePresentation(
            windowWidth: DesignTokens.FollowUp.minimumSize.width,
            isSourceOpen: true,
            isStripExpanded: true
        )
        XCTAssertEqual(narrowExpanded.placement, .stickyTopStrip(expanded: true))
        XCTAssertEqual(narrowExpanded.toggleButtonTitle, "收起原文")
        XCTAssertEqual(narrowExpanded.toggleIconName, "chevron.up")

        let wideAtBreakpoint = FollowUpSourcePresentation(
            windowWidth: DesignTokens.FollowUp.wideLayoutBreakpoint,
            isSourceOpen: true,
            isStripExpanded: false
        )
        XCTAssertEqual(wideAtBreakpoint.placement, .leftDrawer(width: DesignTokens.FollowUp.sourceDrawerWidth))
        XCTAssertEqual(wideAtBreakpoint.toggleButtonTitle, "收起原文")
        XCTAssertEqual(wideAtBreakpoint.toggleIconName, "sidebar.left")
    }

    func testWindowTopicTitleCollapsesWhitespaceTruncatesAndFallsBack() {
        XCTAssertEqual(FollowUpSourcePresentation.windowTopicTitle(from: ""), "解释追问")
        XCTAssertEqual(FollowUpSourcePresentation.windowTopicTitle(from: "   \n\t  "), "解释追问")
        XCTAssertEqual(FollowUpSourcePresentation.windowTopicTitle(from: "closure"), "追问 · closure")
        XCTAssertEqual(
            FollowUpSourcePresentation.windowTopicTitle(from: "  var\tcount = 0\n\nlet x = 1  "),
            "追问 · var count = 0 let x =…"
        )
        XCTAssertEqual(
            FollowUpSourcePresentation.windowTopicTitle(from: "  let\tvalue\n=\n42  "),
            "追问 · let value = 42"
        )

        let exactLimit = String(repeating: "a", count: DesignTokens.FollowUp.topicTitleMaxCharacters)
        XCTAssertEqual(
            FollowUpSourcePresentation.windowTopicTitle(from: exactLimit),
            "追问 · \(exactLimit)"
        )

        let overLimit = exactLimit + "b"
        XCTAssertEqual(
            FollowUpSourcePresentation.windowTopicTitle(from: overLimit),
            "追问 · \(exactLimit)…"
        )

        XCTAssertEqual(
            FollowUpSourcePresentation.windowTopicTitle(from: "hello world next", maxCharacters: 6),
            "追问 · hello…"
        )
    }

    func testTailRoomPolicyReturnsZeroWhenIdleOrShortConversationFitsViewport() {
        XCTAssertEqual(
            FollowUpTailRoomPolicy.height(
                turnCount: 0,
                isStreaming: false,
                latestMinY: 0,
                latestHeight: 0,
                contentBeforeLatestHeight: 2_000,
                viewportHeight: 500,
                chromeOverhead: 52,
                positionedAnswerIDMatches: false,
                isTailRoomRequired: true
            ),
            0
        )

        XCTAssertEqual(
            FollowUpTailRoomPolicy.height(
                turnCount: 1,
                isStreaming: false,
                latestMinY: 160,
                latestHeight: 120,
                contentBeforeLatestHeight: 180,
                viewportHeight: 500,
                chromeOverhead: 52,
                positionedAnswerIDMatches: false,
                isTailRoomRequired: true
            ),
            0
        )

        XCTAssertEqual(
            FollowUpTailRoomPolicy.height(
                turnCount: 1,
                isStreaming: false,
                latestMinY: 0,
                latestHeight: 120,
                contentBeforeLatestHeight: 328,
                viewportHeight: 500,
                chromeOverhead: 52,
                positionedAnswerIDMatches: false,
                isTailRoomRequired: true
            ),
            0
        )
    }

    func testTailRoomPolicyAlignsNewTurnAfterLongExplanationAndReleasesAfterScrollUp() {
        let anchorRoom = FollowUpTailRoomPolicy.height(
            turnCount: 1,
            isStreaming: true,
            latestMinY: 0,
            latestHeight: 120,
            contentBeforeLatestHeight: 1_200,
            viewportHeight: 500,
            chromeOverhead: 52,
            positionedAnswerIDMatches: true,
            isTailRoomRequired: true
        )
        XCTAssertEqual(anchorRoom, 328)

        XCTAssertEqual(
            FollowUpTailRoomPolicy.height(
                turnCount: 1,
                isStreaming: true,
                latestMinY: 620,
                latestHeight: 120,
                contentBeforeLatestHeight: 1_200,
                viewportHeight: 500,
                chromeOverhead: 52,
                positionedAnswerIDMatches: true,
                isTailRoomRequired: true
            ),
            328
        )

        XCTAssertEqual(
            FollowUpTailRoomPolicy.height(
                turnCount: 1,
                isStreaming: false,
                latestMinY: 620,
                latestHeight: 120,
                contentBeforeLatestHeight: 1_200,
                viewportHeight: 500,
                chromeOverhead: 52,
                positionedAnswerIDMatches: true,
                isTailRoomRequired: true
            ),
            0
        )

        XCTAssertEqual(
            FollowUpTailRoomPolicy.height(
                turnCount: 2,
                isStreaming: false,
                latestMinY: 0,
                latestHeight: 120,
                contentBeforeLatestHeight: 1_200,
                viewportHeight: 500,
                chromeOverhead: 52,
                positionedAnswerIDMatches: false,
                isTailRoomRequired: false
            ),
            0
        )

        XCTAssertEqual(
            FollowUpTailRoomPolicy.height(
                turnCount: 1,
                isStreaming: false,
                latestMinY: 0,
                latestHeight: 700,
                contentBeforeLatestHeight: 1_200,
                viewportHeight: 500,
                chromeOverhead: 52,
                positionedAnswerIDMatches: false,
                isTailRoomRequired: true
            ),
            0
        )
    }

    func testTailRoomPolicyKeepsAnchorRoomWhenUnmeasuredAndChecksReleasePredicate() {
        XCTAssertEqual(
            FollowUpTailRoomPolicy.height(
                turnCount: 1,
                isStreaming: false,
                latestMinY: 0,
                latestHeight: 120,
                contentBeforeLatestHeight: nil,
                viewportHeight: 500,
                chromeOverhead: 52,
                positionedAnswerIDMatches: false,
                isTailRoomRequired: true
            ),
            328,
            "Unmeasured initial explanation height must keep anchor room"
        )

        XCTAssertTrue(
            FollowUpTailRoomPolicy.canReleaseTailRoom(
                hasLatestAnswer: true,
                positionedMatches: true,
                isStreaming: false,
                isAnimatingScroll: false,
                latestMinY: 501,
                viewportHeight: 500
            )
        )
        XCTAssertFalse(
            FollowUpTailRoomPolicy.canReleaseTailRoom(
                hasLatestAnswer: false,
                positionedMatches: true,
                isStreaming: false,
                isAnimatingScroll: false,
                latestMinY: 600,
                viewportHeight: 500
            )
        )
        XCTAssertFalse(
            FollowUpTailRoomPolicy.canReleaseTailRoom(
                hasLatestAnswer: true,
                positionedMatches: false,
                isStreaming: false,
                isAnimatingScroll: false,
                latestMinY: 600,
                viewportHeight: 500
            )
        )
        XCTAssertFalse(
            FollowUpTailRoomPolicy.canReleaseTailRoom(
                hasLatestAnswer: true,
                positionedMatches: true,
                isStreaming: true,
                isAnimatingScroll: false,
                latestMinY: 600,
                viewportHeight: 500
            )
        )
        XCTAssertFalse(
            FollowUpTailRoomPolicy.canReleaseTailRoom(
                hasLatestAnswer: true,
                positionedMatches: true,
                isStreaming: false,
                isAnimatingScroll: true,
                latestMinY: 600,
                viewportHeight: 500
            )
        )
        XCTAssertFalse(
            FollowUpTailRoomPolicy.canReleaseTailRoom(
                hasLatestAnswer: true,
                positionedMatches: true,
                isStreaming: false,
                isAnimatingScroll: false,
                latestMinY: 500,
                viewportHeight: 500
            )
        )
    }

    @MainActor
    func testScopedAndSingleCopyStatesAutoReset() async throws {
        let single = PanelCopyState(duration: .milliseconds(60))
        XCTAssertFalse(single.isCopied)
        single.flash()
        XCTAssertTrue(single.isCopied)
        await waitUntil { !single.isCopied }
        XCTAssertFalse(single.isCopied)

        let scoped = PanelScopedCopyState<UUID>(duration: .milliseconds(60))
        let first = UUID()
        let second = UUID()
        scoped.flash(first)
        XCTAssertTrue(scoped.isCopied(first))
        XCTAssertFalse(scoped.isCopied(second))
        scoped.flash(second)
        XCTAssertFalse(scoped.isCopied(first))
        XCTAssertTrue(scoped.isCopied(second))
        await waitUntil { !scoped.isCopied(second) }
        XCTAssertNil(scoped.copiedID)
    }
}
