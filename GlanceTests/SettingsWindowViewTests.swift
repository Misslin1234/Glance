import AppKit
import Observation
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class SettingsWindowViewTests: ProviderEditorTestCase {
    func testAnthropicCapacityFieldRendersAtMinimumAndDarkSizes() async throws {
        await requireSoleGlanceInstance()
        let application = NSApplication.shared
        let previousAppearance = application.appearance
        store.appearanceMode = .light
        let appearance = AppAppearanceController(store: store, application: application)
        appearance.start()
        let window = makeWindow(section: .services, size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight), followsAppAppearance: true)
        defer {
            window.close()
            application.appearance = previousAppearance
        }
        let view = try XCTUnwrap(window.contentView)
        await waitUntil { nativeAccessibleElement(containing: "模型名称", in: window) != nil }
        XCTAssertNil(nativeAccessibleElement(containing: "最大输出容量（tokens）", in: window), "OpenAI 不展示必填协议容量")
        editor.selectProtocol(.anthropic)
        await waitUntil { nativeAccessibleElement(containing: "最大输出容量（tokens）", role: .textField, in: window) != nil }
        XCTAssertNotNil(nativeAccessibleElement(containing: "最大输出容量（tokens）", role: .textField, in: window))
        scrollConfigurationToBottom(view)
        try await Task.sleep(for: .milliseconds(150))
        try NativeUIReviewCapture.save(view, name: "provider-capacity-minimum-auto")

        var draft = editor.selectedDraft
        draft.anthropicMaxOutputTokensText = "not-a-number"
        editor.edit(draft)
        await waitUntil { nativeAccessibleElement(containing: ProviderProfileDraft.invalidAnthropicMaxOutputTokensMessage, in: window) != nil }
        XCTAssertNotNil(nativeAccessibleElement(containing: ProviderProfileDraft.invalidAnthropicMaxOutputTokensMessage, in: window))
        scrollConfigurationToBottom(view)
        try await Task.sleep(for: .milliseconds(150))
        try NativeUIReviewCapture.save(view, name: "provider-capacity-minimum-invalid")

        draft.anthropicMaxOutputTokensText = "131072"
        editor.edit(draft)
        store.appearanceMode = .dark
        window.setContentSize(NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight))
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
        XCTAssertNil(window.appearance, "真实外观偏好应由应用传给未覆盖的窗口")
        scrollConfigurationToBottom(view)
        try NativeUIReviewCapture.save(view, name: "provider-capacity-dark-configured")
        XCTAssertTrue(editor.selectedDraft.isComplete)
        withExtendedLifetime(appearance) {}
    }

    func testClosingSettingsCancelsTestAndReopeningRetainsDraft() async throws {
        await requireSoleGlanceInstance()
        service.hangs = true
        var draft = editor.selectedDraft
        draft.model = "retained-draft"
        editor.edit(draft)
        editor.startTest()
        await waitUntil { self.service.lastModel != nil }
        let window = makeWindow(section: .services, size: NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight))
        window.close()
        await waitUntil { self.editor.testSession?.phase?.content == .cancelled }
        XCTAssertEqual(editor.selectedDraft.model, "retained-draft")
        XCTAssertTrue(editor.isDirty)
        let reopened = makeWindow(section: .services, size: NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight))
        XCTAssertEqual(editor.selectedDraft.model, "retained-draft")
        reopened.close()
    }

    func testSettingsRenderAtStandardMinimumAndDarkSizes() async throws {
        await requireSoleGlanceInstance()
        editor.add()
        var second = editor.selectedDraft
        second.name = "代码与报错"
        second.apiProtocol = .anthropic
        second.baseURL = "https://api.example.com"
        second.model = "example-code-model"
        editor.edit(second)
        XCTAssertTrue(editor.save())
        editor.select(store.defaultProviderProfile.id)
        var first = editor.selectedDraft
        first.model = "example-explain-model"
        editor.edit(first)
        var configurations: [(String, SettingsSection, NSSize, Bool)] = [
            ("services", .services, NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight), false),
            ("services-minimum", .services, NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight), false),
            ("services-dark", .services, NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight), true),
            ("services-error", .services, NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight), false),
            ("general", .general, NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight), false),
            ("shortcuts", .shortcuts, NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight), false),
            ("translation", .translation, NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight), false),
            ("actions", .actions, NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight), false),
            ("glossary", .glossary, NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight), false),
        ]
        for section in SettingsSection.allCases where section != .services {
            configurations.append(("\(section)-minimum", section, NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight), false))
            configurations.append(("\(section)-dark", section, NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight), true))
        }
        configurations.append(("actions-three", .actions, NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight), false))
        configurations.append(("glossary-conflict", .glossary, NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight), false))
        configurations.append(("actions-empty", .actions, NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight), false))
        store.addCustomAction()
        var action = store.customActions[0]
        action.name = "总结"
        action.prompt = "用三句话说明重点，适合没有背景的读者。"
        store.updateCustomAction(action)
        store.addGlossaryEntry()
        store.glossary[0].source = "closure"
        store.glossary[0].translation = "闭包"
        for (name, section, size, dark) in configurations {
            if name == "actions-empty" { store.customActions = [] }
            if name == "actions-three" {
                store.addCustomAction()
                store.addCustomAction()
                var action = store.customActions[1]
                action.name = "地道英文"
                action.prompt = "用自然的英文改写这段文字。"
                store.updateCustomAction(action)
            }
            if name == "glossary-conflict" {
                store.addGlossaryEntry()
                store.glossary[1].source = "closure"
                store.glossary[1].translation = "匿名函数"
                store.glossary[1].target = store.glossary[0].target
            }
            if name == "services-error" {
                service.failure = SettingsTestError.unavailable
                editor.startTest()
                await waitUntil {
                    if case .failed = self.editor.testSession?.phase?.content { return true }
                    return false
                }
            }
            let session = SettingsSession(store: store, initialSection: section, providerEditor: editor)
            let window = makeWindow(size: size, dark: dark, session: session)
            try await Task.sleep(for: .milliseconds(150))
            let view = try XCTUnwrap(window.contentView)
            view.layoutSubtreeIfNeeded()
            if name == "services-error", let scroll = scrollViews(in: view).max(by: {
                $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height
            }),
               let document = scroll.documentView {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentView.bounds.height)))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for: .milliseconds(150))
            }
            XCTAssertEqual(view.bounds.width, size.width, accuracy: 1)
            XCTAssertEqual(session.selectedSection, section, "展示时不应自行切换分类")
            if [.services, .translation, .glossary].contains(section) {
                let buttons = dropdownButtons(in: view)
                XCTAssertFalse(buttons.isEmpty, "设置分类应包含下拉选择器")
                for button in buttons {
                    XCTAssertTrue(button.pullsDown, "选项应从按钮边缘展开，而非对齐当前值覆盖按钮")
                    XCTAssertEqual(button.preferredEdge, button.isFlipped ? .maxY : .minY)
                }
            }
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if NativeUIReviewCapture.savesReviewArtifacts {
                let folder = URL(fileURLWithPath: "/tmp/glance-settings-review")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                    to: folder.appendingPathComponent("\(name).png"))
                // 标题栏问题必须包含真正的 AppKit 窗口外壳，不能只截 SwiftUI 内容。
                if section == .actions, let frameView = view.superview {
                    let frameBitmap = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
                    frameView.cacheDisplay(in: frameView.bounds, to: frameBitmap)
                    try XCTUnwrap(frameBitmap.representation(using: .png, properties: [:])).write(
                        to: folder.appendingPathComponent("\(name)-window.png"))
                }
            }
            let image = NSImage(size: view.bounds.size)
            image.addRepresentation(bitmap)
            let attachment = XCTAttachment(image: image)
            attachment.name = "设置-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
            if ["actions-minimum", "actions-dark", "services-minimum", "services-dark"].contains(name) {
                let focusWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                                           styleMask: [.titled], backing: .buffered, defer: false)
                focusWindow.isReleasedWhenClosed = false
                focusWindow.makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .milliseconds(150))
                XCTAssertFalse(window.isKeyWindow)
                try NativeUIReviewCapture.save(view, name: "settings-\(name)-inactive")
                focusWindow.close()
            }
            window.close()
        }
    }

    func testGlossarySearchKeepsGlobalConflictsAndAddingClearsFilterAndFocusesNewEntry() async throws {
        await requireSoleGlanceInstance()
        store.glossary = [
            GlossaryEntry(source: "closure", translation: "闭包"),
            GlossaryEntry(source: "closure", translation: "匿名函数"),
            GlossaryEntry(source: "capture", translation: "捕获")
        ]
        let window = makeWindow(section: .glossary, size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight))
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        await waitUntil { nativeSearchFields(in: view).count == 1 }
        let search = try XCTUnwrap(nativeSearchFields(in: view).first)
        search.stringValue = "匿名函数"
        XCTAssertTrue(search.sendAction(try XCTUnwrap(search.action), to: search.target))
        await waitUntil { dropdownButtons(in: view).count == 1 }
        XCTAssertEqual(store.glossary.count, 3, "搜索不能改写术语数据")
        await waitUntil { nativeAccessibleElement(containing: "同一原文与目标语言", in: window) != nil }
        try NativeUIReviewCapture.save(view, name: "glossary-filtered-conflict")
        search.stringValue = "no-such-term"
        XCTAssertTrue(search.sendAction(try XCTUnwrap(search.action), to: search.target))
        await waitUntil { dropdownButtons(in: view).isEmpty }
        try NativeUIReviewCapture.save(view, name: "glossary-no-results")
        let add = try XCTUnwrap(nativeAccessibleElement(containing: "添加术语", role: .button, in: window))
        XCTAssertTrue(pressNativeButton(add))
        await waitUntil { store.glossary.count == 4 && search.stringValue.isEmpty }
        await waitUntil { window.firstResponder is NSTextView }
        let fieldEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        fieldEditor.insertText("new-term", replacementRange: fieldEditor.selectedRange())
        await waitUntil { self.store.glossary.last?.source == "new-term" }
        XCTAssertEqual(store.glossary.last?.source, "new-term", "新增后应聚焦新术语而不是搜索框或旧条目")
        XCTAssertEqual(store.glossary.first?.source, "closure")
    }

    func testGlossaryEditingSurvivesItsSearchMatchAndConflictContextReturnsToSearch() async throws {
        await requireSoleGlanceInstance()
        store.glossary = [
            GlossaryEntry(source: "closure", translation: "闭包"),
            GlossaryEntry(source: "closure", translation: "匿名函数"),
            GlossaryEntry(source: "capture", translation: "捕获")
        ]
        let editedID = store.glossary[1].id
        let window = makeWindow(section: .glossary, size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight))
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        await waitUntil { nativeSearchFields(in: view).count == 1 }
        let search = try XCTUnwrap(nativeSearchFields(in: view).first)
        search.stringValue = "匿名函数"
        XCTAssertTrue(search.sendAction(try XCTUnwrap(search.action), to: search.target))
        await waitUntil { dropdownButtons(in: view).count == 1 }
        await waitUntil { nativeAccessibleElement(containing: "查看冲突", role: .button, in: window) != nil }
        let conflict = try XCTUnwrap(nativeAccessibleElement(containing: "查看冲突", role: .button, in: window))
        XCTAssertTrue(pressNativeButton(conflict))
        await waitUntil { dropdownButtons(in: view).count == 2 }
        XCTAssertEqual(search.stringValue, "匿名函数")
        try NativeUIReviewCapture.save(view, name: "glossary-conflict-context")
        await waitUntil { nativeAccessibleElement(containing: "返回搜索结果", role: .button, in: window) != nil }
        XCTAssertTrue(pressNativeButton(try XCTUnwrap(nativeAccessibleElement(containing: "返回搜索结果", role: .button, in: window))))
        await waitUntil { dropdownButtons(in: view).count == 1 }
        let field = try XCTUnwrap(nativeTextFields(in: view).first { !($0 is NSSearchField) && $0.stringValue == "匿名函数" })
        XCTAssertTrue(window.makeFirstResponder(field))
        field.selectText(nil)
        await waitUntil { window.firstResponder is NSTextView }
        try await Task.sleep(for: .milliseconds(150))
        let fieldEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        fieldEditor.setSelectedRange(NSRange(location: 0, length: fieldEditor.string.utf16.count))
        fieldEditor.insertText("闭", replacementRange: fieldEditor.selectedRange())
        await waitUntil { self.store.glossary.first { $0.id == editedID }?.translation == "闭" }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(dropdownButtons(in: view).count, 1, "编辑字段不再命中搜索也要保留当前行")
        XCTAssertTrue(window.firstResponder === fieldEditor)
        fieldEditor.insertText("包", replacementRange: fieldEditor.selectedRange())
        await waitUntil { self.store.glossary.first { $0.id == editedID }?.translation == "闭包" }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(dropdownButtons(in: view).count, 1)
        XCTAssertTrue(window.firstResponder === fieldEditor)
        try NativeUIReviewCapture.save(view, name: "glossary-editing-filtered")
        window.makeFirstResponder(search)
        await waitUntil { dropdownButtons(in: view).isEmpty }
        search.stringValue = ""
        XCTAssertTrue(search.sendAction(try XCTUnwrap(search.action), to: search.target))
        await waitUntil { dropdownButtons(in: view).count == 3 }
        XCTAssertEqual(store.glossary.count, 3)
        XCTAssertTrue(GlossaryEntry.conflictingIDs(in: store.glossary).isEmpty)
        search.stringValue = "capture"
        XCTAssertTrue(search.sendAction(try XCTUnwrap(search.action), to: search.target))
        await waitUntil { dropdownButtons(in: view).count == 1 }
        let sourceField = try XCTUnwrap(nativeTextFields(in: view).first { !($0 is NSSearchField) && $0.stringValue == "capture" })
        XCTAssertTrue(window.makeFirstResponder(sourceField))
        sourceField.selectText(nil)
        try await Task.sleep(for: .milliseconds(150))
        let sourceEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        sourceEditor.insertText("捕获", replacementRange: NSRange(location: 0, length: sourceEditor.string.utf16.count))
        await waitUntil { self.store.glossary.last?.source == "捕获" }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(dropdownButtons(in: view).count, 1, "原文编辑同样保留当前行")
        XCTAssertTrue(window.firstResponder === sourceEditor)
        window.makeFirstResponder(search)
        await waitUntil { dropdownButtons(in: view).isEmpty }
    }

    func testMinimumServiceWindowOffersTestWithoutSavingDraft() async throws {
        await requireSoleGlanceInstance()
        var draft = editor.selectedDraft
        draft.model = "unsaved-test-model"
        editor.edit(draft)
        let savedModel = store.settings.model
        let window = makeWindow(section: .services, size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight))
        defer { window.close() }
        await waitUntil { nativeAccessibleElement(containing: "测试连接", role: .button, in: window) != nil }
        let button = try XCTUnwrap(nativeAccessibleElement(containing: "测试连接", role: .button, in: window))
        XCTAssertTrue(pressNativeButton(button))
        await waitUntil { self.service.lastModel == "unsaved-test-model" }
        XCTAssertEqual(store.settings.model, savedModel, "测试不能提交草稿")
        XCTAssertTrue(editor.isDirty)
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "services-test-minimum")
        editor.stopTest()
    }

    func testServiceEditingControlsUseDraftRulesWithoutSaving() async throws {
        await requireSoleGlanceInstance()
        var draft = editor.selectedDraft
        draft.baseURL = "https://custom.example"
        draft.model = "custom-model"
        editor.edit(draft)
        XCTAssertTrue(editor.save())
        let saved = editor.selectedDraft
        let window = makeWindow(section: .services, size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight))
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        await waitUntil { dropdownButtons(in: view).count == 1 }
        let menu = try XCTUnwrap(dropdownButtons(in: view).first?.menu)
        let option = try XCTUnwrap(menu.items.first { $0.tag == APIProtocol.allCases.firstIndex(of: .anthropic) })
        menu.performActionForItem(at: menu.index(of: option))
        await waitUntil { self.editor.selectedDraft.apiProtocol == .anthropic }
        XCTAssertEqual(editor.selectedDraft.baseURL, saved.baseURL)
        XCTAssertEqual(editor.selectedDraft.model, saved.model)

        await waitUntil { nativeAccessibleElement(containing: "填入协议默认值", role: .button, in: window) != nil }
        let fillDefaults = try XCTUnwrap(nativeAccessibleElement(containing: "填入协议默认值", role: .button, in: window))
        XCTAssertTrue(pressNativeButton(fillDefaults))
        await waitUntil { self.editor.selectedDraft.model == APIProtocol.anthropic.defaultModel }
        XCTAssertEqual(editor.selectedDraft.baseURL, APIProtocol.anthropic.defaultBaseURL)

        let nameField = try XCTUnwrap(nativeTextFields(in: view).first { $0.stringValue == saved.name })
        XCTAssertTrue(window.makeFirstResponder(nameField))
        nameField.selectText(nil)
        let fieldEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        fieldEditor.insertText(" \t", replacementRange: fieldEditor.selectedRange())
        await waitUntil { self.editor.nameValidationMessage != nil }
        await waitUntil { nativeAccessibleElement(containing: "名称不能为空", in: window) != nil }
        XCTAssertEqual(editor.nameValidationMessage, "名称不能为空")
        XCTAssertEqual(store.draft(for: saved.id), saved)
        XCTAssertTrue(editor.isDirty)
        try NativeUIReviewCapture.save(view, name: "provider-draft-editing")
    }

    func testNewActionStaysExpandedWhenItsInputBecomesComplete() async throws {
        await requireSoleGlanceInstance()
        store.customActions = []
        let window = makeWindow(section: .actions, size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight))
        defer { window.close() }
        await waitUntil { nativeAccessibleElement(containing: "添加动作", role: .button, in: window) != nil }
        XCTAssertTrue(pressNativeButton(try XCTUnwrap(nativeAccessibleElement(containing: "添加动作", role: .button, in: window))))
        await waitUntil { self.store.customActions.count == 1 }
        await waitUntil { window.firstResponder is NSTextView && self.store.customActions.count == 1 }
        let fieldEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        fieldEditor.insertText("总结", replacementRange: fieldEditor.selectedRange())
        await waitUntil { self.store.customActions.first?.name == "总结" }
        var action = try XCTUnwrap(store.customActions.first)
        action.prompt = "用三句话总结要点"
        store.updateCustomAction(action)
        await waitUntil { nativeAccessibleElement(containing: "删除动作", role: .button, in: window) != nil }
        XCTAssertTrue(store.customActions[0].isConfigured)
        XCTAssertNotNil(nativeAccessibleElement(containing: "删除动作", role: .button, in: window),
                        "填完字段不能自动收起正在编辑的动作")
        try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "actions-new-expanded")
    }

    func testProviderRecoveryRoutesExistingAndReopenedSettingsWithoutDiscardingDrafts() async throws {
        await requireSoleGlanceInstance()
        let originalProvider = editor.selectedID
        var draft = editor.selectedDraft
        draft.model = "unsaved-model"
        editor.edit(draft)
        editor.add()
        let otherProvider = editor.selectedID
        let otherDraft = editor.selectedDraft
        let session = SettingsSession(store: store, initialSection: .general, providerEditor: editor)
        var window = makeWindow(size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight),
            session: session)
        defer { window.close() }
        session.openProvider(originalProvider)
        await waitUntil { session.selectedSection == .services }
        await waitUntil { nativeAccessibleElement(containing: "测试连接", in: window) != nil }
        XCTAssertEqual(editor.selectedID, originalProvider)
        XCTAssertEqual(editor.selectedDraft.model, "unsaved-model")
        XCTAssertNotEqual(store.settings.model, "unsaved-model", "定位不能偷偷保存草稿")
        editor.select(otherProvider)
        XCTAssertEqual(editor.selectedDraft, otherDraft)
        session.selectedSection = .translation
        window.close()
        window = makeWindow(size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight),
            session: session)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(session.selectedSection, .translation, "普通重新打开设置应停留在上次分类")
        window.close()
        session.openProvider(originalProvider)
        window = makeWindow(size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight),
            session: session)
        await waitUntil { session.selectedSection == .services }
        await waitUntil { nativeAccessibleElement(containing: "测试连接", in: window) != nil }
        XCTAssertEqual(editor.selectedDraft.model, "unsaved-model")
    }

    func testAppearanceSettingUpdatesExistingSettingsWindowAndRendersAllChoices() async throws {
        await requireSoleGlanceInstance()
        let application = NSApplication.shared
        let previous = application.appearance
        defer { application.appearance = previous }
        let appearance = AppAppearanceController(store: store, application: application)
        appearance.start()
        let window = makeWindow(section: .general, size: NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight), followsAppAppearance: true)
        defer { window.close() }
        for mode in [AppAppearanceMode.light, .dark, .system] {
            store.appearanceMode = mode
            try await Task.sleep(for: .milliseconds(180))
            if let expected = mode.appearance {
                XCTAssertEqual(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), expected.name)
            } else {
                XCTAssertNil(application.appearance, "跟随系统需要清除应用外观覆盖")
            }
            XCTAssertNil(window.appearance, "窗口不能固定外观，否则恢复跟随系统时仍停留在旧主题")
            try NativeUIReviewCapture.save(try XCTUnwrap(window.contentView), name: "appearance-general-\(mode.rawValue)")
        }
        withExtendedLifetime(appearance) {}
    }

    func testProviderSettingsTransitionsUpdateSelectionProtocolAndStatusAccessibility() async throws {
        await requireSoleGlanceInstance()
        let firstID = editor.selectedID
        editor.add()
        let secondID = editor.selectedID
        var second = editor.selectedDraft
        second.name = "代码与报错"
        second.apiProtocol = .openAI
        second.baseURL = "https://api.example.com"
        second.model = "example-code-model"
        second.apiKey = "second-key"
        editor.edit(second)
        XCTAssertTrue(editor.save())

        func makeProviderWindow(reduceMotion: Bool) -> NSWindow {
            let window = NSWindow(
                contentViewController: NSHostingController(
                    rootView: ProviderSettingsView(editor: editor, reduceMotionOverride: reduceMotion)
                )
            )
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight))
            window.center()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }

        for reduceMotion in [false, true] {
            editor.select(firstID)
            editor.restore()
            XCTAssertFalse(editor.isDirty)
            XCTAssertNil(editor.feedback)
            XCTAssertEqual(editor.selectedDraft.apiProtocol, .openAI)

            let window = makeProviderWindow(reduceMotion: reduceMotion)
            defer { window.close() }

            await waitUntil {
                nativeAccessibleElement(containing: "日常解释", role: .button, in: window) != nil
                    && nativeAccessibleElement(containing: "代码与报错", role: .button, in: window) != nil
            }

            let initialFirst = try XCTUnwrap(nativeAccessibleElement(containing: "日常解释", role: .button, in: window))
            let initialSecond = try XCTUnwrap(nativeAccessibleElement(containing: "代码与报错", role: .button, in: window))
            XCTAssertTrue(isNativeElementSelected(initialFirst), "初始默认方案行应处于选中状态")
            XCTAssertFalse(isNativeElementSelected(initialSecond), "未选中的第二方案行不应处于选中状态")
            XCTAssertFalse(
                hasExactNativeAccessibleButton("默认方案", in: window),
                "默认方案不再展示禁用状态的灰色「默认方案」按钮"
            )
            XCTAssertNil(
                nativeAccessibleElement(containing: "设为默认", role: .button, in: window),
                "当前已是默认方案时不显示「设为默认」按钮"
            )
            XCTAssertEqual(ProviderSettingsView.footerHeight, 52)

            XCTAssertTrue(pressNativeButton(initialSecond))
            await waitUntil { self.editor.selectedID == secondID }
            await waitUntil {
                guard let firstButton = nativeAccessibleElement(containing: "日常解释", role: .button, in: window),
                      let secondButton = nativeAccessibleElement(containing: "代码与报错", role: .button, in: window)
                else { return false }
                return isNativeElementSelected(secondButton)
                    && !isNativeElementSelected(firstButton)
                    && nativeAccessibleElement(containing: "设为默认", role: .button, in: window) != nil
            }
            let afterSwitchFirst = try XCTUnwrap(nativeAccessibleElement(containing: "日常解释", role: .button, in: window))
            let afterSwitchSecond = try XCTUnwrap(nativeAccessibleElement(containing: "代码与报错", role: .button, in: window))
            XCTAssertFalse(isNativeElementSelected(afterSwitchFirst))
            XCTAssertTrue(isNativeElementSelected(afterSwitchSecond))
            XCTAssertNotNil(
                nativeAccessibleElement(containing: "设为默认", role: .button, in: window),
                "已保存且非默认的完整方案应在配置卡右上角提供「设为默认」"
            )

            let backToFirst = try XCTUnwrap(nativeAccessibleElement(containing: "日常解释", role: .button, in: window))
            XCTAssertTrue(pressNativeButton(backToFirst))
            await waitUntil { self.editor.selectedID == firstID }
            await waitUntil {
                guard let firstButton = nativeAccessibleElement(containing: "日常解释", role: .button, in: window),
                      let secondButton = nativeAccessibleElement(containing: "代码与报错", role: .button, in: window)
                else { return false }
                return isNativeElementSelected(firstButton) && !isNativeElementSelected(secondButton)
            }

            await waitUntil { hasExactNativeAccessibleText("已保存", in: window) }
            XCTAssertTrue(hasExactNativeAccessibleText("已保存", in: window), "干净草稿应展示已保存状态")
            XCTAssertNil(nativeAccessibleElement(containing: "未保存", in: window), "干净草稿不得泄漏未保存候选文本")
            XCTAssertNil(nativeAccessibleElement(containing: "最大输出容量（tokens）", in: window), "OpenAI 协议下不得暴露容量字段")

            editor.selectProtocol(.anthropic)
            await waitUntil {
                nativeAccessibleElement(containing: "最大输出容量（tokens）", role: .textField, in: window) != nil
            }
            await waitUntil {
                hasExactNativeAccessibleText("未保存", in: window)
                    && !hasExactNativeAccessibleText("已保存", in: window)
            }
            XCTAssertNotNil(nativeAccessibleElement(containing: "最大输出容量（tokens）", role: .textField, in: window))
            XCTAssertTrue(hasExactNativeAccessibleText("未保存", in: window), "切换协议后状态应切为未保存")
            XCTAssertFalse(hasExactNativeAccessibleText("已保存", in: window), "未保存态不得泄漏已保存候选文本")

            editor.selectProtocol(.openAI)
            await waitUntil {
                nativeAccessibleElement(containing: "最大输出容量（tokens）", in: window) == nil
            }
            XCTAssertNil(nativeAccessibleElement(containing: "最大输出容量（tokens）", in: window), "切回 OpenAI 后容量字段不得残留于无障碍树")

            editor.restore()
            await waitUntil {
                hasExactNativeAccessibleText("已保存", in: window)
                    && nativeAccessibleElement(containing: "未保存", in: window) == nil
            }

            var edited = editor.selectedDraft
            edited.model = reduceMotion ? "edited-reduce-motion" : "edited-standard-motion"
            editor.edit(edited)
            await waitUntil {
                hasExactNativeAccessibleText("未保存", in: window)
                    && !hasExactNativeAccessibleText("已保存", in: window)
            }
            XCTAssertTrue(hasExactNativeAccessibleText("未保存", in: window))
            XCTAssertFalse(hasExactNativeAccessibleText("已保存", in: window))

            editor.startTest()
            await waitUntil {
                nativeAccessibleElement(containing: "连接成功", in: window) != nil
                    && nativeAccessibleElement(containing: "连接测试成功。", in: window) != nil
            }
            XCTAssertNil(
                nativeAccessibleElement(containing: "查看结果", role: .button, in: window),
                "测试结果直接内联在配置卡内，不再展示「查看结果」跳转按钮"
            )

            editor.restore()
            await waitUntil {
                nativeAccessibleElement(containing: "连接成功", in: window) == nil
                    && hasExactNativeAccessibleText("已保存", in: window)
                    && nativeAccessibleElement(containing: "未保存", in: window) == nil
            }
            XCTAssertNil(nativeAccessibleElement(containing: "连接成功", in: window))
            XCTAssertTrue(hasExactNativeAccessibleText("已保存", in: window))
            XCTAssertNil(nativeAccessibleElement(containing: "未保存", in: window))
        }
    }

    func testLocalSystemTranslationCardRendersInstalledDownloadAndUnsupportedStates() async throws {
        await requireSoleGlanceInstance()
        let zhHantToEn = SystemLanguagePair(sourceCode: "zh-Hant", targetCode: "en")
        let enToZhHant = SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hant")
        let availabilityStore = SystemTranslationAvailabilityStore(
            port: StubSettingsSystemTranslationPort(statuses: [
                SystemLanguagePair(sourceCode: "en", targetCode: "zh-Hans"): .installed,
                SystemLanguagePair(sourceCode: "ja", targetCode: "zh-Hans"): .unsupported,
                SystemLanguagePair(sourceCode: "ko", targetCode: "zh-Hans"): .supportedNotInstalled,
                zhHantToEn: .supportedNotInstalled,
                enToZhHant: .supportedNotInstalled,
            ]),
            pollInterval: .seconds(60),
            maxPollAttempts: 5
        )
        await availabilityStore.warmAll()
        await availabilityStore.handleDownloadCompletion(.init(pair: zhHantToEn, elapsedMilliseconds: 8, succeeded: true))

        let window = makeWindow(
            section: .translation,
            size: NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight),
            availabilityStore: availabilityStore
        )
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        scrollConfigurationToBottom(view)

        await waitUntil {
            nativeAccessibleElement(containing: "本地极速翻译与截图", in: window) != nil
                && nativeAccessibleElement(containing: "优先使用本地极速翻译", in: window) != nil
                && nativeAccessibleElement(containing: "英语 ↔ 简体中文：已安装", in: window) != nil
                && nativeAccessibleElement(containing: "日语 ↔ 简体中文：系统不支持", in: window) != nil
                && nativeAccessibleElement(containing: "下载 韩语 ↔ 简体中文 语言包", role: .button, in: window) != nil
                && nativeAccessibleElement(containing: "繁体中文 ↔ 英语：后台下载中", in: window) != nil
                && nativeAccessibleElement(containing: "系统管理 繁体中文 ↔ 英语 语言包", role: .button, in: window) != nil
                && nativeAccessibleElement(containing: "重置 繁体中文 ↔ 英语 后台下载状态", role: .button, in: window) != nil
        }
        XCTAssertNotNil(nativeAccessibleElement(containing: "本地极速翻译与截图", in: window))
        XCTAssertNotNil(nativeAccessibleElement(containing: "优先使用本地极速翻译", in: window))
        XCTAssertNotNil(nativeAccessibleElement(containing: "英语 ↔ 简体中文：已安装", in: window))
        XCTAssertNil(nativeAccessibleElement(containing: "简体中文 → 英语", in: window))
        XCTAssertNotNil(nativeAccessibleElement(containing: "日语 ↔ 简体中文：系统不支持", in: window))
        XCTAssertNotNil(nativeAccessibleElement(containing: "下载 韩语 ↔ 简体中文 语言包", role: .button, in: window))
        XCTAssertNotNil(nativeAccessibleElement(containing: "繁体中文 ↔ 英语：后台下载中", in: window))
        XCTAssertNotNil(nativeAccessibleElement(containing: "系统管理 繁体中文 ↔ 英语 语言包", role: .button, in: window))

        let resetButton = try XCTUnwrap(nativeAccessibleElement(containing: "重置 繁体中文 ↔ 英语 后台下载状态", role: .button, in: window))
        XCTAssertTrue(pressNativeButton(resetButton))
        await waitUntil {
            nativeAccessibleElement(containing: "下载 繁体中文 ↔ 英语 语言包", role: .button, in: window) != nil
                && !availabilityStore.isDownloadingInBackground(zhHantToEn)
        }
        XCTAssertNotNil(nativeAccessibleElement(containing: "下载 繁体中文 ↔ 英语 语言包", role: .button, in: window))
        XCTAssertFalse(availabilityStore.isDownloadingInBackground(zhHantToEn))
        XCTAssertFalse(availabilityStore.isDownloadingInBackground(enToZhHant))
    }

    func testTranslationSettingsReadingTextSizeStepperBoundsAndReset() async throws {
        await requireSoleGlanceInstance()
        let window = makeWindow(
            section: .translation,
            size: NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight)
        )
        defer { window.close() }

        await waitUntil {
            nativeAccessibleElement(containing: "增大阅读字号", role: .button, in: window) != nil
                && nativeAccessibleElement(containing: "减小阅读字号", role: .button, in: window) != nil
                && nativeAccessibleElement(containing: "当前阅读字号 15.5 pt", in: window) != nil
        }
        XCTAssertNil(
            nativeAccessibleElement(containing: "重置为标准字号", role: .button, in: window),
            "标准字号下不显示重置按钮"
        )

        let increment = try XCTUnwrap(nativeAccessibleElement(containing: "增大阅读字号", role: .button, in: window))
        XCTAssertTrue(pressNativeButton(increment))
        await waitUntil {
            self.store.readingTextSize == ReadingTextSize(pointOffset: 1)
                && nativeAccessibleElement(containing: "当前阅读字号 16.5 pt", in: window) != nil
                && nativeAccessibleElement(containing: "重置为标准字号", role: .button, in: window) != nil
        }

        let reset = try XCTUnwrap(nativeAccessibleElement(containing: "重置为标准字号", role: .button, in: window))
        XCTAssertTrue(pressNativeButton(reset))
        await waitUntil {
            self.store.readingTextSize == .standard
                && nativeAccessibleElement(containing: "当前阅读字号 15.5 pt", in: window) != nil
                && nativeAccessibleElement(containing: "重置为标准字号", role: .button, in: window) == nil
        }

        let decrement = try XCTUnwrap(nativeAccessibleElement(containing: "减小阅读字号", role: .button, in: window))
        XCTAssertEqual(isNativeElementEnabled(decrement), true)
        XCTAssertTrue(pressNativeButton(decrement))
        await waitUntil {
            self.store.readingTextSize == ReadingTextSize(pointOffset: -1)
                && nativeAccessibleElement(containing: "当前阅读字号 14.5 pt", in: window) != nil
                && nativeAccessibleElement(containing: "重置为标准字号", role: .button, in: window) != nil
        }
        XCTAssertEqual(store.readingTextSize, ReadingTextSize(pointOffset: -1))
        XCTAssertNotNil(nativeAccessibleElement(containing: "当前阅读字号 14.5 pt", in: window))

        let decrementToMin = try XCTUnwrap(nativeAccessibleElement(containing: "减小阅读字号", role: .button, in: window))
        XCTAssertEqual(isNativeElementEnabled(decrementToMin), true)
        XCTAssertTrue(pressNativeButton(decrementToMin))
        await waitUntil {
            self.store.readingTextSize == ReadingTextSize(pointOffset: ReadingTextSize.minOffset)
                && nativeAccessibleElement(containing: "当前阅读字号 13.5 pt", in: window) != nil
                && nativeAccessibleElement(containing: "减小阅读字号", role: .button, in: window)
                    .flatMap(isNativeElementEnabled) == false
        }
        let minDecrement = try XCTUnwrap(nativeAccessibleElement(containing: "减小阅读字号", role: .button, in: window))
        XCTAssertEqual(isNativeElementEnabled(minDecrement), false)
        _ = pressNativeButton(minDecrement)
        XCTAssertEqual(store.readingTextSize, ReadingTextSize(pointOffset: ReadingTextSize.minOffset))

        store.readingTextSize = ReadingTextSize(pointOffset: ReadingTextSize.maxOffset)
        await waitUntil {
            nativeAccessibleElement(containing: "当前阅读字号 23.5 pt", in: window) != nil
                && nativeAccessibleElement(containing: "增大阅读字号", role: .button, in: window)
                    .flatMap(isNativeElementEnabled) == false
        }
        let maxIncrement = try XCTUnwrap(nativeAccessibleElement(containing: "增大阅读字号", role: .button, in: window))
        XCTAssertEqual(isNativeElementEnabled(maxIncrement), false)
        _ = pressNativeButton(maxIncrement)
        XCTAssertEqual(store.readingTextSize, ReadingTextSize(pointOffset: ReadingTextSize.maxOffset))
    }
}

