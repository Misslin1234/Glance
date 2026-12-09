import XCTest
@testable import Glance

/// 术语命中（ADR-0008）：入选规则与词界匹配的直测面——不再隔着完整提示词断言语义。
/// 行格式与文案头的装配由 TranslationServiceTests 的装配测试盖住。
@MainActor
final class GlossarySelectionTests: XCTestCase {
    private func select(
        _ glossary: [GlossaryEntry],
        target: TargetLanguage = .simplifiedChinese,
        prose: String
    ) -> [GlossaryEntry] {
        GlossarySelection.entries(from: glossary, targetLanguage: target) {
            GlossarySelection.termMatches($0, in: prose)
        }
    }

    // MARK: - 词界匹配

    /// 拉丁词两端按词界：apple 里的 app 不命中；下划线属词字符，app_x 的前缀 app 也不命中。
    func testTermMatchesLatinWholeWordsOnly() {
        XCTAssertFalse(GlossarySelection.termMatches("app", in: "The apple pie"))
        XCTAssertTrue(GlossarySelection.termMatches("app", in: "the app works"))
        XCTAssertTrue(GlossarySelection.termMatches("app", in: "open (app) now"))
        XCTAssertFalse(GlossarySelection.termMatches("app", in: "app_x is different"))
    }

    /// 英文整词忽略大小写；中文等文字按连续字符匹配，无词界要求。
    func testTermMatchesCaseInsensitiveAndCJK() {
        XCTAssertTrue(GlossarySelection.termMatches("workspace", in: "uses WORKSPACE daily"))
        XCTAssertTrue(GlossarySelection.termMatches("工作区", in: "这是工作区域"))
        XCTAssertFalse(GlossarySelection.termMatches("工作区", in: "工 作 区"))
        XCTAssertFalse(GlossarySelection.termMatches("", in: "任何文本"))
    }

    // MARK: - 入选规则（ADR-0008）

    /// 目标语言匹配 + 原文命中筛选：未命中的不入选，顺序保持输入顺序。
    func testEntriesFilterByLanguageAndProseHit() {
        let glossary = [
            GlossaryEntry(source: "Glance", translation: "Glance", target: .allLanguages),
            GlossaryEntry(source: "hotkey", translation: "快捷键"),
            GlossaryEntry(source: "cache", translation: "缓存"),
        ]
        XCTAssertEqual(
            select(glossary, prose: "Use the hotkey in Glance.").map(\.translation),
            ["Glance", "快捷键"],
            "原文未出现 cache：不入选；allLanguages 条目随语言入选"
        )
    }

    /// 同一原文既有具体语言又有全语言条目：具体语言优先；换目标语言后全语言条目才入选。
    func testSpecificLanguageOverridesAllLanguages() {
        let glossary = [
            GlossaryEntry(source: "Glance", translation: "Glance", target: .allLanguages),
            GlossaryEntry(source: "Glance", translation: "一瞥"),
        ]
        XCTAssertEqual(
            select(glossary, prose: "Glance").map(\.translation),
            ["一瞥"],
            "具体语言优先于全语言"
        )
        XCTAssertEqual(
            select(glossary, target: .english, prose: "Glance").map(\.translation),
            ["Glance"],
            "英文目标下具体中文条目不入选，全语言条目入选"
        )
    }

    /// 冲突条目（同原文不同译文且目标不同侧）全部停用（ADR-0008）。
    func testConflictingEntriesSuspended() {
        let glossary = [
            GlossaryEntry(source: "hotkey", translation: "快捷键"),
            GlossaryEntry(source: "HOTKEY", translation: "热键"),
        ]
        XCTAssertEqual(GlossaryEntry.conflictingIDs(in: glossary).count, 2)
        XCTAssertTrue(
            select(glossary, prose: "hotkey HOTKEY").isEmpty,
            "冲突对两侧都停用"
        )
    }

    /// 草稿行（只填一半）不入选；全草稿等同空选。
    func testDraftEntriesExcluded() {
        let glossary = [
            GlossaryEntry(source: "hotkey", translation: "快捷键"),
            GlossaryEntry(source: "", translation: "只有译文"),
            GlossaryEntry(source: "只有原文", translation: ""),
        ]
        XCTAssertEqual(select(glossary, prose: "Use hotkey").map(\.translation), ["快捷键"])
        XCTAssertTrue(
            select([GlossaryEntry(source: "", translation: "草稿")], prose: "任何").isEmpty,
            "全草稿等同空表"
        )
    }

