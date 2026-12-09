import AppKit
import SwiftUI
import XCTest
@testable import Glance

extension XCTestCase {
    @MainActor func dropdownButtons(in view: NSView) -> [NSPopUpButton] {
        (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap { dropdownButtons(in: $0) }
    }
}

@MainActor
final class SettingsDropdownTests: XCTestCase {
    func testFirstOptionIsSelectableAndReselectingDoesNotWriteAgain() async throws {
        var selection = APIProtocol.anthropic
        var writes = 0
        let root = SettingsDropdown(
            "接口协议", selection: Binding(get: { selection }, set: { selection = $0; writes += 1 }),
            options: APIProtocol.allCases.map { ($0, $0.displayName) }
        ).fixedSize()
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 80)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let button = try XCTUnwrap(dropdownButtons(in: host).first)
        let menu = try XCTUnwrap(button.menu)
        let first = try XCTUnwrap(menu.items.first { $0.tag == 0 })
        let index = menu.index(of: first)
        menu.performActionForItem(at: index)
        XCTAssertEqual(selection, APIProtocol.allCases[0])
        XCTAssertEqual(button.title, selection.displayName)
        XCTAssertEqual(first.state, .on)
        XCTAssertEqual(writes, 1)
        menu.performActionForItem(at: index)
        XCTAssertEqual(writes, 1, "重选当前协议不应重置草稿字段")
        XCTAssertEqual(menu.items.filter { $0.tag >= 0 }.map(\.title), APIProtocol.allCases.map(\.displayName))
    }

    func testExternalOptionalSelectionAndDisabledStateReachNativeControl() async throws {
        var selection: GlossaryTarget? = nil
        let binding = Binding(get: { selection }, set: { selection = $0 })
        let options: [(GlossaryTarget?, String)] = [(.language(.english), "英文"), (.allLanguages, "所有目标语言")]
        let host = NSHostingView(rootView: SettingsDropdown("适用语言", selection: binding, options: options).disabled(false))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 80)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        selection = .allLanguages
        host.rootView = SettingsDropdown("适用语言", selection: binding, options: options).disabled(true)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let button = try XCTUnwrap(dropdownButtons(in: host).first)
        XCTAssertEqual(button.title, "所有目标语言")
        XCTAssertFalse(button.isEnabled)
        let item = try XCTUnwrap(button.itemArray.first { $0.tag == 1 })
        XCTAssertEqual(item.state, .on)
        XCTAssertFalse(item.isEnabled)
        let first = try XCTUnwrap(button.itemArray.first { $0.tag == 0 })
        _ = NSApp.sendAction(try XCTUnwrap(first.action), to: first.target, from: first)
        XCTAssertEqual(selection, .allLanguages)
    }

    func testUpdatingSelectionAndEnabledStatePreservesMenuInstanceWhenOptionsUnchanged() async throws {
        var selection = APIProtocol.openAI
        let binding = Binding(get: { selection }, set: { selection = $0 })
        let options = APIProtocol.allCases.map { ($0, $0.displayName) }
        let host = NSHostingView(rootView: SettingsDropdown("接口协议", selection: binding, options: options).disabled(false))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 80)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let button = try XCTUnwrap(dropdownButtons(in: host).first)
        let initialMenu = try XCTUnwrap(button.menu)

        selection = .anthropic
        host.rootView = SettingsDropdown("接口协议", selection: binding, options: options).disabled(true)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(button.menu === initialMenu, "选项标题未变时只原位同步选中态与可用态，不重建 NSMenu")
        XCTAssertEqual(button.title, APIProtocol.anthropic.displayName)
        XCTAssertFalse(button.isEnabled)

        let renamedOptions = APIProtocol.allCases.map { ($0, "\($0.displayName) v2") }
        host.rootView = SettingsDropdown("接口协议", selection: binding, options: renamedOptions).disabled(false)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(button.menu === initialMenu, "选项标题变化时才重建 NSMenu")
        XCTAssertEqual(button.title, "\(APIProtocol.anthropic.displayName) v2")
    }
}
