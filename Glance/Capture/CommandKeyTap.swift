import Carbon.HIToolbox
import CoreGraphics
import Foundation

enum CommandKeyTap {
    @MainActor static func postC(pid: pid_t) -> Bool {
        post(virtualKeyCode(forASCIICharacter: "c", fallback: UInt16(kVK_ANSI_C)), pid: pid)
    }

    @MainActor static func postV(pid: pid_t) -> Bool {
        post(virtualKeyCode(forASCIICharacter: "v", fallback: UInt16(kVK_ANSI_V)), pid: pid)
    }

    /// 依据当前键盘布局解析 ASCII 字符对应的虚拟键码（兼容 Dvorak / Colemak / AZERTY 等非 QWERTY 布局）。
    @MainActor static func virtualKeyCode(forASCIICharacter target: Character, fallback: UInt16) -> UInt16 {
        let lowered = String(target).lowercased()
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return fallback
        }
        let data = Unmanaged<CFData>.fromOpaque(rawPtr).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        return data.withUnsafeBytes { rawBuffer -> UInt16 in
            guard let layoutPtr = rawBuffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
                return fallback
            }
            for code: UInt16 in 0..<128 {
                var deadKeyState: UInt32 = 0
                var chars: [UniChar] = [0, 0, 0, 0]
                var length = 0
                let status = UCKeyTranslate(
                    layoutPtr,
                    code,
                    UInt16(kUCKeyActionDisplay),
                    0,
                    keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysBit),
                    &deadKeyState,
                    chars.count,
                    &length,
                    &chars
                )
                if status == noErr, length == 1 {
                    let scalar = String(utf16CodeUnits: chars, count: length).lowercased()
                    if scalar == lowered {
                        return code
                    }
                }
            }
            return fallback
        }
    }

    private static func post(_ key: UInt16, pid: pid_t) -> Bool {
        // 使用 .privateState 隔离物理按住的触发热键修饰键（如 ⌥/⌃/⇧），防止目标 App 误收 ⌥⌘C 等快捷键。
        let source = CGEventSource(stateID: .privateState)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
        return true
    }
}