    /// 同键（大小写不同的原文）同译文：不算冲突，按原文去重只取第一条；
    /// 同键不同译文是冲突停用（见上），轮不到去重。
    func testDuplicateSourceKeepsFirstEntry() {
        let glossary = [
            GlossaryEntry(source: "token", translation: "令牌"),
            GlossaryEntry(source: "TOKEN", translation: "令牌"),
        ]
        XCTAssertTrue(GlossaryEntry.conflictingIDs(in: glossary).isEmpty, "同译文不构成冲突")
        let selected = select(glossary, prose: "a token here")
        XCTAssertEqual(selected.count, 1, "大小写折叠后同键：去重只留第一条")
        XCTAssertEqual(selected.map(\.translation), ["令牌"])
    }

    /// 截图旁路：不过原文筛（proseContains 恒真），该语言条目全保留。
    func testScreenshotBypassKeepsAllLanguageEntries() {
        let glossary = [
            GlossaryEntry(source: "hotkey", translation: "快捷键"),
            GlossaryEntry(source: "cache", translation: "缓存"),
            GlossaryEntry(source: "vision", translation: "视觉", target: .language(.english)),
        ]
        XCTAssertEqual(
            GlossarySelection.entries(from: glossary, targetLanguage: .simplifiedChinese) { _ in true }
                .map(\.translation),
            ["快捷键", "缓存"],
            "截图未预先识字：中文条目全保留（含原文不含的），英文条目仍按语言排除"
        )
    }

    /// 预编译正则缓存复用与并发安全（工单 #99）：含空白规整、正则元字符、拉丁词界、中文连续字符及散文代码剥离在重复与并发调用下保持完全一致。
    func testCachedRegexMatchesTrimmedTermsSpecialCharactersAndCodeStrippedProseConcurrently() async {
        XCTAssertTrue(GlossarySelection.termMatches("  hotkey  ", in: "Press HOTKEY now"))
        XCTAssertTrue(GlossarySelection.termMatches("hotkey", in: "Press hotkey now"))
        XCTAssertFalse(GlossarySelection.termMatches("  hotkey  ", in: "hotkey_map"))
        XCTAssertTrue(GlossarySelection.termMatches("C++", in: "Modern c++ templates"))
        XCTAssertTrue(GlossarySelection.termMatches("  提示条  ", in: "弹出提示条面板"))

        let prose = MarkdownProse.excludingCode("Use `workspace` in code, but translate hotkey in prose.")
        let glossary = [
            GlossaryEntry(source: "  hotkey  ", translation: "快捷键"),
            GlossaryEntry(source: "workspace", translation: "工作区"),
        ]
        XCTAssertEqual(select(glossary, prose: prose).map(\.translation), ["快捷键"])

        await withTaskGroup(of: Bool.self) { group in
            for index in 0..<24 {
                group.addTask {
                    if index.isMultiple(of: 2) {
                        return GlossarySelection.termMatches("  endpoint  ", in: "Check the ENDPOINT configuration")
                    } else {
                        return !GlossarySelection.termMatches("endpoint", in: "endpoint_url is an identifier")
                    }
                }
            }
            for await matched in group {
                XCTAssertTrue(matched)
            }
        }
    }

    func testNonASCIIAccentedTermsEnforceWordBoundariesWhileCJKMatchesContiguously() {
        XCTAssertTrue(GlossarySelection.termMatches("café", in: "Visit the café today"))
        XCTAssertFalse(GlossarySelection.termMatches("café", in: "Visit the cafés today"))
        XCTAssertTrue(GlossarySelection.termMatches("模型", in: "本地大模型推理"))
        XCTAssertTrue(GlossarySelection.termMatches("ㄱㄴ", in: "test ㄱㄴ ok"))
        XCTAssertFalse(GlossarySelection.termMatches("ㄱㄴ", in: "test ㄱㄴㄷ ok"))
    }

    func testASCIITermsMatchWhenAdjacentToCJKAndStillEnforceLatinBoundaries() {
        XCTAssertTrue(GlossarySelection.termMatches("API", in: "调用API接口"))
        XCTAssertTrue(GlossarySelection.termMatches("Glance", in: "使用Glance翻译"))
        XCTAssertTrue(GlossarySelection.termMatches("API", in: "APIを使う"))
        XCTAssertFalse(GlossarySelection.termMatches("API", in: "RAPID"))
        XCTAssertFalse(GlossarySelection.termMatches("API", in: "APIs"))
        XCTAssertFalse(GlossarySelection.termMatches("API", in: "API_KEY"))
    }
}