@MainActor func hasExactNativeAccessibleText(_ text: String, in element: NSObject) -> Bool {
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
    if ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "title"].contains(where: {
        textValue($0) == text
    }) {
        return true
    }
    for child in value("accessibilityChildren") as? [NSObject] ?? [] {
        if hasExactNativeAccessibleText(text, in: child) { return true }
    }
    return false
}

@MainActor func hasExactNativeAccessibleButton(_ text: String, in element: NSObject) -> Bool {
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
    let role = value("accessibilityRole") as? String
    if role == NSAccessibility.Role.button.rawValue,
       ["accessibilityLabel", "accessibilityTitle", "title"].contains(where: { textValue($0) == text }) {
        return true
    }
    for child in value("accessibilityChildren") as? [NSObject] ?? [] {
        if hasExactNativeAccessibleButton(text, in: child) { return true }
    }
    return false
}

@MainActor func isNativeElementSelected(_ element: NSObject) -> Bool {
    let selector = NSSelectorFromString("isAccessibilitySelected")
    guard element.responds(to: selector) else { return false }
    let getter = unsafeBitCast(element.method(for: selector), to: (@convention(c) (NSObject, Selector) -> Bool).self)
    return getter(element, selector)
}

@MainActor func isNativeElementEnabled(_ element: NSObject) -> Bool? {
    let selector = NSSelectorFromString("isAccessibilityEnabled")
    guard element.responds(to: selector) else { return nil }
    let getter = unsafeBitCast(element.method(for: selector), to: (@convention(c) (NSObject, Selector) -> Bool).self)
    return getter(element, selector)
}

