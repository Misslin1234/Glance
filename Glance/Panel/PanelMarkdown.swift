import AppKit
import Foundation
import os
import SwiftUI

enum StreamingRenderState: Equatable, Hashable, Sendable {
    case settled
    case streaming

    var bodyForegroundColor: Color {
        switch self {
        case .settled: DesignTokens.textPrimary
        case .streaming: DesignTokens.textStreaming
        }
    }
}

enum PanelMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, content: String)
    case paragraph(content: String)
    case codeBlock(language: String?, code: String)
    case blockquote(content: String)
    case listItem(marker: String, isBullet: Bool, level: Int, content: String)
}

enum PanelMarkdown {
    static let inlineCodeThinSpace = "\u{202F}"
    static let inlineCacheCapacity = 256

    static func sanitizedCopiedText(_ text: String) -> String {
        guard text.contains(inlineCodeThinSpace) || text.contains(DesignTokens.Typography.cjkThinSpace) else {
            return text
        }
        return text
            .replacingOccurrences(of: inlineCodeThinSpace, with: "")
            .replacingOccurrences(of: DesignTokens.Typography.cjkThinSpace, with: "")
    }

    enum Style: Equatable, Hashable, Sendable {
        case standard
        case explanation
    }

    private struct InlineCacheKey: Hashable, Sendable {
        let content: String
        let style: Style
        let fontScale: CGFloat
    }

    private struct StreamingPrefixState: Sendable {
        let style: Style
        let fontScale: CGFloat
        let prefix: String
        let attributed: AttributedString
    }

    private static let inlineCache = OSAllocatedUnfairLock(
        initialState: LRUCache<InlineCacheKey, AttributedString>(capacity: inlineCacheCapacity)
    )
    private static let streamingPrefixCache = OSAllocatedUnfairLock<StreamingPrefixState?>(initialState: nil)
    private static let previewCache = OSAllocatedUnfairLock(
        initialState: LRUCache<String, String>(capacity: 256)
    )

    static var inlineCacheCount: Int {
        inlineCache.withLock { $0.count }
    }

    static func containsCachedInline(_ content: String, style: Style = .standard, fontScale: CGFloat = 1) -> Bool {
        inlineCache.withLock { $0.contains(InlineCacheKey(content: content, style: style, fontScale: fontScale)) }
    }

    static func resetInlineCache() {
        inlineCache.withLock { $0.removeAll() }
        streamingPrefixCache.withLock { $0 = nil }
        previewCache.withLock { $0.removeAll() }
    }

    private struct ActiveFence {
        let marker: Character
        let count: Int
    }

    private enum FenceTransition {
        case none
        case opened(language: String?)
        case closed
    }

    private static func fenceTransition(for line: String, activeFence: inout ActiveFence?) -> FenceTransition {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let marker = trimmed.first, marker == "`" || marker == "~" else { return .none }
        let fencePrefix = trimmed.prefix(while: { $0 == marker })
        guard fencePrefix.count >= 3 else { return .none }
        let info = trimmed.dropFirst(fencePrefix.count).trimmingCharacters(in: .whitespaces)
        if marker == "`", info.contains("`") { return .none }
        let language = info.isEmpty ? nil : info
        if activeFence == nil {
            activeFence = ActiveFence(marker: marker, count: fencePrefix.count)
            return .opened(language: language)
        }
        if let active = activeFence, active.marker == marker, fencePrefix.count >= active.count, language == nil {
            activeFence = nil
            return .closed
        }
        return .none
    }

    private static let blockPrefixRegex = try! NSRegularExpression(
        pattern: #"^\s{0,3}(#{1,6}\s+|>\s*|[-*+]\s+|\d+[.)]\s+)"#
    )

    static func previewText(_ text: String, maxCharacters: Int = 240) -> String {
        let prefix = text.count > maxCharacters ? String(text.prefix(maxCharacters)) : text
        if let cached = previewCache.withLock({ $0.get(prefix) }) { return cached }
        let rendered = spokenText(prefix)
        previewCache.withLock { $0.put(rendered, for: prefix) }
        return rendered
    }

