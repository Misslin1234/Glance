import Carbon.HIToolbox
import XCTest
@testable import Glance

final class HotkeyTests: XCTestCase {
    /// 默认热键是 ⌥⌘G（工单约定）。
    func testDefaultIsOptionCommandG() {
        let hotkey = Hotkey.standard
        XCTAssertEqual(hotkey.keyCode, UInt32(kVK_ANSI_G))
        XCTAssertEqual(hotkey.modifiers, UInt32(cmdKey | optionKey))
        XCTAssertEqual(hotkey.display, "⌥⌘G")
    }

    /// 展示符顺序遵循系统惯例 ⇧⌃⌥⌘。
    func testDisplayFollowsSystemModifierOrder() {
        XCTAssertEqual(
            Hotkey(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(shiftKey | controlKey | optionKey | cmdKey)).display,
            "⇧⌃⌥⌘C"
        )
        XCTAssertEqual(
            Hotkey(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey)).display,
            "⌘Space"
        )
    }

    /// 未收录的键码仍可展示（不崩溃、不返回空）。
    func testUnknownKeyCodeHasFallbackDisplay() {
        let display = Hotkey(keyCode: 0x6E, modifiers: UInt32(cmdKey)).display
        XCTAssertFalse(display.isEmpty)
        XCTAssertEqual(display, "⌘Key(110)")
    }

    /// 全局热键至少要一个 ⇧ 以外的修饰键，否则会干扰正常输入。
    func testValidationRequiresNonShiftModifier() {
        XCTAssertTrue(Hotkey.standard.isValid, "⌥⌘G 应有效")
        XCTAssertTrue(Hotkey(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(cmdKey)).isValid, "⌘G 应有效")
        XCTAssertFalse(Hotkey(keyCode: UInt32(kVK_ANSI_G), modifiers: 0).isValid, "裸 G 不可注册")
        XCTAssertFalse(Hotkey(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(shiftKey)).isValid, "⇧G 不可注册")
    }

    /// 主键本身是修饰键时无效。
    func testValidationRejectsModifierAsMainKey() {
        XCTAssertFalse(
            Hotkey(keyCode: UInt32(kVK_Command), modifiers: UInt32(cmdKey | shiftKey)).isValid,
            "以 ⌘ 为热键主键无效"
        )
        XCTAssertFalse(
            Hotkey(keyCode: UInt32(kVK_RightOption), modifiers: UInt32(optionKey)).isValid,
            "右侧修饰键同样无效"
        )
    }

    /// 持久化往返（SettingsStore 存取）。
    func testCodableRoundTrip() throws {
        let hotkey = Hotkey(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(controlKey | shiftKey))
        let data = try JSONEncoder().encode(hotkey)
        XCTAssertEqual(try JSONDecoder().decode(Hotkey.self, from: data), hotkey)
    }

    /// NSEvent 修饰键 → Carbon 掩码转换：只取 ⌘⌥⌃⇧，忽略其余（大写锁定等）。
    func testCarbonModifiersFromNSEventFlags() {
        XCTAssertEqual(Hotkey.carbonModifiers(from: [.command, .option]), UInt32(cmdKey | optionKey))
        XCTAssertEqual(Hotkey.carbonModifiers(from: [.command, .shift]), UInt32(cmdKey | shiftKey))
        XCTAssertEqual(Hotkey.carbonModifiers(from: [.control, .option, .command, .shift]), UInt32(controlKey | optionKey | cmdKey | shiftKey))
        XCTAssertEqual(Hotkey.carbonModifiers(from: [.capsLock, .function, .numericPad]), 0, "⌘⌥⌃⇧ 以外不参与")
    }

    func testExtendedKeySymbolsDisplayCleanlyWithoutFallback() {
        let cmd = UInt32(cmdKey)
        XCTAssertEqual(Hotkey(keyCode: UInt32(kVK_ANSI_Equal), modifiers: cmd).display, "⌘=")
        XCTAssertEqual(Hotkey(keyCode: UInt32(kVK_ANSI_Grave), modifiers: cmd).display, "⌘`")
        XCTAssertEqual(Hotkey(keyCode: UInt32(kVK_ForwardDelete), modifiers: cmd).display, "⌘⌦")
        XCTAssertEqual(Hotkey(keyCode: UInt32(kVK_Home), modifiers: cmd).display, "⌘↖")
        XCTAssertEqual(Hotkey(keyCode: UInt32(kVK_End), modifiers: cmd).display, "⌘↘")
        XCTAssertEqual(Hotkey(keyCode: UInt32(kVK_PageUp), modifiers: cmd).display, "⌘⇞")
        XCTAssertEqual(Hotkey(keyCode: UInt32(kVK_PageDown), modifiers: cmd).display, "⌘⇟")
        XCTAssertEqual(Hotkey(keyCode: UInt32(kVK_F13), modifiers: cmd).display, "⌘F13")
        XCTAssertEqual(Hotkey(keyCode: UInt32(kVK_F20), modifiers: cmd).display, "⌘F20")
    }
}