@MainActor private final class SettingsAXStub: TestAccessibilityCaptureAdapter {
    func isProcessTrusted(promptIfNeeded: Bool) -> Bool { true }
    func isSecureInputEnabled() -> Bool { false }
    func focusedFieldIsSecure() -> Bool { false }
    func readSelectedText() async -> CapturedSelection? { nil }
}
@MainActor private final class SettingsForcedStub: ForcedCapturePort {
    func captureSelectedText(expectedSource: ProcessIdentity?) async -> ForcedCaptureOutcome { ForcedCaptureOutcome(conclusion: .noText) }
}
@MainActor private final class SettingsHotkeyStub: HotkeyRegistrationPort {
    var onTrigger: ((Hotkey) -> Void)?
    func register(_ hotkey: Hotkey) -> Bool { true }
    func unregister(_ hotkey: Hotkey) {}
}

private enum SettingsTestError: LocalizedError {
    case unavailable
    var errorDescription: String? {
        String(repeating: "服务暂时无法连接，请检查地址、密钥或网络后重试。", count: 12)
    }
}

@MainActor private func scrollViews(in view: NSView) -> [NSScrollView] {
    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
}

@MainActor private func scrollConfigurationToBottom(_ view: NSView) {
    view.layoutSubtreeIfNeeded()
    guard let scroll = scrollViews(in: view).max(by: {
        $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height
    }), let document = scroll.documentView else { return }
    scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentView.bounds.height)))
    scroll.reflectScrolledClipView(scroll.contentView)
}

