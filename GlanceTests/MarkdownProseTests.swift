import XCTest
@testable import Glance

/// Markdown 散文剥离（ADR-0008 的输入半边）：代码抹白、散文保留——首获直测面，
/// 此前只借术语命中测试的肩膀。断言用内容（词在不在），不钉空白的确切宽度。
@MainActor
final class MarkdownProseTests: XCTestCase {
    /// 纯散文原样保留。
    func testPlainProsePassesThrough() {
        XCTAssertEqual(MarkdownProse.excludingCode("plain prose here"), "plain prose here")
    }

    /// 围栏块（含语言标注的开关行）整块抹白，围栏外前后散文保留。
    func testFencedCodeIsBlanked() {
        let prose = MarkdownProse.excludingCode("""
        before
        ```swift
        let app = 1
        ```
        after
        """)
        XCTAssertTrue(prose.contains("before"))
        XCTAssertTrue(prose.contains("after"))
        XCTAssertFalse(prose.contains("let app"), "围栏内的代码不得留在散文里")
    }

    /// 缩进代码块（4 空格或制表符）整块抹白。
    func testIndentedCodeIsBlanked() {
        let prose = MarkdownProse.excludingCode("    indented code\nprose")
        XCTAssertFalse(prose.contains("indented"))
        XCTAssertTrue(prose.contains("prose"))
    }

    /// 行内代码抹白（保长替换为空白），同行的散文保留。
    func testInlineCodeIsBlanked() {
        let prose = MarkdownProse.excludingCode("uses `app` here")
        XCTAssertFalse(prose.contains("app"), "行内代码里的词不得留在散文里")
        XCTAssertTrue(prose.contains("uses"))
        XCTAssertTrue(prose.contains("here"))
    }

    /// 嵌在列表与引用容器里的围栏代码块同样抹白；~~~ 与 ``` 都是合法围栏。
    func testFencesNestedInContainersAreBlanked() {
        let prose = MarkdownProse.excludingCode("""
        - ```swift
          let nested = 1
          ```
        > ~~~
        > quoted
        > ~~~
        """)
        XCTAssertFalse(prose.contains("nested"))
        XCTAssertFalse(prose.contains("quoted"))
        XCTAssertFalse(prose.contains("swift"))
    }

    /// 行内代码可以跨行：分隔符状态在整段中延续，跨行内容抹白、其后散文保留。
    func testMultilineInlineCodeStateCarriesAcrossLines() {
        let prose = MarkdownProse.excludingCode("`multiline\ncode` visible")
        XCTAssertFalse(prose.contains("multiline"))
        XCTAssertFalse(prose.contains("code"))
        XCTAssertTrue(prose.contains("visible"), "行内代码结束后的散文保留")
    }

    /// 开关行后的多余内容是信息串（```swift），开栏成立；闭栏行后只许空白——
    /// 带尾随文字的 ``` 不是闭栏，代码继续抹白。
    func testCloserMustBePureFence() {
        let prose = MarkdownProse.excludingCode("```\ncode stays\n``` tail\nstill code\n```\nprose")
        XCTAssertFalse(prose.contains("code stays"))
        XCTAssertFalse(prose.contains("still code"))
        XCTAssertFalse(prose.contains("tail"))
        XCTAssertTrue(prose.contains("prose"), "纯闭栏之后的散文恢复")
    }

    func testBacktickInfoStringContainingBacktickIsInlineCodeNotFence() {
        let prose = MarkdownProse.excludingCode("```code``` term\nnext line visible")
        XCTAssertFalse(prose.contains("code"))
        XCTAssertTrue(prose.contains("term"))
        XCTAssertTrue(prose.contains("next line visible"))
    }

