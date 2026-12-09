import AppKit

enum PanelKeyRouting {
    enum Action {
        case passThrough, close, copy, retry, pin, favorite, refine
    }

    static let escapeKeyCode: UInt16 = 53
    static let cKeyCode: UInt16 = 8
    static let eKeyCode: UInt16 = 14

    struct Key: Sendable, Equatable {
        var keyCode: UInt16
        var commandOnly: Bool
        var unmodifiedEscape: Bool = true
        var character: String? = nil

        static let escape = Key(keyCode: PanelKeyRouting.escapeKeyCode, commandOnly: false)
        static let commandC = Key(keyCode: PanelKeyRouting.cKeyCode, commandOnly: true)
        static let commandE = Key(keyCode: PanelKeyRouting.eKeyCode, commandOnly: true)
    }

    static func asciiShortcutCharacter(from event: NSEvent) -> String? {
        asciiShortcutCharacter(from: event.charactersIgnoringModifiers)
    }

    static func asciiShortcutCharacter(from raw: String?) -> String? {
        guard let raw, raw.count == 1, let scalar = raw.unicodeScalars.first,
              scalar.isASCII, (0x21...0x7E).contains(scalar.value) else {
            return nil
        }
        return raw.lowercased()
    }

    static func action(for key: Key, panelIsKey: Bool) -> Action {
        guard panelIsKey else { return .passThrough }
        if key.keyCode == escapeKeyCode {
            return key.unmodifiedEscape ? .close : .passThrough
        }
        guard key.commandOnly else { return .passThrough }
        if let char = key.character {
            switch char {
            case "c": return .copy
            case "e": return .refine
            case "w": return .close
            case "r": return .retry
            case "p": return .pin
            case "s": return .favorite
            default: return .passThrough
            }
        }
        switch key.keyCode {
        case cKeyCode: return .copy
        case eKeyCode: return .refine
        case 13: return .close
        case 15: return .retry
        case 35: return .pin
        case 1: return .favorite
        default: return .passThrough
        }
    }

    static func key(from event: NSEvent) -> Key {
        let relevant = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let unmodifiedEscape = event.keyCode != escapeKeyCode || relevant.isEmpty
        return Key(
            keyCode: event.keyCode,
            commandOnly: relevant == .command,
            unmodifiedEscape: unmodifiedEscape,
            character: asciiShortcutCharacter(from: event)
        )
    }

    static func isCommandOnly(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .shift, .option, .control]) == .command
    }

    @MainActor
    static func copySelectionIfPresent(
        from selectionReader: any PanelSelectionReading,
        to pasteboard: NSPasteboard,
        copyState: PanelCopyState?
    ) -> Bool {
        guard let rawSelection = selectionReader.selectedText(), !rawSelection.isEmpty else { return false }
        let selection = PanelMarkdown.sanitizedCopiedText(rawSelection)
        guard !selection.isEmpty else { return false }
        if pasteboard.string(forType: .string) != selection {
            pasteboard.clearContents()
            pasteboard.setString(selection, forType: .string)
        }
        copyState?.flash()
        return true
    }

    @MainActor
    static func sanitizePasteboardStringIfNeeded(_ pasteboard: NSPasteboard) {
        guard let current = pasteboard.string(forType: .string) else { return }
        let sanitized = PanelMarkdown.sanitizedCopiedText(current)
        guard sanitized != current else { return }
        pasteboard.clearContents()
        pasteboard.setString(sanitized, forType: .string)
    }
}

@MainActor
protocol PanelSelectionReading {
    func selectedText() -> String?
}

@MainActor
struct ResponderChainSelectionReader: PanelSelectionReading {
    func selectedText() -> String? {
        let pasteboard = NSPasteboard.general
        let changeCountBefore = pasteboard.changeCount
        let handled = NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        guard handled,
              pasteboard.changeCount != changeCountBefore,
              let selected = pasteboard.string(forType: .string),
              !selected.isEmpty else { return nil }
        return selected
    }
}