@MainActor private func nativeSearchFields(in view: NSView) -> [NSSearchField] {
    (view as? NSSearchField).map { [$0] } ?? view.subviews.flatMap { nativeSearchFields(in: $0) }
}

@MainActor private func nativeTextFields(in view: NSView) -> [NSTextField] {
    (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { nativeTextFields(in: $0) }
}

@MainActor func windowButtonCenterX(_ type: NSWindow.ButtonType, in window: NSWindow) throws -> CGFloat {
    let button = try XCTUnwrap(window.standardWindowButton(type))
    return button.convert(button.bounds, to: nil).midX
}

@MainActor func renderedCenterXInPoints(
    in bitmap: NSBitmapImageRep,
    pointXRange: Range<CGFloat>,
    pointYRange: Range<CGFloat>,
    where matches: (CGFloat, CGFloat, CGFloat) -> Bool
) -> CGFloat? {
    let scaleX = CGFloat(bitmap.pixelsWide) / max(bitmap.size.width, 1)
    let scaleY = CGFloat(bitmap.pixelsHigh) / max(bitmap.size.height, 1)
    let pixelXLower = max(0, Int((pointXRange.lowerBound * scaleX).rounded(.down)))
    let pixelXUpper = min(bitmap.pixelsWide, Int((pointXRange.upperBound * scaleX).rounded(.up)))
    let pixelYLower = max(0, Int((pointYRange.lowerBound * scaleY).rounded(.down)))
    let pixelYUpper = min(bitmap.pixelsHigh, Int((pointYRange.upperBound * scaleY).rounded(.up)))
    guard pixelXLower < pixelXUpper, pixelYLower < pixelYUpper else { return nil }
    var minX = Int.max, maxX = Int.min
    for y in pixelYLower..<pixelYUpper {
        for x in pixelXLower..<pixelXUpper {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                  matches(color.redComponent, color.greenComponent, color.blueComponent) else { continue }
            minX = min(minX, x)
            maxX = max(maxX, x)
        }
    }
    guard minX <= maxX else { return nil }
    return (CGFloat(minX + maxX) / 2) / scaleX
}

private final class StubSettingsSystemTranslationPort: SystemTranslationPort {
    private let statuses: [SystemLanguagePair: SystemTranslationPairStatus]

    init(statuses: [SystemLanguagePair: SystemTranslationPairStatus]) {
        self.statuses = statuses
    }

    func cachedStatus(for pair: SystemLanguagePair) -> SystemTranslationPairStatus? {
        statuses[pair] ?? .unsupported
    }

    func status(for pair: SystemLanguagePair) async -> SystemTranslationPairStatus {
        statuses[pair] ?? .unsupported
    }

    func warmAvailabilityCache() async {}

    func refreshPair(_ pair: SystemLanguagePair) async -> SystemTranslationPairStatus {
        statuses[pair] ?? .unsupported
    }

    func translate(
        _ text: String,
        pair: SystemLanguagePair,
        protectMarkdownCode: Bool
    ) async throws -> SystemTranslationResult {
        throw SystemTranslationError.unsupportedPairing(pair)
    }
}

extension ProviderEditorTestCase {
    func makeWindow(
        section: SettingsSection = .services, size: NSSize, dark: Bool = false, session: SettingsSession? = nil,
        followsAppAppearance: Bool = false,
        availabilityStore: SystemTranslationAvailabilityStore? = nil
    ) -> NSWindow {
        let capture = CaptureCoordinator(
            accessibility: SettingsAXStub(), forced: SettingsForcedStub(), present: { _, _ in })
        let session = session ?? SettingsSession(store: store, initialSection: section, providerEditor: editor)
        let root = SettingsView(
            session: session,
            availabilityStore: availabilityStore ?? SystemTranslationAvailabilityStore(port: SystemTranslationEngine.disabled)
        )
        .environment(store)
        .environment(LoginItemCoordinator(readStatus: { .notRegistered }, register: {}, unregister: {}))
        .environment(HotkeyCoordinator(center: SettingsHotkeyStub(), capture: capture))
        .environment(PermissionCoordinator(isTrustedNow: { true }, isScreenRecordingTrustedNow: { true }))
        .environment(FavoritesWindowController(store: FavoriteStore(inMemory: true)))
        .preferredColorScheme(followsAppAppearance ? nil : (dark ? .dark : .light))
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.appearance = followsAppAppearance ? nil : NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(size)
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }
}