    func testUnclosedBacktickDoesNotSwallowFollowingParagraphAndEscapedBacktickStaysProse() {
        let unclosed = MarkdownProse.excludingCode("stray `tick here\n\nimportant term")
        XCTAssertTrue(unclosed.contains("tick"))
        XCTAssertTrue(unclosed.contains("important term"))

        let escaped = MarkdownProse.excludingCode(#"keep \`term\` visible"#)
        XCTAssertTrue(escaped.contains("term"))
    }

    func testCodeRangesCoversInlineFencedIndentedAndContainerCodeInOrder() {
        XCTAssertTrue(MarkdownProse.codeRanges(in: "").isEmpty)
        XCTAssertTrue(MarkdownProse.codeRanges(in: "plain prose only").isEmpty)

        let inlineText = "开头 `code_one` 与 ``a `b` c`` 和 `multi\nline` 结尾"
        let inlineRanges = MarkdownProse.codeRanges(in: inlineText)
        XCTAssertEqual(inlineRanges.map { String(inlineText[$0]) }, ["`code_one`", "``a `b` c``", "`multi\nline`"])

        let mixedText = """
        intro `span`
        ```swift
        let x = 1
        ```
            indented_line
        - ~~~
          nested
          ~~~
        tail
        """
        let ranges = MarkdownProse.codeRanges(in: mixedText)
        XCTAssertEqual(
            ranges.map { String(mixedText[$0]) },
            [
                "`span`",
                "```swift\nlet x = 1\n```",
                "    indented_line",
                "- ~~~\n  nested\n  ~~~",
            ]
        )
        for pair in zip(ranges, ranges.dropFirst()) {
            XCTAssertLessThanOrEqual(pair.0.upperBound, pair.1.lowerBound)
        }
        let prose = MarkdownProse.excludingCode(mixedText)
        XCTAssertEqual(prose.count, mixedText.count)
        XCTAssertTrue(prose.contains("intro"))
        XCTAssertTrue(prose.contains("tail"))
        XCTAssertFalse(prose.contains("span"))
        XCTAssertFalse(prose.contains("let x"))
        XCTAssertFalse(prose.contains("indented_line"))
        XCTAssertFalse(prose.contains("nested"))

        let unclosedFence = "before\n```\nunclosed code"
        XCTAssertEqual(MarkdownProse.codeRanges(in: unclosedFence).map { String(unclosedFence[$0]) }, ["```\nunclosed code"])
    }

    func testCodeRangesWithIncludeIndentedBlocksFalseProtectsOnlyFencedAndInlineCode() {
        let text = [
            "    Four-space indented paragraph with `inlineCode` inside.",
            "\tTab-indented prose that must remain translatable.",
            "```swift",
            "let fenced = 1",
            "```",
            "~~~",
            "let tilde = 2",
            "~~~",
            "Regular prose with ``a `b` c`` span.",
        ].joined(separator: "\n")

        let explicitOnly = MarkdownProse.codeRanges(in: text, includeIndentedBlocks: false)
        XCTAssertEqual(
            explicitOnly.map { String(text[$0]) },
            [
                "`inlineCode`",
                "```swift\nlet fenced = 1\n```",
                "~~~\nlet tilde = 2\n~~~",
                "``a `b` c``",
            ]
        )

        let withIndented = MarkdownProse.codeRanges(in: text, includeIndentedBlocks: true)
        XCTAssertTrue(withIndented.map { String(text[$0]) }.contains("    Four-space indented paragraph with `inlineCode` inside."))
        XCTAssertTrue(withIndented.map { String(text[$0]) }.contains("\tTab-indented prose that must remain translatable."))
    }

    func testCRLFAndCRLineEndingsPreserveFencesAndIndentedCode() {
        let crlf = "before\r\n```swift\r\nlet secret = 1\r\n```\r\n    indented\r\nafter"
        let prose = MarkdownProse.excludingCode(crlf)
        XCTAssertTrue(prose.contains("before"))
        XCTAssertTrue(prose.contains("after"))
        XCTAssertFalse(prose.contains("secret"), "CRLF 围栏代码必须被抹白")
        XCTAssertFalse(prose.contains("indented"), "CRLF 缩进代码必须被抹白")
        XCTAssertEqual(prose.count, crlf.count)

        let crOnly = "head\r```\rlet hidden = 2\r```\rtail"
        let crProse = MarkdownProse.excludingCode(crOnly)
        XCTAssertTrue(crProse.contains("head"))
        XCTAssertTrue(crProse.contains("tail"))
        XCTAssertFalse(crProse.contains("hidden"))
    }
}
