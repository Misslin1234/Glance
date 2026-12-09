import CoreGraphics
import Foundation

struct FollowUpSourcePresentation: Equatable, Sendable {
    enum Placement: Equatable, Sendable {
        case hidden
        case stickyTopStrip(expanded: Bool)
        case leftDrawer(width: CGFloat)
    }

    let placement: Placement
    let toggleButtonTitle: String
    let toggleButtonHelp: String
    let toggleIconName: String

    init(windowWidth: CGFloat, isSourceOpen: Bool, isStripExpanded: Bool) {
        let isWide = windowWidth >= DesignTokens.FollowUp.wideLayoutBreakpoint
        if !isSourceOpen {
            placement = .hidden
            toggleButtonTitle = "查看原文"
            toggleButtonHelp = "展开或收起完整原文（不打断当前阅读位置）"
            toggleIconName = isWide ? "sidebar.left" : "doc.plaintext"
        } else if isWide {
            placement = .leftDrawer(width: DesignTokens.FollowUp.sourceDrawerWidth)
            toggleButtonTitle = "收起原文"
            toggleButtonHelp = "收起左侧原文抽屉"
            toggleIconName = "sidebar.left"
        } else {
            placement = .stickyTopStrip(expanded: isStripExpanded)
            toggleButtonTitle = "收起原文"
            toggleButtonHelp = "收起顶部原文条"
            toggleIconName = "chevron.up"
        }
    }

    static func windowTopicTitle(
        from originalText: String,
        maxCharacters: Int = DesignTokens.FollowUp.topicTitleMaxCharacters
    ) -> String {
        let collapsed = originalText
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "解释追问" }
        let limit = max(1, maxCharacters)
        guard collapsed.count > limit else { return "追问 · \(collapsed)" }
        let snippet = String(collapsed.prefix(limit)).trimmingCharacters(in: .whitespaces)
        return "追问 · \(snippet)…"
    }
}

enum FollowUpTailRoomPolicy {
    static func canReleaseTailRoom(
        hasLatestAnswer: Bool,
        positionedMatches: Bool,
        isStreaming: Bool,
        isAnimatingScroll: Bool,
        latestMinY: CGFloat,
        viewportHeight: CGFloat
    ) -> Bool {
        hasLatestAnswer
            && positionedMatches
            && !isStreaming
            && !isAnimatingScroll
            && latestMinY > viewportHeight
    }

    static func height(
        turnCount: Int,
        isStreaming: Bool,
        latestMinY: CGFloat,
        latestHeight: CGFloat,
        contentBeforeLatestHeight: CGFloat?,
        viewportHeight: CGFloat,
        chromeOverhead: CGFloat,
        positionedAnswerIDMatches: Bool,
        isTailRoomRequired: Bool
    ) -> CGFloat {
        guard turnCount > 0, isTailRoomRequired else { return 0 }
        let anchorRoom = max(0, viewportHeight - chromeOverhead - latestHeight)
        guard anchorRoom > 0 else { return 0 }
        if let contentBeforeLatestHeight, contentBeforeLatestHeight <= anchorRoom { return 0 }
        if canReleaseTailRoom(
            hasLatestAnswer: true,
            positionedMatches: positionedAnswerIDMatches,
            isStreaming: isStreaming,
            isAnimatingScroll: false,
            latestMinY: latestMinY,
            viewportHeight: viewportHeight
        ) {
            return 0
        }
        return anchorRoom
    }
}
