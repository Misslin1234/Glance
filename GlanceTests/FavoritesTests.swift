import AppKit
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class FavoritesTests: XCTestCase {
    func testFavoriteAdmissionAgreesAcrossButtonAndStoreForStatesTextAndScreenshot() {
        let store = FavoriteStore(inMemory: true)
        let contents: [TranslationSession.Phase.Content] = [
            .done, .streaming, .cancelled, .failed("network"),
            .detectingLanguage, .tooLong, .languageUnrecognized,
        ]
        let translations: [(String, Bool)] = [
            ("", false), (" ", false), ("\t\r\n", false),
            ("\u{00A0}\u{2003}\u{3000}\n", false),
            ("你好", true), (" \n**保留格式**\t ", true),
        ]
        for origin in [TranslationSession.Origin.capturedText, .input, .screenshot] {
            for content in contents {
                for (translation, hasText) in translations {
                    let phase = TranslationSession.Phase(
                        original: origin == .screenshot ? "" : "source",
                        image: origin == .screenshot
                            ? CapturedImage(pngData: Data([1]), pixelSize: CGSize(width: 1, height: 1)) : nil,
                        action: .translate, targetLanguage: .simplifiedChinese,
                        origin: origin, content: content, translation: translation
                    )
                    let expected = content == .done && hasText
                    let context = "\(origin), \(content), \(translation.debugDescription)"
                    let actions = PanelPresentation(input: PanelPresentationInput(phase: phase)).resultActions
                    XCTAssertEqual(actions.isFavoriteEnabled, expected, context)
                    let id = store.add(phase: phase)
                    XCTAssertEqual(id != nil, expected, context)
                    if let id {
                        let record = store.favorites.first { $0.id == id }
                        XCTAssertEqual(record?.translation, translation, "保存时保留空白与格式")
                        XCTAssertEqual(record?.original, origin == .screenshot ? nil : "source")
                        XCTAssertEqual(record?.fromScreenshot, origin == .screenshot)
                        XCTAssertTrue(store.remove(id))
                    }
                    XCTAssertTrue(store.favorites.isEmpty, context)
                    XCTAssertNil(store.errorMessage, "准入拒绝不是存储故障")
                }
            }
        }
    }

    func testSecondDeletionReplacesPreviousUndoWithoutRestoringOtherItems() async throws {
        let store = FavoriteStore(inMemory: true)
        let phase = TranslationSession.Phase(
            original: "hello", action: .translate, targetLanguage: .simplifiedChinese,
            providerProfileName: "默认", content: .done, translation: "你好"
        )
        let first = try XCTUnwrap(store.add(phase: phase))
        let second = try XCTUnwrap(store.add(phase: phase))
        XCTAssertTrue(store.remove(first, allowsUndo: true))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(store.remove(second, allowsUndo: true))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.recentlyDeleted?.id, second)
        store.undoDelete()
        XCTAssertEqual(store.favorites.map(\.id), [second])
    }

    func testFavoriteUndoRemainsAvailableUntilExplicitlyDismissed() throws {
        let store = FavoriteStore(inMemory: true)
        let phase = TranslationSession.Phase(
            original: "keep this source", action: .explain, targetLanguage: .japanese,
            providerProfileName: "工作", sourceLanguage: .english,
            content: .done, translation: "**保留格式**"
        )
        let id = try XCTUnwrap(store.add(phase: phase))
        let createdAt = try XCTUnwrap(store.favorites.first).createdAt
        XCTAssertTrue(store.remove(id, allowsUndo: true))
        XCTAssertEqual(store.recentlyDeleted?.id, id, "撤销状态不设自动过期定时器，显式关闭前持续保留")
        store.undoDelete()
        let restored = try XCTUnwrap(store.favorites.first)
        XCTAssertEqual(restored.id, id)
        XCTAssertEqual(restored.original, phase.original)
        XCTAssertEqual(restored.translation, phase.translation)
        XCTAssertEqual(restored.createdAt, createdAt)
        XCTAssertTrue(store.remove(id, allowsUndo: true))
        store.dismissUndo()
        store.undoDelete()
        XCTAssertTrue(store.favorites.isEmpty, "主动关闭撤销提示后不再恢复条目")
    }

    func testFavoriteStoreOnlyAcceptsCompletedNonemptyResultsAndSupportsUndo() {
        let store = FavoriteStore(inMemory: true)
        var phase = TranslationSession.Phase(
            original: "hello", action: .translate, targetLanguage: .simplifiedChinese,
            providerProfileName: "默认", content: .streaming, translation: "你好"
        )
        XCTAssertNil(store.add(phase: phase), "流式中不能收藏")
        phase.content = .done
        let id = store.add(phase: phase)
        XCTAssertNotNil(id)
        XCTAssertEqual(store.favorites.count, 1)
        store.remove(id!, allowsUndo: true)
        XCTAssertTrue(store.favorites.isEmpty)
        store.undoDelete()
        XCTAssertEqual(store.favorites.count, 1)
        store.clearAll()
        XCTAssertTrue(store.favorites.isEmpty)
    }

    func testFavoriteMetadataDistinguishesTextAndScreenshotWithoutKeepingImage() throws {
        let store = FavoriteStore(inMemory: true)
        let text = TranslationSession.Phase(
            original: "hello", action: .explain, targetLanguage: .japanese,
            providerProfileName: "工作", sourceLanguage: .english,
            content: .done, translation: "説明"
        )
        XCTAssertNotNil(store.add(phase: text))
        let textRecord = store.favorites[0]
        XCTAssertEqual(textRecord.original, "hello")
        XCTAssertEqual(textRecord.actionName, "释")
        XCTAssertEqual(textRecord.targetLanguage, TargetLanguage.japanese.rawValue)
        XCTAssertEqual(textRecord.sourceLanguage, SourceLanguage.english.rawValue)
        XCTAssertEqual(textRecord.providerName, "工作")
        XCTAssertFalse(textRecord.fromScreenshot)

        var screenshot = text
        screenshot.resultID = UUID()
        screenshot.original = ""
        screenshot.image = CapturedImage(pngData: Data([0x01, 0x02]), pixelSize: CGSize(width: 2, height: 1))
        screenshot.action = .translate
        screenshot.origin = .screenshot
        screenshot.translation = "画像の訳"
        XCTAssertNotNil(store.add(phase: screenshot))
        let screenshotRecord = store.favorites.first(where: \.fromScreenshot)
        XCTAssertNil(screenshotRecord?.original)
        XCTAssertNil(screenshotRecord?.actionName)
        XCTAssertEqual(screenshotRecord?.translation, "画像の訳")
    }

    func testLocalDictionaryAndCombinedContextualFavoritesPersistCleanly() throws {
        let store = FavoriteStore(inMemory: true)
        let entry = LocalDictionary.Entry(
            headword: "apple",
            phonetic: "ˈæp.əl",
            tags: ["中考"],
            chineseDefinitions: ["n. 苹果"],
            englishDefinitions: ["n. fruit"],
            inflection: nil
        )
        var localDictPhase = TranslationSession.Phase(
            original: "apple",
            action: .translate,
            targetLanguage: .simplifiedChinese,
            engineSource: .localDictionary,
            origin: .capturedText,
            content: .done,
            translation: ""
        )
        localDictPhase.dictionaryEntry = entry
        let localID = try XCTUnwrap(store.add(phase: localDictPhase))
        let localRecord = try XCTUnwrap(store.favorites.first(where: { $0.id == localID }))
        XCTAssertEqual(localRecord.providerName, "本地词典")
        XCTAssertEqual(localRecord.original, "apple")
        XCTAssertEqual(localRecord.translation, entry.formattedSummary)

        var combinedDictPhase = TranslationSession.Phase(
            original: "apple",
            action: .translate,
            targetLanguage: .simplifiedChinese,
            providerProfileID: UUID(),
            providerProfileName: "OpenAI",
            origin: .capturedText,
            content: .done,
            translation: "在此句中指“苹果公司”。"
        )
        combinedDictPhase.dictionaryEntry = entry
        XCTAssertTrue(FavoriteEligibility.allows(phase: combinedDictPhase))
        let combinedID = try XCTUnwrap(store.add(phase: combinedDictPhase))
        let combinedRecord = try XCTUnwrap(store.favorites.first(where: { $0.id == combinedID }))
        XCTAssertEqual(
            combinedRecord.translation,
            "\(entry.formattedSummary)\n\n在此句中指“苹果公司”。"
        )
        XCTAssertTrue(FavoritesView.matches(combinedRecord, query: "ˈæp.əl"))
        XCTAssertTrue(FavoritesView.matches(combinedRecord, query: "苹果"))
        XCTAssertTrue(FavoritesView.matches(combinedRecord, query: "苹果公司"))
        XCTAssertFalse(FavoritesView.matches(combinedRecord, query: "无关词"))

        var summaryOnlyDonePhase = combinedDictPhase
        summaryOnlyDonePhase.resultID = UUID()
        summaryOnlyDonePhase.translation = "  \n"
        XCTAssertTrue(FavoriteEligibility.allows(phase: summaryOnlyDonePhase))
        let summaryOnlyID = try XCTUnwrap(store.add(phase: summaryOnlyDonePhase))
        let summaryOnlyRecord = try XCTUnwrap(store.favorites.first(where: { $0.id == summaryOnlyID }))
        XCTAssertEqual(summaryOnlyRecord.translation, entry.formattedSummary)
    }

    func testFavoritesRenderSelectedEmptySearchScreenshotAndUndoStates() async throws {
        await requireSoleGlanceInstance()
        let store = FavoriteStore(inMemory: true)
        let first = try XCTUnwrap(store.add(phase: TranslationSession.Phase(
            original: "How does a closure capture values?", action: .explain, targetLanguage: .simplifiedChinese,
            providerProfileName: "日常解释", content: .done,
            translation: "闭包可以记住它创建时周围的变量。\n\n## 一个例子\n把闭包想成一个随身带着小笔记本的函数：调用时，它仍能读取笔记本中的值。\n\n- 捕获：保留所需变量。\n- 调用：使用这些变量完成工作。"
        )))
        var screenshot = TranslationSession.Phase(
            original: "", action: .translate, targetLanguage: .english,
            providerProfileName: "代码与报错", content: .done, translation: "Build completed successfully."
        )
        screenshot.origin = .screenshot
        let imageID = try XCTUnwrap(store.add(phase: screenshot))
        let long = try XCTUnwrap(store.add(phase: TranslationSession.Phase(
            original: String(repeating: "This is a longer source paragraph for checking reading and scrolling.\n\n", count: 12),
            action: .translate, targetLanguage: .simplifiedChinese, providerProfileName: "日常解释", content: .done,
            translation: String(repeating: "这是一段较长的译文，用来检查完整内容能否阅读。窗口缩小后，文字应换行，底部操作仍然可达。\n\n", count: 15)
        )))
        let cases: [(String, UUID?, Bool, String, NSSize, Bool)] = [
            ("favorites-selected", first, true, "", DesignTokens.Favorites.initialSize, false),
            ("favorites-minimum", first, true, "", DesignTokens.Favorites.minimumSize, false),
            ("favorites-dark", first, true, "", DesignTokens.Favorites.initialSize, true),
            ("favorites-unselected", nil, false, "", DesignTokens.Favorites.initialSize, false),
            ("favorites-no-results", first, true, "不存在的关键词", DesignTokens.Favorites.initialSize, false),
            ("favorites-screenshot", imageID, true, "", DesignTokens.Favorites.initialSize, false),
            ("favorites-long", long, true, "", DesignTokens.Favorites.minimumSize, false),
        ]
        for (name, selected, autoSelectFirst, query, size, dark) in cases {
            _ = try await capture(
                FavoritesView(
                    store: store,
                    initialQuery: query,
                    initialSelection: selected,
                    autoSelectFirst: autoSelectFirst
                ),
                name: name,
                size: size,
                dark: dark
            )
        }
        XCTAssertTrue(store.remove(first, allowsUndo: true))
        _ = try await capture(FavoritesView(store: store), name: "favorites-undo", size: DesignTokens.Favorites.minimumSize)
        store.undoDelete()
        XCTAssertEqual(store.favorites.count, 3)
        _ = try await capture(FavoritesView(store: FavoriteStore(inMemory: true)), name: "favorites-empty", size: DesignTokens.Favorites.initialSize)
    }

    func testFavoritesWindowCopyUndoDismissAndEmptySearchUnderBothMotionModes() async throws {
        await requireSoleGlanceInstance()
        let vault = ClipboardVault(pasteboard: .general)
        let savedClipboard = vault.save()
        defer { vault.restore(savedClipboard) }

        let firstTranslation = "第一条译文内容，供复制与撤销验证。"
        let secondTranslation = "第二条保留译文，用于验证筛选与列表常驻。"

        for reduceMotion in [false, true] {
            let store = FavoriteStore(inMemory: true)
            let firstID = try XCTUnwrap(store.add(phase: TranslationSession.Phase(
                original: "first source phrase",
                action: .translate,
                targetLanguage: .simplifiedChinese,
                providerProfileName: "日常解释",
                content: .done,
                translation: firstTranslation
            )))
            let secondID = try XCTUnwrap(store.add(phase: TranslationSession.Phase(
                original: "second source phrase",
                action: .explain,
                targetLanguage: .simplifiedChinese,
                providerProfileName: "日常解释",
                content: .done,
                translation: secondTranslation
            )))

            let window = NSWindow(
                contentViewController: NSHostingController(
                    rootView: FavoritesView(
                        store: store,
                        initialSelection: firstID,
                        reduceMotionOverride: reduceMotion
                    )
                )
            )
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(DesignTokens.Favorites.initialSize)
            window.center()
            defer { window.close() }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()

            let contentView = try XCTUnwrap(window.contentView)
            await waitUntil {
                self.nativeAccessibleElement(containing: "复制译文", role: .button, in: window) != nil
                    && self.nativeAccessibleElement(containing: "删除", role: .button, in: window) != nil
                    && self.nativeAccessibleElement(containing: "翻译收藏列表", in: window) != nil
                    && self.nativeAccessibleElement(containing: firstTranslation, in: window) != nil
                    && !self.nativeSearchFields(in: contentView).isEmpty
                    && !self.nativeTableViews(in: contentView).isEmpty
            }

            let initialTableView = try XCTUnwrap(nativeTableViews(in: contentView).first)
            XCTAssertNil(
                nativeAccessibleElement(containing: "已复制", in: window),
                "初始态不应泄漏隐藏的“已复制”占位文本 (reduceMotion=\(reduceMotion))"
            )

            let copyButtonBefore = try XCTUnwrap(
                nativeAccessibleElement(containing: "复制译文", role: .button, in: window)
            )
            let copyFrameBefore = try XCTUnwrap(accessibleFrame(of: copyButtonBefore))
            XCTAssertGreaterThan(copyFrameBefore.width, 0)
            XCTAssertTrue(pressNativeButton(copyButtonBefore))

            await waitUntil {
                NSPasteboard.general.string(forType: .string) == firstTranslation
                    && self.nativeAccessibleElement(containing: "已复制", role: .button, in: window) != nil
                    && self.nativeAccessibleElement(containing: "复制译文", in: window) == nil
            }
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), firstTranslation)
            XCTAssertNil(
                nativeAccessibleElement(containing: "复制译文", in: window),
                "复制成功后不应泄漏隐藏的“复制译文”占位文本 (reduceMotion=\(reduceMotion))"
            )
            let copyButtonAfter = try XCTUnwrap(
                nativeAccessibleElement(containing: "已复制", role: .button, in: window)
            )
            let copyFrameAfter = try XCTUnwrap(accessibleFrame(of: copyButtonAfter))
            XCTAssertEqual(
                copyFrameAfter.width,
                copyFrameBefore.width,
                accuracy: 0.5,
                "复制按钮在“复制译文”与“已复制”间切换时宽度必须保持稳定 (reduceMotion=\(reduceMotion))"
            )

            let deleteButton = try XCTUnwrap(
                nativeAccessibleElement(containing: "删除", role: .button, in: window)
            )
            XCTAssertTrue(pressNativeButton(deleteButton))
            await waitUntil {
                store.favorites.count == 1
                    && store.recentlyDeleted?.id == firstID
                    && self.nativeAccessibleElement(containing: "已删除一条收藏", in: window) != nil
                    && self.nativeAccessibleElement(containing: "撤销", role: .button, in: window) != nil
                    && self.nativeAccessibleElement(containing: "关闭撤销提示", role: .button, in: window) != nil
                    && self.nativeAccessibleElement(containing: "选择一条收藏", in: window) != nil
            }

            let undoButton = try XCTUnwrap(
                nativeAccessibleElement(containing: "撤销", role: .button, in: window)
            )
            XCTAssertTrue(pressNativeButton(undoButton))
            await waitUntil {
                store.favorites.count == 2
                    && store.recentlyDeleted == nil
                    && self.nativeAccessibleElement(containing: "已删除一条收藏", in: window) == nil
                    && self.nativeAccessibleElement(containing: "撤销", role: .button, in: window) == nil
                    && self.nativeAccessibleElement(containing: "关闭撤销提示", role: .button, in: window) == nil
                    && self.nativeAccessibleElement(containing: "复制译文", role: .button, in: window) != nil
                    && self.nativeAccessibleElement(containing: firstTranslation, in: window) != nil
            }
            XCTAssertNil(nativeAccessibleElement(containing: "已复制", in: window))

            let deleteAgainButton = try XCTUnwrap(
                nativeAccessibleElement(containing: "删除", role: .button, in: window)
            )
            XCTAssertTrue(pressNativeButton(deleteAgainButton))
            await waitUntil {
                store.favorites.count == 1
                    && store.recentlyDeleted?.id == firstID
                    && self.nativeAccessibleElement(containing: "关闭撤销提示", role: .button, in: window) != nil
            }

            let dismissUndoButton = try XCTUnwrap(
                nativeAccessibleElement(containing: "关闭撤销提示", role: .button, in: window)
            )
            XCTAssertTrue(pressNativeButton(dismissUndoButton))
            await waitUntil {
                store.recentlyDeleted == nil
                    && self.nativeAccessibleElement(containing: "已删除一条收藏", in: window) == nil
                    && self.nativeAccessibleElement(containing: "撤销", role: .button, in: window) == nil
                    && self.nativeAccessibleElement(containing: "关闭撤销提示", role: .button, in: window) == nil
            }
            XCTAssertEqual(store.favorites.map(\.id), [secondID], "关闭撤销提示不应恢复已删除条目")

            let searchField = try XCTUnwrap(nativeSearchFields(in: contentView).first)
            searchField.stringValue = "不存在的关键词"
            XCTAssertTrue(searchField.sendAction(try XCTUnwrap(searchField.action), to: searchField.target))

            await waitUntil {
                self.countAccessibleElements(containing: "没有匹配的收藏", in: window) == 1
                    && self.nativeAccessibleElement(containing: "清除搜索", role: .button, in: window) != nil
                    && self.nativeAccessibleElement(containing: "找到 0 条收藏", in: window) != nil
                    && self.nativeAccessibleElement(containing: "翻译收藏列表", in: window) != nil
                    && initialTableView.numberOfRows == 0
            }
            XCTAssertTrue(
                nativeTableViews(in: contentView).first === initialTableView,
                "搜索无结果时列表应保持常驻，不销毁重建 (reduceMotion=\(reduceMotion))"
            )

            let clearSearchButton = try XCTUnwrap(
                nativeAccessibleElement(containing: "清除搜索", role: .button, in: window)
            )
            XCTAssertTrue(pressNativeButton(clearSearchButton))

            await waitUntil {
                searchField.stringValue.isEmpty
                    && self.nativeAccessibleElement(containing: "没有匹配的收藏", in: window) == nil
                    && self.nativeAccessibleElement(containing: "清除搜索", role: .button, in: window) == nil
                    && self.nativeAccessibleElement(containing: "1 条收藏", in: window) != nil
                    && initialTableView.numberOfRows == 1
            }
            XCTAssertNotNil(
                nativeAccessibleElement(containing: "翻译收藏列表", in: window),
                "清除搜索后列表应继续挂载 (reduceMotion=\(reduceMotion))"
            )
            let tableViewAfterClear = try XCTUnwrap(nativeTableViews(in: contentView).first)
            XCTAssertTrue(
                tableViewAfterClear === initialTableView,
                "清除搜索后列表实例应保持一致 (reduceMotion=\(reduceMotion))"
            )
            await waitUntil {
                tableViewAfterClear.layoutSubtreeIfNeeded()
                guard let row = tableViewAfterClear.rowView(atRow: 0, makeIfNecessary: false) else { return false }
                return self.nativeAccessibleElement(containing: secondTranslation, in: row) != nil
            }
            let restoredRow = try XCTUnwrap(
                tableViewAfterClear.rowView(atRow: 0, makeIfNecessary: false),
                "清除搜索后列表应渲染恢复的收藏行 (reduceMotion=\(reduceMotion))"
            )
            XCTAssertNotNil(
                nativeAccessibleElement(containing: secondTranslation, in: restoredRow),
                "清除搜索后列表行应展示剩余收藏的译文 (reduceMotion=\(reduceMotion))"
            )
        }
    }

    func testFavoritesAutoSelectsLatestAndUsesResultCopyLabelForExplainEntries() async throws {
        await requireSoleGlanceInstance()
        let store = FavoriteStore(inMemory: true)
        _ = try XCTUnwrap(store.add(phase: TranslationSession.Phase(
            original: "older",
            action: .translate,
            targetLanguage: .simplifiedChinese,
            providerProfileName: "默认",
            content: .done,
            translation: "旧译文"
        )))
        try await Task.sleep(for: .milliseconds(20))
        let latestExplain = "最新解释结果。"
        _ = try XCTUnwrap(store.add(phase: TranslationSession.Phase(
            original: "closure",
            action: .explain,
            targetLanguage: .simplifiedChinese,
            providerProfileName: "日常解释",
            content: .done,
            translation: latestExplain
        )))

        let window = NSWindow(
            contentViewController: NSHostingController(rootView: FavoritesView(store: store))
        )
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(DesignTokens.Favorites.initialSize)
        window.center()
        defer { window.close() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()

        await waitUntil {
            self.nativeAccessibleElement(containing: latestExplain, in: window) != nil
                && self.nativeAccessibleElement(containing: "复制结果", role: .button, in: window) != nil
        }
        XCTAssertNil(nativeAccessibleElement(containing: "复制译文", role: .button, in: window))
    }

    func testRemoveWithoutUndoPreservesActiveRecentlyDeletedUndoBanner() throws {
        let store = FavoriteStore(inMemory: true)
        let firstPhase = TranslationSession.Phase(
            original: "one", action: .translate, targetLanguage: .simplifiedChinese,
            providerProfileName: "默认方案", content: .done, translation: "一"
        )
        let secondPhase = TranslationSession.Phase(
            original: "two", action: .translate, targetLanguage: .simplifiedChinese,
            providerProfileName: "默认方案", content: .done, translation: "二"
        )
        let firstID = try XCTUnwrap(store.add(phase: firstPhase))
        let secondID = try XCTUnwrap(store.add(phase: secondPhase))

        XCTAssertTrue(store.remove(firstID, allowsUndo: true))
        XCTAssertEqual(store.recentlyDeleted?.id, firstID)

        XCTAssertTrue(store.remove(secondID, allowsUndo: false))
        XCTAssertEqual(store.recentlyDeleted?.id, firstID, "不允许撤销的删除不得抹掉正在展示的撤销条目")

        store.undoDelete()
        XCTAssertEqual(store.favorites.map(\.id), [firstID])
        XCTAssertNil(store.recentlyDeleted)
    }

    func testNormalizedPreviewCollapsesNewlinesAndBlankLines() {
        let raw = PanelMarkdown.previewText("第一行。\n\n## 标题\n第二行\n\n- 要点")
        let normalized = FavoritesView.normalizedPreview(raw)
        XCTAssertFalse(normalized.contains("\n"))
        XCTAssertEqual(normalized, "第一行。 标题 第二行 要点")
    }

    func testFavoritesSchemaV1AndMigrationPlanPersistNormally() throws {
        XCTAssertEqual(FavoritesSchemaV1.versionIdentifier, .init(1, 0, 0))
        XCTAssertEqual(FavoritesMigrationPlan.schemas.count, 1)

        let store = FavoriteStore(inMemory: true)
        let phase = TranslationSession.Phase(
            original: "schema check",
            action: .translate,
            targetLanguage: .simplifiedChinese,
            providerProfileName: "默认方案",
            content: .done,
            translation: "结构校验"
        )
        let savedID = try XCTUnwrap(store.add(phase: phase))
        XCTAssertEqual(store.favorites.map(\.id), [savedID])
        XCTAssertEqual(store.favorites.first?.translation, "结构校验")
    }

    private func nativeSearchFields(in view: NSView) -> [NSSearchField] {
        (view as? NSSearchField).map { [$0] } ?? view.subviews.flatMap { nativeSearchFields(in: $0) }
    }

    private func nativeTableViews(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { nativeTableViews(in: $0) }
    }

    private func accessibleFrame(of element: NSObject) -> NSRect? {
        (element as? NSAccessibilityElementProtocol)?.accessibilityFrame()
    }

    private func countAccessibleElements(containing text: String, in element: NSObject) -> Int {
        func value(_ name: String) -> AnyObject? {
            let selector = NSSelectorFromString(name)
            guard element.responds(to: selector) else { return nil }
            return element.perform(selector)?.takeUnretainedValue()
        }
        func textValue(_ name: String) -> String? {
            if let string = value(name) as? String { return string }
            if let attributed = value(name) as? NSAttributedString { return attributed.string }
            return nil
        }
        let matchesSelf = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "title"].contains {
            textValue($0)?.contains(text) == true
        }
        let childrenCount = (value("accessibilityChildren") as? [NSObject] ?? []).reduce(0) { partial, child in
            partial + countAccessibleElements(containing: text, in: child)
        }
        return (matchesSelf ? 1 : 0) + childrenCount
    }

    @discardableResult
    private func capture<V: View>(_ root: V, name: String, size: NSSize, dark: Bool = false) async throws -> NSView {
        let host = NSHostingView(rootView: root.preferredColorScheme(dark ? .dark : .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, size.width, accuracy: 1)
        XCTAssertEqual(host.bounds.height, size.height, accuracy: 1)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if NativeUIReviewCapture.savesReviewArtifacts {
            let folder = URL(fileURLWithPath: "/tmp/glance-workspace-review")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
        }
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(bitmap)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return host
    }
}
