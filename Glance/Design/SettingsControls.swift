import AppKit
import SwiftUI

struct SettingsSearchField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String

    init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        _text = text
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.controlSize = .regular
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.setAccessibilityLabel(placeholder)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
            if text.isEmpty, field.currentEditor() != nil {
                field.window?.makeFirstResponder(nil)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SettingsSearchField
        init(_ parent: SettingsSearchField) { self.parent = parent }
        @objc func changed(_ sender: NSSearchField) { parent.text = sender.stringValue }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { changed(field) }
        }
    }
}

struct SettingsDropdown<Value: Hashable>: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var selection: Value
    let label: String
    let options: [(value: Value, title: String)]
    var controlSize: NSControl.ControlSize

    init(
        _ label: String, selection: Binding<Value>, options: [(Value, String)],
        controlSize: NSControl.ControlSize = .regular
    ) {
        self.label = label
        _selection = selection
        self.options = options
        self.controlSize = controlSize
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        // pull-down 将首项用作按钮标题，展开时隐藏这项；真实选项从第二项开始。
        button.usesItemFromMenu = true
        button.autoenablesItems = false
        button.preferredEdge = button.isFlipped ? .maxY : .minY
        button.setContentHuggingPriority(.required, for: .horizontal)
        context.coordinator.button = button
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        button.controlSize = controlSize
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: controlSize))
        button.isEnabled = isEnabled
        let title = options.first { $0.value == selection }?.title ?? "选择…"
        let optionTitles = options.map(\.title)
        if context.coordinator.lastOptionTitles != optionTitles || button.menu == nil {
            let menu = NSMenu()
            menu.autoenablesItems = false
            let titleItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            titleItem.tag = -1
            menu.addItem(titleItem)
            for (index, option) in options.enumerated() {
                let item = NSMenuItem(title: option.title, action: #selector(Coordinator.choose(_:)), keyEquivalent: "")
                item.tag = index
                menu.addItem(item)
            }
            button.menu = menu
            context.coordinator.lastOptionTitles = optionTitles
        }
        if let menu = button.menu {
            menu.item(at: 0)?.title = title
            for (index, option) in options.enumerated() {
                guard let item = menu.item(withTag: index) else { continue }
                item.target = context.coordinator
                item.state = option.value == selection ? .on : .off
                item.isEnabled = isEnabled
            }
        }
        button.selectItem(at: 0)
        button.setAccessibilityLabel(label)
        button.setAccessibilityValue(title)
        if context.coordinator.lastDisplayedTitle != title || context.coordinator.lastControlSize != controlSize {
            context.coordinator.lastDisplayedTitle = title
            context.coordinator.lastControlSize = controlSize
            button.invalidateIntrinsicContentSize()
        }
    }

    @MainActor final class Coordinator: NSObject {
        var parent: SettingsDropdown
        weak var button: NSPopUpButton?
        var lastOptionTitles: [String]?
        var lastDisplayedTitle: String?
        var lastControlSize: NSControl.ControlSize?

        init(_ parent: SettingsDropdown) { self.parent = parent }

        @objc func choose(_ item: NSMenuItem) {
            guard parent.isEnabled, parent.options.indices.contains(item.tag) else { return }
            let option = parent.options[item.tag]
            guard option.value != parent.selection else { return }
            parent.selection = option.value
            button?.item(at: 0)?.title = option.title
            button?.selectItem(at: 0)
            lastDisplayedTitle = option.title
            button?.invalidateIntrinsicContentSize()
            button?.setAccessibilityValue(option.title)
            for entry in button?.itemArray ?? [] { entry.state = entry.tag == item.tag ? .on : .off }
        }
    }
}