    static func spokenText(_ text: String) -> String {
        var activeFence: ActiveFence?
        var lines: [String] = []
        for raw in MarkdownProse.splitLines(text).map(String.init) {
            guard case .none = fenceTransition(for: raw, activeFence: &activeFence),
                  activeFence == nil else { continue }
            let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            let line = blockPrefixRegex
                .stringByReplacingMatches(in: raw, range: range, withTemplate: "")
                .replacingOccurrences(of: "~~", with: "")
            lines.append(String(parseInlineRaw(line).characters))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func blocks(from text: String) -> [PanelMarkdownBlock] {
        var result: [PanelMarkdownBlock] = []
        var activeFence: ActiveFence?
        var activeCodeLanguage: String?
        var codeLines: [String] = []
        var paragraphLines: [String] = []
        var quoteLines: [String] = []

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            result.append(.paragraph(content: paragraphLines.joined(separator: "\n")))
            paragraphLines.removeAll()
        }

        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            result.append(.blockquote(content: quoteLines.joined(separator: "\n")))
            quoteLines.removeAll()
        }

        func flushCode() {
            result.append(.codeBlock(language: activeCodeLanguage, code: codeLines.joined(separator: "\n")))
            activeFence = nil
            activeCodeLanguage = nil
            codeLines.removeAll()
        }

        for line in MarkdownProse.splitLines(text).map(String.init) {
            switch fenceTransition(for: line, activeFence: &activeFence) {
            case .opened(let language):
                flushParagraph()
                flushQuote()
                activeCodeLanguage = language
                codeLines.removeAll()
                continue
            case .closed:
                flushCode()
                continue
            case .none:
                break
            }

            if activeFence != nil {
                codeLines.append(line)
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flushParagraph()
                flushQuote()
                continue
            }
            if let heading = parseHeading(line) {
                flushParagraph()
                flushQuote()
                result.append(.heading(level: heading.level, content: heading.content))
                continue
            }
            if line.hasPrefix(">") {
                flushParagraph()
                quoteLines.append(String(line.dropFirst().drop(while: { $0 == " " })))
                continue
            }
            if let item = parseListItem(line) {
                flushParagraph()
                flushQuote()
                result.append(.listItem(marker: item.marker, isBullet: item.marker == "•", level: item.level, content: item.content))
                continue
            }
            flushQuote()
            paragraphLines.append(line)
        }

        if activeFence != nil { flushCode() }
        flushParagraph()
        flushQuote()
        return result
    }

    static func inlineParsed(
        _ content: String,
        style: Style = .standard,
        fontScale: CGFloat = 1,
        cachesResult: Bool = true
    ) -> AttributedString {
        guard cachesResult else {
            return parseInlineUncached(content, style: style, fontScale: fontScale)
        }
        let key = InlineCacheKey(content: content, style: style, fontScale: fontScale)
        if let cached = inlineCache.withLock({ $0.get(key) }) { return cached }
        let parsed = parseInlineUncached(content, style: style, fontScale: fontScale)
        inlineCache.withLock { $0.put(parsed, for: key) }
        return parsed
    }

    static func inlineParsedStreaming(
        _ content: String,
        style: Style = .standard,
        fontScale: CGFloat = 1
    ) -> AttributedString {
        guard content.count >= 180 else {
            return parseInlineUncached(content, style: style, fontScale: fontScale)
        }
        let cached = streamingPrefixCache.withLock { state -> StreamingPrefixState? in
            guard let state,
                  state.style == style,
                  state.fontScale == fontScale,
                  content.hasPrefix(state.prefix) else { return nil }
            return state
        }
        var stablePrefix = cached?.prefix ?? ""
        var stableAttributed = cached?.attributed ?? AttributedString()
        let remainder = content[stablePrefix.endIndex...]

        if let splitIndex = lastSafeStreamingSplit(in: remainder) {
            let promotable = String(remainder[..<splitIndex])
            if !promotable.isEmpty {
                let parsedDelta = parseInlineUncached(promotable, style: style, fontScale: fontScale)
                appendStreamingChunk(
                    parsedDelta,
                    rawText: promotable,
                    previousRaw: stablePrefix,
                    into: &stableAttributed
                )
                stablePrefix += promotable
                let cachedPrefix = stablePrefix
                let cachedAttributed = stableAttributed
                streamingPrefixCache.withLock {
                    $0 = StreamingPrefixState(
                        style: style,
                        fontScale: fontScale,
                        prefix: cachedPrefix,
                        attributed: cachedAttributed
                    )
                }
            }
        }

        let tail = String(content[stablePrefix.endIndex...])
        guard !tail.isEmpty else { return stableAttributed }
        var combined = stableAttributed
        let parsedTail = parseInlineUncached(tail, style: style, fontScale: fontScale)
        appendStreamingChunk(parsedTail, rawText: tail, previousRaw: stablePrefix, into: &combined)
        return combined
    }

