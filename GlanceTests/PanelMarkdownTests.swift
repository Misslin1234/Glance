import AppKit
import SwiftUI
import XCTest
@testable import Glance

final class PanelMarkdownTests: XCTestCase {
    func testInlineStylesApplyAndPadInlineCodeWithThinSpaces() {
        let bold = PanelMarkdown.inlineParsed("**API 密钥**是敏感信息")
        XCTAssertEqual(String(bold.characters), "API 密钥是敏感信息")
        XCTAssertTrue(
            bold.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true },
            "**…** 应解析为粗体样式"
        )

        let code = PanelMarkdown.inlineParsed("运行 `npm test` 即可")
        XCTAssertEqual(
            String(code.characters),
            "运行 \(PanelMarkdown.inlineCodeThinSpace)npm test\(PanelMarkdown.inlineCodeThinSpace) 即可"
        )
        let codeRun = code.runs.first { $0.inlinePresentationIntent?.contains(.code) == true }
        XCTAssertNotNil(codeRun, "`…` 应解析为行内代码样式")
        XCTAssertEqual(codeRun?.font, .system(size: 14, design: .monospaced))
        XCTAssertEqual(codeRun?.swiftUI.backgroundColor, DesignTokens.Panel.codeBackground)
    }

    func testHeadingBlocksAndTypographyScaleCleanlyWithoutFractions() {
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "# 概述\n## 细节"),
            [
                .heading(level: 1, content: "概述"),
                .heading(level: 2, content: "细节"),
            ]
        )
        XCTAssertEqual(
            PanelMarkdown.headingFont(level: 1, scale: 1),
            .system(size: DesignTokens.Typography.displayHeading, weight: .semibold)
        )
        XCTAssertEqual(
            PanelMarkdown.headingFont(level: 2, scale: 1),
            .system(size: DesignTokens.Typography.displaySubheading, weight: .semibold)
        )
        XCTAssertEqual(
            PanelMarkdown.headingFont(level: 3, scale: 1),
            .system(size: DesignTokens.Typography.bodyReading, weight: .semibold)
        )

        let maxScale = DesignTokens.Typography.fontScale(for: ReadingTextSize(pointOffset: ReadingTextSize.maxOffset))
        XCTAssertEqual(PanelMarkdown.headingFont(level: 1, scale: maxScale), .system(size: 28, weight: .semibold))
        XCTAssertEqual(PanelMarkdown.headingFont(level: 2, scale: maxScale), .system(size: 25, weight: .semibold))
        XCTAssertEqual(PanelMarkdown.headingFont(level: 3, scale: maxScale), .system(size: 23.5, weight: .semibold))

        let minScale = DesignTokens.Typography.fontScale(for: ReadingTextSize(pointOffset: ReadingTextSize.minOffset))
        XCTAssertEqual(PanelMarkdown.headingFont(level: 1, scale: minScale), .system(size: 18, weight: .semibold))
        XCTAssertEqual(PanelMarkdown.headingFont(level: 2, scale: minScale), .system(size: 15, weight: .semibold))
        XCTAssertEqual(PanelMarkdown.headingFont(level: 3, scale: minScale), .system(size: 13.5, weight: .semibold))
    }

    func testListsQuotesAndTablesParseIntoStructuredBlocks() {
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "- 第一项\n  - 二级"),
            [
                .listItem(marker: "•", isBullet: true, level: 0, content: "第一项"),
                .listItem(marker: "•", isBullet: true, level: 1, content: "二级"),
            ]
        )
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "1. 第一项"),
            [.listItem(marker: "1.", isBullet: false, level: 0, content: "第一项")]
        )
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "> 引用内容"),
            [.blockquote(content: "引用内容")]
        )
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "| a | b |\n| - | - |"),
            [.paragraph(content: "| a | b |\n| - | - |")]
        )
    }

    func testBlankLinesSeparateParagraphsAndStayInsideFencedCode() {
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "第一段\n\n\n\n第二段"),
            [
                .paragraph(content: "第一段"),
                .paragraph(content: "第二段"),
            ]
        )
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "第一行\n第二行"),
            [.paragraph(content: "第一行\n第二行")]
        )
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "```\n第一行\n\n第二行\n```"),
            [.codeBlock(language: nil, code: "第一行\n\n第二行")]
        )
    }

    func testCodeBlockPreservesRawTextAndHonorsMinimumCodeFloor() {
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "```\nlet a = **1**\n```"),
            [.codeBlock(language: nil, code: "let a = **1**")]
        )

        let layout = PanelContentLayout(
            height: PanelSizing.minHeight,
            isCompacted: true,
            textSize: ReadingTextSize(pointOffset: ReadingTextSize.minOffset)
        )
        let compactScale = layout.translationFontSize / DesignTokens.Typography.translation
        XCTAssertEqual(PanelMarkdown.fencedCodeFontSize(scale: 1), 13)
        XCTAssertEqual(PanelMarkdown.inlineCodeFontSize(scale: 1), 14)
        XCTAssertGreaterThanOrEqual(
            PanelMarkdown.fencedCodeFontSize(scale: compactScale),
            DesignTokens.Typography.chromeFloor
        )
        XCTAssertGreaterThanOrEqual(
            PanelMarkdown.inlineCodeFontSize(scale: compactScale),
            DesignTokens.Typography.chromeFloor
        )
        let maxScale = DesignTokens.Typography.fontScale(for: ReadingTextSize(pointOffset: ReadingTextSize.maxOffset))
        XCTAssertGreaterThan(PanelMarkdown.fencedCodeFontSize(scale: maxScale), 13)
        XCTAssertGreaterThan(PanelMarkdown.inlineCodeFontSize(scale: maxScale), 14)
    }

    func testSingleLineTripleBacktickInlineCodeDoesNotOpenFence() {
        let singleLine = PanelMarkdown.blocks(from: "```foo```")
        XCTAssertEqual(singleLine, [.paragraph(content: "```foo```")])

        let withFollowingProse = PanelMarkdown.blocks(from: "```foo``` 后文\n下一行")
        XCTAssertEqual(
            withFollowingProse,
            [.paragraph(content: "```foo``` 后文\n下一行")]
        )

        let inline = PanelMarkdown.inlineParsed("```foo```")
        XCTAssertEqual(
            String(inline.characters),
            "\(PanelMarkdown.inlineCodeThinSpace)foo\(PanelMarkdown.inlineCodeThinSpace)"
        )
        XCTAssertTrue(inline.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })

        let invalidBacktickInfo = PanelMarkdown.blocks(from: "```swift `bad`\nstill prose")
        XCTAssertEqual(
            invalidBacktickInfo,
            [.paragraph(content: "```swift `bad`\nstill prose")]
        )

        XCTAssertEqual(PanelMarkdown.spokenText("```foo```\n下一行"), "foo\n下一行")
    }

    func testUnclosedBoldMidStreamIsTolerated() {
        let parsed = PanelMarkdown.inlineParsed("正在输出**半截粗体")
        XCTAssertEqual(String(parsed.characters), "正在输出半截粗体")
        XCTAssertTrue(
            parsed.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true },
            "补全后应解析为粗体"
        )
    }

    func testSpokenTextDropsFencedCodeAndKeepsPlainInlineCodeWithoutThinSpaces() {
        let spoken = PanelMarkdown.spokenText("# 标题\n普通 **文字**、_强调_、[链接](https://example.com) 和 `npm_test`\n```swift\nlet secret = 1\n```\n- 结尾")
        XCTAssertEqual(spoken, "标题\n普通 文字、强调、链接 和 npm_test\n结尾")
        XCTAssertFalse(spoken.contains(PanelMarkdown.inlineCodeThinSpace))
        XCTAssertFalse(spoken.contains("secret"))
        XCTAssertEqual(PanelMarkdown.spokenText("正文\n~~~\nsecret\n~~~\n收尾"), "正文\n收尾")
        XCTAssertEqual(PanelMarkdown.spokenText("```\ncode\n``` tail\nstill code\n```\n收尾"), "收尾")
    }

    func testStreamingRenderStateMapsGrayToInkWithoutMutatingText() {
        XCTAssertEqual(PanelMarkdown.blocks(from: ""), [], "空文本不应产出块")
        XCTAssertEqual(PanelMarkdown.blocks(from: "正在输出译文"), [.paragraph(content: "正在输出译文")])

        XCTAssertEqual(StreamingRenderState.streaming.bodyForegroundColor, DesignTokens.textStreaming)
        XCTAssertEqual(StreamingRenderState.settled.bodyForegroundColor, DesignTokens.textPrimary)

        let streaming = PanelMarkdown.inlineParsed("正在输出译文", cachesResult: false)
        XCTAssertEqual(String(streaming.characters), "正在输出译文")
        XCTAssertFalse(String(streaming.characters).contains("▍"))
    }

    func testCJKSpacingAppliesOnlyToProseAndKeepsInlineCodeAndSpokenTextRaw() {
        let thin = DesignTokens.Typography.cjkThinSpace
        let codePad = PanelMarkdown.inlineCodeThinSpace

        XCTAssertEqual(
            DesignTokens.Typography.cjkSpaced("使用Swift5编写"),
            "使用\(thin)Swift5\(thin)编写"
        )
        XCTAssertEqual(
            DesignTokens.Typography.cjkSpaced("使用 Swift 5 编写"),
            "使用 Swift 5 编写",
            "已有普通空格时不重复插窄空格"
        )
        XCTAssertEqual(
            DesignTokens.Typography.cjkSpaced("「AI」能力"),
            "「AI」能力",
            "中文标点与拉丁字母之间不插窄空格"
        )

        let parsed = PanelMarkdown.inlineParsed("使用Swift5与**API**密钥并运行`npm5`命令")
        XCTAssertEqual(
            String(parsed.characters),
            "使用\(thin)Swift5\(thin)与\(thin)API\(thin)密钥并运行\(codePad)npm5\(codePad)命令"
        )
        let codeRun = parsed.runs.first { $0.inlinePresentationIntent?.contains(.code) == true }
        let codeText = codeRun.map { String(parsed[$0.range].characters) }
        XCTAssertEqual(codeText, "\(codePad)npm5\(codePad)")
        XCTAssertFalse(codeText?.contains(thin) ?? true, "行内代码内部不得插入 CJK 窄空格")

        let spoken = PanelMarkdown.spokenText("使用Swift5与**API**密钥")
        XCTAssertEqual(spoken, "使用Swift5与API密钥")
        XCTAssertFalse(spoken.contains(thin), "朗读文本保持原始字符不插窄空格")
    }

    func testPanelMarkdownTextEquatableIncludesStreamingStateAndEnvironmentInputs() {
        let base = PanelMarkdownText(
            text: "译文",
            fontScale: 1,
            style: .standard,
            streamingState: .streaming,
            reduceMotion: false,
            colorScheme: .light,
            contrast: .standard
        )
        let same = PanelMarkdownText(
            text: "译文",
            fontScale: 1,
            style: .standard,
            streamingState: .streaming,
            reduceMotion: false,
            colorScheme: .light,
            contrast: .standard
        )
        let settled = PanelMarkdownText(
            text: "译文",
            fontScale: 1,
            style: .standard,
            streamingState: .settled,
            reduceMotion: false,
            colorScheme: .light,
            contrast: .standard
        )
        let dark = PanelMarkdownText(
            text: "译文",
            fontScale: 1,
            style: .standard,
            streamingState: .streaming,
            reduceMotion: false,
            colorScheme: .dark,
            contrast: .standard
        )
        XCTAssertEqual(base, same)
        XCTAssertNotEqual(base, settled, "流式完成由灰转墨时须触发重渲染")
        XCTAssertNotEqual(base, dark, "外观变化时须触发重渲染")
    }

    func testTildeFencesAndTrailingCloserTextStayCommonMarkCompliant() {
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "~~~python\nresult = a ** b\n~~~"),
            [.codeBlock(language: "python", code: "result = a ** b")]
        )
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "```\n~~~\nlet x = 1\n```"),
            [.codeBlock(language: nil, code: "~~~\nlet x = 1")]
        )
        XCTAssertEqual(
            PanelMarkdown.blocks(from: "```\nline 1\n``` tail\nline 2\n```"),
            [.codeBlock(language: nil, code: "line 1\n``` tail\nline 2")]
        )
    }

    func testInlineCodeContainingDoubleAsteriskDoesNotAppendBogusClosing() {
        let pad = PanelMarkdown.inlineCodeThinSpace
        let complete = PanelMarkdown.inlineParsed("在 Python 中使用 `a ** b` 计算幂")
        XCTAssertEqual(String(complete.characters), "在 Python 中使用 \(pad)a ** b\(pad) 计算幂")
        XCTAssertTrue(complete.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        XCTAssertFalse(
            complete.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        )

        let midStream = PanelMarkdown.inlineParsed("正在输出 `a ** b")
        XCTAssertEqual(String(midStream.characters), "正在输出 \(pad)a ** b\(pad)")
        XCTAssertTrue(midStream.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })

        let doubleTick = PanelMarkdown.inlineParsed("使用 ``a ` b`` 表示反引号")
        XCTAssertEqual(String(doubleTick.characters), "使用 \(pad)a ` b\(pad) 表示反引号")
        XCTAssertTrue(doubleTick.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }

    func testBlocksSplitsEditorialStructuresAndPreservesCodeLanguage() {
        let source = """
        # 核心结论

        普通说明包含 **重点** 与 `let x = 1`。

        - 第一条要点
          - 嵌套子要点

        1. 第一步
        2. 第二步

        > 左侧竖线引文
        > 第二行引文

        ```swift
        let answer = 42
        ```
        """
        let blocks = PanelMarkdown.blocks(from: source)
        XCTAssertEqual(blocks, [
            .heading(level: 1, content: "核心结论"),
            .paragraph(content: "普通说明包含 **重点** 与 `let x = 1`。"),
            .listItem(marker: "•", isBullet: true, level: 0, content: "第一条要点"),
            .listItem(marker: "•", isBullet: true, level: 1, content: "嵌套子要点"),
            .listItem(marker: "1.", isBullet: false, level: 0, content: "第一步"),
            .listItem(marker: "2.", isBullet: false, level: 0, content: "第二步"),
            .blockquote(content: "左侧竖线引文\n第二行引文"),
            .codeBlock(language: "swift", code: "let answer = 42"),
        ])
    }

    func testBlocksHandlesUnclosedStreamingFenceAndAppendsCaretToLastBlock() {
        let blocks = PanelMarkdown.blocks(from: "前文说明\n\n```python\nprint(1)")
        XCTAssertEqual(blocks, [
            .paragraph(content: "前文说明"),
            .codeBlock(language: "python", code: "print(1)"),
        ])
    }

    func testSettledInlineCacheReturnsIdenticalOutputAcrossStreamingFlushes() {
        PanelMarkdown.resetInlineCache()
        defer { PanelMarkdown.resetInlineCache() }

        let settledPrefix = """
        # 核心结论

        普通段落包含 **重点** 与 `let x = 1`。

        > 引用说明含 **强调**

        - 第一项含 `npm test`
        """
        let flush1 = PanelMarkdown.blocks(from: settledPrefix + "\n\n正在流式输出**半")
        let flush2 = PanelMarkdown.blocks(from: settledPrefix + "\n\n正在流式输出**半截")
        let flush3 = PanelMarkdown.blocks(from: settledPrefix + "\n\n正在流式输出**半截**完成")

        func renderSettled(_ blocks: [PanelMarkdownBlock], streaming: Bool) -> [AttributedString] {
            let settled = streaming ? Array(blocks.dropLast()) : blocks
            return settled.compactMap { block in
                switch block {
                case .heading(_, let content),
                     .paragraph(let content),
                     .blockquote(let content),
                     .listItem(_, _, _, let content):
                    return PanelMarkdown.inlineParsed(content, style: .explanation, fontScale: 1.1, cachesResult: true)
                case .codeBlock:
                    return nil
                }
            }
        }

        let rendered1 = renderSettled(flush1, streaming: true)
        let rendered2 = renderSettled(flush2, streaming: true)
        let rendered3 = Array(renderSettled(flush3, streaming: false).prefix(rendered1.count))
        XCTAssertEqual(rendered1.count, 4)
        XCTAssertEqual(rendered1, rendered2)
        XCTAssertEqual(rendered1, rendered3)

        PanelMarkdown.resetInlineCache()
        let uncachedReference = renderSettled(flush1, streaming: true)
        XCTAssertEqual(rendered1, uncachedReference)
    }

    func testStreamingTailVariantsNeverPolluteSettledCache() {
        PanelMarkdown.resetInlineCache()
        defer { PanelMarkdown.resetInlineCache() }

        let settled = PanelMarkdown.inlineParsed("已稳定 **段落**", cachesResult: true)
        XCTAssertEqual(String(settled.characters), "已稳定 段落")
        XCTAssertEqual(PanelMarkdown.inlineCacheCount, 1)

        for idx in 0..<300 {
            let tail = PanelMarkdown.inlineParsed("流式尾部 \(idx) **未闭合", cachesResult: false)
            XCTAssertEqual(String(tail.characters), "流式尾部 \(idx) 未闭合")
        }

        XCTAssertEqual(PanelMarkdown.inlineCacheCount, 1)
        XCTAssertTrue(PanelMarkdown.containsCachedInline("已稳定 **段落**"))

        let uncachedFirst = PanelMarkdown.inlineParsed("共享 **内容**", cachesResult: false)
        XCTAssertEqual(String(uncachedFirst.characters), "共享 内容")
        XCTAssertFalse(PanelMarkdown.containsCachedInline("共享 **内容**"))

        let cachedSettled = PanelMarkdown.inlineParsed("共享 **内容**", cachesResult: true)
        XCTAssertEqual(String(cachedSettled.characters), "共享 内容")
        XCTAssertTrue(PanelMarkdown.containsCachedInline("共享 **内容**"))
    }

    func testInlineCacheSeparatesStyleAndFontScaleKeys() {
        PanelMarkdown.resetInlineCache()
        defer { PanelMarkdown.resetInlineCache() }

        let content = "含 **重点** 与 `let x = 1`"
        let standardBase = PanelMarkdown.inlineParsed(content, style: .standard, fontScale: 1.0)
        let explanationBase = PanelMarkdown.inlineParsed(content, style: .explanation, fontScale: 1.0)
        let standardScaled = PanelMarkdown.inlineParsed(content, style: .standard, fontScale: 1.25)

        XCTAssertEqual(PanelMarkdown.inlineCacheCount, 3)

        let standardBoldRun = standardBase.runs.first { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        let explanationBoldRun = explanationBase.runs.first { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        XCTAssertNil(standardBoldRun?.font)
        XCTAssertEqual(
            explanationBoldRun?.font,
            .system(size: DesignTokens.Typography.bodyReading, weight: .semibold)
        )

        let baseCodeRun = standardBase.runs.first { $0.inlinePresentationIntent?.contains(.code) == true }
        let scaledCodeRun = standardScaled.runs.first { $0.inlinePresentationIntent?.contains(.code) == true }
        XCTAssertNotEqual(baseCodeRun?.font, scaledCodeRun?.font)

        XCTAssertEqual(PanelMarkdown.inlineParsed(content, style: .standard, fontScale: 1.25), standardScaled)
        XCTAssertEqual(PanelMarkdown.inlineParsed(content, style: .explanation, fontScale: 1.0), explanationBase)
        XCTAssertEqual(PanelMarkdown.inlineParsed(content, style: .standard, fontScale: 1.0), standardBase)
    }

    func testInlineCacheEnforcesCapacityBoundAndEvictsLeastRecentlyUsed() {
        PanelMarkdown.resetInlineCache()
        defer { PanelMarkdown.resetInlineCache() }

        let capacity = PanelMarkdown.inlineCacheCapacity
        XCTAssertEqual(capacity, 256)

        for idx in 0..<capacity {
            _ = PanelMarkdown.inlineParsed("settled-block-\(idx)", cachesResult: true)
        }
        XCTAssertEqual(PanelMarkdown.inlineCacheCount, capacity)

        _ = PanelMarkdown.inlineParsed("settled-block-0", cachesResult: true)
        _ = PanelMarkdown.inlineParsed("settled-block-\(capacity)", cachesResult: true)

        XCTAssertEqual(PanelMarkdown.inlineCacheCount, capacity)
        XCTAssertFalse(
            PanelMarkdown.containsCachedInline("settled-block-1"),
            "evicts least recently used block-1 after touching block-0"
        )
        XCTAssertTrue(PanelMarkdown.containsCachedInline("settled-block-0"))
        XCTAssertTrue(PanelMarkdown.containsCachedInline("settled-block-\(capacity)"))

        let reparsed = PanelMarkdown.inlineParsed("settled-block-1", cachesResult: true)
        XCTAssertEqual(String(reparsed.characters), "settled-block-1")
    }

    func testBlockRowEquatableAndConcurrentInlineCacheAccess() async {
        let block = PanelMarkdownBlock.paragraph(content: "稳定段落 **重点**")
        let base = PanelMarkdownBlockRow(
            block: block,
            isFirst: true,
            fontScale: 1,
            style: .standard,
            colorScheme: .light,
            contrast: .standard
        )
        let same = PanelMarkdownBlockRow(
            block: block,
            isFirst: true,
            fontScale: 1,
            style: .standard,
            colorScheme: .light,
            contrast: .standard
        )
        let dark = PanelMarkdownBlockRow(
            block: block,
            isFirst: true,
            fontScale: 1,
            style: .standard,
            colorScheme: .dark,
            contrast: .standard
        )
        let explanation = PanelMarkdownBlockRow(
            block: block,
            isFirst: true,
            fontScale: 1,
            style: .explanation,
            colorScheme: .light,
            contrast: .standard
        )
        XCTAssertEqual(base, same)
        XCTAssertNotEqual(base, dark)
        XCTAssertNotEqual(base, explanation)

        PanelMarkdown.resetInlineCache()
        defer { PanelMarkdown.resetInlineCache() }

        let pad = PanelMarkdown.inlineCodeThinSpace
        await withTaskGroup(of: Bool.self) { group in
            for worker in 0..<16 {
                group.addTask {
                    for step in 0..<30 {
                        let content = "并发 **段落** `k\(step % 12)`"
                        let cachesResult = !(worker + step).isMultiple(of: 3)
                        let parsed = PanelMarkdown.inlineParsed(
                            content,
                            style: worker.isMultiple(of: 2) ? .standard : .explanation,
                            fontScale: 1.0,
                            cachesResult: cachesResult
                        )
                        let expected = "并发 段落 \(pad)k\(step % 12)\(pad)"
                        guard String(parsed.characters) == expected else { return false }
                    }
                    return true
                }
            }
            for await ok in group {
                XCTAssertTrue(ok)
            }
        }
    }

    func testLongerFencesRequireMatchingCloseCountCRLFBlocksParseAndCopiedTextSanitizes() {
        let nested = "````markdown\n```swift\nlet x = 1\n```\n````\n正文"
        XCTAssertEqual(
            PanelMarkdown.blocks(from: nested),
            [
                .codeBlock(language: "markdown", code: "```swift\nlet x = 1\n```"),
                .paragraph(content: "正文"),
            ]
        )
        XCTAssertEqual(PanelMarkdown.spokenText(nested), "正文")

        let crlf = "# 标题\r\n\r\n段落\r\n```swift\r\nlet y = 2\r\n```"
        XCTAssertEqual(
            PanelMarkdown.blocks(from: crlf),
            [
                .heading(level: 1, content: "标题"),
                .paragraph(content: "段落"),
                .codeBlock(language: "swift", code: "let y = 2"),
            ]
        )

        let rendered = "使用\(DesignTokens.Typography.cjkThinSpace)Swift\(DesignTokens.Typography.cjkThinSpace)运行\(PanelMarkdown.inlineCodeThinSpace)cmd\(PanelMarkdown.inlineCodeThinSpace)"
        XCTAssertEqual(PanelMarkdown.sanitizedCopiedText(rendered), "使用Swift运行cmd")
        XCTAssertEqual(PanelMarkdown.sanitizedCopiedText("normal text with spaces"), "normal text with spaces")
    }

    func testIncrementalStreamingSingleParagraphMatchesFullParseWithoutPollutingInlineCache() {
        PanelMarkdown.resetInlineCache()
        defer { PanelMarkdown.resetInlineCache() }

        let sentences = [
            "第一句说明 **核心机制** 在运行时的行为表现。",
            "第二句补充调用 `git status` 检查工作区状态的方法，并且继续说明上下文约束。",
            "第三句验证多句累积后超过两百字阈值时增量缓存生效，且中文与Swift术语之间仍保持正确间距。",
            "第四句以未闭合的 **正在流式输出",
        ]
        var growing = ""
        for sentence in sentences {
            growing += sentence
            let streamed = PanelMarkdown.inlineParsedStreaming(growing, style: .standard, fontScale: 1)
            let full = PanelMarkdown.inlineParsed(growing, style: .standard, fontScale: 1, cachesResult: false)
            XCTAssertEqual(String(streamed.characters), String(full.characters))
        }
        XCTAssertEqual(PanelMarkdown.inlineCacheCount, 0, "流式前缀缓存不应污染已定稿内联缓存")
    }
}
