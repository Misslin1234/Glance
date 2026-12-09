import Foundation

enum MarkdownProse {
    static func codeRanges(
        in text: String,
        includeIndentedBlocks: Bool = true
    ) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var fence: (marker: Character, count: Int, start: String.Index, end: String.Index)?
        var paragraphStart: String.Index?
        var paragraphEnd: String.Index?

        func flushParagraph() {
            guard let start = paragraphStart, let end = paragraphEnd else { return }
            appendInlineCodeRanges(in: text, range: start..<end, to: &ranges)
            paragraphStart = nil
            paragraphEnd = nil
        }

        for line in splitLines(text) {
            let candidate = removingMarkdownContainers(from: line)
            let leadingSpaces = candidate.prefix(while: { $0 == " " }).count
            let trimmed = candidate.drop(while: { $0 == " " || $0 == "\t" })
            let marker = trimmed.first
            let count = marker.map { first in trimmed.prefix(while: { $0 == first }).count } ?? 0

            if var active = fence {
                active.end = line.endIndex
                if leadingSpaces <= 3 && marker == active.marker && count >= active.count
                    && trimmed.dropFirst(count).allSatisfy(\.isWhitespace) {
                    if active.start < active.end { ranges.append(active.start..<active.end) }
                    fence = nil
                } else {
                    fence = active
                }
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if includeIndentedBlocks, leadingSpaces >= 4 || candidate.first == "\t" {
                flushParagraph()
                if line.startIndex < line.endIndex { ranges.append(line.startIndex..<line.endIndex) }
                continue
            }

            let isValidFenceOpen = leadingSpaces <= 3
                && ((marker == "~" && count >= 3)
                    || (marker == "`" && count >= 3 && !trimmed.dropFirst(count).contains("`")))
            if isValidFenceOpen, let marker {
                flushParagraph()
                fence = (marker, count, line.startIndex, line.endIndex)
                continue
            }

            if paragraphStart == nil { paragraphStart = line.startIndex }
            paragraphEnd = line.endIndex
        }

        if let active = fence, active.start < active.end { ranges.append(active.start..<active.end) }
        flushParagraph()
        return ranges
    }

    static func excludingCode(_ text: String) -> String {
        let ranges = codeRanges(in: text, includeIndentedBlocks: true)
        guard !ranges.isEmpty else { return text }
        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex
        for range in ranges {
            if cursor < range.lowerBound { output.append(contentsOf: text[cursor..<range.lowerBound]) }
            for char in text[range] {
                output.append(char == "\n" || char == "\r\n" || char == "\r" ? char : " ")
            }
            cursor = range.upperBound
        }
        if cursor < text.endIndex { output.append(contentsOf: text[cursor..<text.endIndex]) }
        return output
    }

    static func splitLines(_ text: String) -> [Substring] {
        var lines: [Substring] = []
        var lineStart = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            if char == "\n" || char == "\r\n" || char == "\r" {
                lines.append(text[lineStart..<index])
                index = text.index(after: index)
                lineStart = index
            } else {
                index = text.index(after: index)
            }
        }
        lines.append(text[lineStart..<text.endIndex])
        return lines
    }

    private static func removingMarkdownContainers(from line: Substring) -> Substring {
        var rest = line
        while true {
            let trimmed = rest.drop(while: { $0 == " " })
            if trimmed.first == ">" {
                rest = trimmed.dropFirst()
                if rest.first == " " { rest = rest.dropFirst() }
                continue
            }
            if let marker = trimmed.first, "-*+".contains(marker), trimmed.dropFirst().first == " " {
                rest = trimmed.dropFirst(2)
                continue
            }
            let digits = trimmed.prefix(while: \.isNumber)
            let afterDigits = trimmed.dropFirst(digits.count)
            if !digits.isEmpty, let marker = afterDigits.first, ".)".contains(marker),
               afterDigits.dropFirst().first == " " {
                rest = afterDigits.dropFirst(2)
                continue
            }
            return rest
        }
    }

    private static func appendInlineCodeRanges(
        in text: String,
        range: Range<String.Index>,
        to ranges: inout [Range<String.Index>]
    ) {
        var index = range.lowerBound
        while index < range.upperBound {
            let char = text[index]
            if char == "\\" {
                let next = text.index(after: index)
                index = next < range.upperBound ? text.index(after: next) : range.upperBound
                continue
            }
            if char == "`" {
                let start = index
                var tickCount = 0
                while index < range.upperBound, text[index] == "`" {
                    index = text.index(after: index)
                    tickCount += 1
                }
                if let closeEnd = matchingBacktickRunEnd(in: text, from: index, end: range.upperBound, count: tickCount) {
                    ranges.append(start..<closeEnd)
                    index = closeEnd
                }
                continue
            }
            index = text.index(after: index)
        }
    }

    private static func matchingBacktickRunEnd(
        in text: String,
        from start: String.Index,
        end: String.Index,
        count: Int
    ) -> String.Index? {
        var cursor = start
        while cursor < end {
            if text[cursor] == "`" {
                var runCount = 0
                while cursor < end, text[cursor] == "`" {
                    cursor = text.index(after: cursor)
                    runCount += 1
                }
                if runCount == count { return cursor }
            } else {
                cursor = text.index(after: cursor)
            }
        }
        return nil
    }
}