    private static func appendStreamingChunk(
        _ chunk: AttributedString,
        rawText: String,
        previousRaw: String,
        into target: inout AttributedString
    ) {
        if let prev = previousRaw.unicodeScalars.last,
           let next = rawText.unicodeScalars.first,
           DesignTokens.Typography.needsCJKSpacing(between: prev, and: next) {
            target.append(AttributedString(DesignTokens.Typography.cjkThinSpace))
        }
        target.append(chunk)
    }

    private static func lastSafeStreamingSplit(in remainder: Substring) -> String.Index? {
        var lastCandidate: String.Index?
        var index = remainder.startIndex
        while index < remainder.endIndex {
            let ch = remainder[index]
            let next = remainder.index(after: index)
            if ch == "\n" || ch == "。" || ch == "！" || ch == "？" {
                lastCandidate = next
            } else if (ch == "." || ch == "!" || ch == "?"),
                      next < remainder.endIndex,
                      remainder[next] == " " {
                lastCandidate = remainder.index(after: next)
            }
            index = next
        }
        guard let split = lastCandidate else { return nil }
        let slice = remainder[..<split]
        return isSafeStreamingSegment(slice) ? split : nil
    }

    private static func isSafeStreamingSegment(_ slice: Substring) -> Bool {
        if slice.contains("[") || slice.contains("]") || slice.contains("_") || slice.contains("~") {
            return false
        }
        var inBackticks = 0
        var openStrong = false
        var cursor = slice.startIndex
        while cursor < slice.endIndex {
            let ch = slice[cursor]
            if ch == "`" {
                let runEnd = slice[cursor...].prefix(while: { $0 == "`" }).endIndex
                let count = slice.distance(from: cursor, to: runEnd)
                if inBackticks == 0 { inBackticks = count }
                else if inBackticks == count { inBackticks = 0 }
                cursor = runEnd
                continue
            }
            if inBackticks == 0, ch == "*" {
                let runEnd = slice[cursor...].prefix(while: { $0 == "*" }).endIndex
                let count = slice.distance(from: cursor, to: runEnd)
                guard count == 2 else { return false }
                openStrong.toggle()
                cursor = runEnd
                continue
            }
            cursor = slice.index(after: cursor)
        }
        return inBackticks == 0 && !openStrong
    }

    static func inlineCodeFontSize(scale: CGFloat) -> CGFloat {
        max(14 * scale, DesignTokens.Typography.chromeFloor)
    }

    static func fencedCodeFontSize(scale: CGFloat) -> CGFloat {
        max(DesignTokens.Typography.bodyControl * scale, DesignTokens.Typography.chromeFloor)
    }

    private static func parseInlineRaw(_ content: String) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        return (try? AttributedString(markdown: closeUnpairedInlineDelimiters(content), options: options))
            ?? AttributedString(content)
    }

    private static func parseInlineUncached(_ content: String, style: Style, fontScale: CGFloat) -> AttributedString {
        let parsed = parseInlineRaw(content)
        var styled = AttributedString()
        let codeSize = inlineCodeFontSize(scale: fontScale)
        let strongSize = max(DesignTokens.Typography.bodyReading * fontScale, DesignTokens.Typography.chromeFloor)
        var previousNonCodeLastScalar: Unicode.Scalar?

        for run in parsed.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                previousNonCodeLastScalar = nil
                var padded = AttributedString(inlineCodeThinSpace)
                padded.append(AttributedString(parsed[run.range]))
                padded.append(AttributedString(inlineCodeThinSpace))
                padded.inlinePresentationIntent = run.inlinePresentationIntent
                padded.font = .system(size: codeSize, design: .monospaced)
                padded.swiftUI.backgroundColor = DesignTokens.Panel.codeBackground
                styled.append(padded)
            } else {
                let rawText = String(parsed[run.range].characters)
                if let prev = previousNonCodeLastScalar,
                   let first = rawText.unicodeScalars.first,
                   DesignTokens.Typography.needsCJKSpacing(between: prev, and: first) {
                    styled.append(AttributedString(DesignTokens.Typography.cjkThinSpace))
                }
                let spacedText = DesignTokens.Typography.cjkSpaced(rawText)
                var segment = AttributedString(spacedText, attributes: run.attributes)
                if style == .explanation, run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                    segment.font = .system(size: strongSize, weight: .semibold)
                }
                styled.append(segment)
                previousNonCodeLastScalar = rawText.unicodeScalars.last
            }
        }
        return styled
    }

    private static func closeUnpairedInlineDelimiters(_ content: String) -> String {
        var index = content.startIndex
        var hasUnclosedStrong = false
        var unclosedCodeBackticks = 0

        while index < content.endIndex {
            let char = content[index]
            if char == "\\" {
                index = content.index(after: index)
                if index < content.endIndex { index = content.index(after: index) }
                continue
            }
            if char == "`" {
                let tickEnd = content[index...].prefix(while: { $0 == "`" }).endIndex
                let tickCount = content.distance(from: index, to: tickEnd)
                if let closeEnd = matchingBacktickRunEnd(in: content, from: tickEnd, count: tickCount) {
                    index = closeEnd
                } else {
                    unclosedCodeBackticks = tickCount
                    break
                }
                continue
            }
            if char == "*" {
                let starEnd = content[index...].prefix(while: { $0 == "*" }).endIndex
                if (content.distance(from: index, to: starEnd) / 2) % 2 == 1 {
                    hasUnclosedStrong.toggle()
                }
                index = starEnd
                continue
            }
            index = content.index(after: index)
        }

        var result = content
        if unclosedCodeBackticks > 0 {
            if result.last == "`" { result.append(" ") }
            result.append(String(repeating: "`", count: unclosedCodeBackticks))
        }
        if hasUnclosedStrong { result.append("**") }
        return result
    }

    private static func matchingBacktickRunEnd(in content: String, from start: String.Index, count: Int) -> String.Index? {
        var cursor = start
        while cursor < content.endIndex {
            if content[cursor] == "`" {
                let runEnd = content[cursor...].prefix(while: { $0 == "`" }).endIndex
                if content.distance(from: cursor, to: runEnd) == count { return runEnd }
                cursor = runEnd
            } else {
                cursor = content.index(after: cursor)
            }
        }
        return nil
    }

    private static func parseHeading(_ line: String) -> (level: Int, content: String)? {
        let level = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
        return (level, String(line.dropFirst(level + 1)))
    }

    private static func parseListItem(_ line: String) -> (marker: String, content: String, level: Int)? {
        let spaces = line.prefix(while: { $0 == " " }).count
        let rest = line.dropFirst(spaces)
        let level = spaces / 2
        if let marker = rest.first, "-*+".contains(marker), rest.dropFirst().first == " " {
            return ("•", String(rest.dropFirst(2)), level)
        }
        let digits = rest.prefix(while: { $0.isNumber })
        guard !digits.isEmpty else { return nil }
        let after = rest.dropFirst(digits.count)
        guard let delimiter = after.first, ".)".contains(delimiter), after.dropFirst().first == " " else { return nil }
        return ("\(digits)\(delimiter)", String(after.dropFirst(2)), level)
    }

    static func headingFont(level: Int, scale: CGFloat) -> Font {
        let offset: CGFloat = switch level {
        case 1: DesignTokens.Typography.heading1Offset
        case 2: DesignTokens.Typography.heading2Offset
        default: 0
        }
        return .system(size: max(DesignTokens.Typography.bodyReading * scale + offset, DesignTokens.Typography.chromeFloor), weight: .semibold)
    }
}

struct PanelMarkdownText: View, Equatable {
    let text: String
    let fontScale: CGFloat
    let style: PanelMarkdown.Style
    var streamingState: StreamingRenderState = .settled
    var reduceMotion: Bool = false
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast

    var body: some View {
        let parsedBlocks = PanelMarkdown.blocks(from: text)
        Group {
            if parsedBlocks.count == 1, case .paragraph(let content) = parsedBlocks[0] {
                let rendered = streamingState == .streaming
                    ? PanelMarkdown.inlineParsedStreaming(content, style: style, fontScale: fontScale)
                    : PanelMarkdown.inlineParsed(content, style: style, fontScale: fontScale, cachesResult: true)
                Text(rendered)
                    .foregroundStyle(streamingState.bodyForegroundColor)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(parsedBlocks.enumerated()), id: \.offset) { index, block in
                        let isVolatileTail = streamingState == .streaming && index == parsedBlocks.count - 1
                        PanelMarkdownBlockRow(
                            block: block,
                            isFirst: index == 0,
                            streamingState: streamingState,
                            cachesInline: !isVolatileTail,
                            fontScale: fontScale,
                            style: style,
                            colorScheme: colorScheme,
                            contrast: contrast
                        )
                        .equatable()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(
            DesignTokens.Motion.easeOut(0.18, reduceMotion: reduceMotion),
            value: streamingState
        )
    }
}

struct PanelMarkdownBlockRow: View, Equatable {
    let block: PanelMarkdownBlock
    let isFirst: Bool
    var streamingState: StreamingRenderState = .settled
    var cachesInline: Bool = true
    let fontScale: CGFloat
    let style: PanelMarkdown.Style
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast

    var body: some View {
        let inkColor = streamingState.bodyForegroundColor
        switch block {
        case .heading(let level, let content):
            Text(PanelMarkdown.inlineParsed(content, style: .standard, fontScale: fontScale, cachesResult: cachesInline))
                .font(PanelMarkdown.headingFont(level: level, scale: fontScale))
                .tracking(level == 1 ? -0.27 : -0.15)
                .foregroundStyle(inkColor)
                .padding(.top, isFirst ? 0 : DesignTokens.Typography.headingSpacingBefore)
                .fixedSize(horizontal: false, vertical: true)

        case .paragraph(let content):
            Text(PanelMarkdown.inlineParsed(content, style: style, fontScale: fontScale, cachesResult: cachesInline))
                .foregroundStyle(inkColor)
                .fixedSize(horizontal: false, vertical: true)

        case .codeBlock(let language, let code):
            MarkdownCodeCardView(
                language: language,
                code: code,
                streamingState: streamingState,
                fontSize: PanelMarkdown.fencedCodeFontSize(scale: fontScale)
            )

        case .blockquote(let content):
            Text(PanelMarkdown.inlineParsed(content, style: style, fontScale: fontScale, cachesResult: cachesInline))
                .foregroundStyle(streamingState == .streaming ? DesignTokens.textStreaming : DesignTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 2)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                        .fill(DesignTokens.Chrome.quoteRule)
                        .frame(width: 1.5)
                        .allowsHitTesting(false)
                }

        case .listItem(let marker, let isBullet, let level, let content):
            listItemRow(marker: marker, isBullet: isBullet, content: content, inkColor: inkColor)
                .padding(.leading, CGFloat(min(level, 4)) * 14)
        }
    }

    @ViewBuilder
    private func listItemRow(marker: String, isBullet: Bool, content: String, inkColor: Color) -> some View {
        let bodyText = Text(PanelMarkdown.inlineParsed(content, style: style, fontScale: fontScale, cachesResult: cachesInline))
            .foregroundStyle(inkColor)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

        if isBullet {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(DesignTokens.textTertiary.opacity(0.65))
                    .frame(width: 4, height: 4)
                    .padding(.top, max(7.5, 9 * fontScale))
                bodyText
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .font(DesignTokens.Typography.monoMetaFont(
                        size: max(12.5 * fontScale, DesignTokens.Typography.monoMeta),
                        weight: .regular
                    ))
                    .foregroundStyle(DesignTokens.textTertiary)
                    .frame(minWidth: 18, alignment: .trailing)
                bodyText
            }
        }
    }
}

private struct MarkdownCodeCardView: View {
    let language: String?
    let code: String
    let streamingState: StreamingRenderState
    let fontSize: CGFloat

    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.glanceReduceMotionOverride) private var reduceMotionOverride
    @State private var copyState = PanelCopyState(duration: .seconds(1.4))

    private var reduceMotion: Bool {
        DesignTokens.Motion.shouldReduceMotion(override: reduceMotionOverride, environment: envReduceMotion)
    }

    var body: some View {
        let copied = copyState.isCopied
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text((language ?? "代码").uppercased())
                    .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                    .tracking(0.5)
                    .foregroundStyle(DesignTokens.textTertiary)
                Spacer(minLength: 0)
                PanelControlButton {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copyState.flash()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5, weight: .medium))
                        PanelStableSlotText(
                            text: copied ? "已复制" : "复制代码",
                            candidates: ["复制代码", "已复制"],
                            alignment: .center,
                            reduceMotion: reduceMotion
                        )
                        .font(.system(size: DesignTokens.Typography.meta, weight: .medium))
                    }
                    .foregroundStyle(copied ? DesignTokens.Brand.accentInk : DesignTokens.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                }
                .accessibilityLabel(copied ? "已复制代码" : "复制代码")
            }
            .padding(.horizontal, DesignTokens.Spacing.medium)
            .padding(.vertical, 5)

            OpticalDivider()

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: fontSize, design: .monospaced))
                    .lineSpacing(DesignTokens.Typography.lineSpacing(3.5, scale: fontSize / DesignTokens.Typography.bodyControl))
                    .foregroundStyle(streamingState.bodyForegroundColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, DesignTokens.Spacing.medium)
                    .padding(.vertical, 10)
            }
        }
        .background(DesignTokens.Panel.codeBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onDisappear { copyState.clear() }
    }
}
