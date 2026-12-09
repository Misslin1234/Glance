import AppKit
import Carbon.HIToolbox
import SwiftUI

struct HotkeyRecorder: View {
    let hotkey: Hotkey
    let title: String
    let subtitle: String?
    let onRecordingChange: ((Bool) -> Void)?
    let rebind: (Hotkey) -> Bool

    init(
        hotkey: Hotkey,
        title: String = "快捷键",
        subtitle: String? = nil,
        onRecordingChange: ((Bool) -> Void)? = nil,
        rebind: @escaping (Hotkey) -> Bool
    ) {
        self.hotkey = hotkey
        self.title = title
        self.subtitle = subtitle
        self.onRecordingChange = onRecordingChange
        self.rebind = rebind
    }

    @State private var isRecording = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            HStack(spacing: DesignTokens.Spacing.medium) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(DesignTokens.Settings.fieldLabel)
                        .foregroundStyle(DesignTokens.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: DesignTokens.Typography.bodyMeta))
                            .foregroundStyle(DesignTokens.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 12)

                if isRecording {
                    recordingIndicator
                    PanelRoleButton(title: "取消", role: .secondary) { setRecording(false) }
                        .accessibilityLabel("取消录入\(title)快捷键")
                } else {
                    Text(hotkey.display)
                        .font(DesignTokens.Typography.monoMetaFont(weight: .medium))
                        .foregroundStyle(DesignTokens.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: DesignTokens.Panel.controlHeight)
                        .settingsCard(background: DesignTokens.Settings.keyWellBackground, radius: DesignTokens.Settings.keyWellRadius)
                        .accessibilityLabel(title)
                        .accessibilityValue(hotkey.display)

                    PanelRoleButton(title: "录入快捷键", role: .secondary) {
                        message = nil
                        setRecording(true)
                    }
                    .accessibilityLabel("录入\(title)快捷键")
                }
            }
            .frame(minHeight: DesignTokens.Panel.controlHeight)

            if let message { SettingsWarningLabel(message) }
        }
        .onDisappear { setRecording(false) }
    }

    private func setRecording(_ next: Bool) {
        guard isRecording != next else { return }
        isRecording = next
        onRecordingChange?(next)
    }

    private var recordingIndicator: some View {
        Label("按下新的组合键，Esc 取消", systemImage: "keyboard")
            .font(.system(size: DesignTokens.Typography.bodyMeta, weight: .medium))
            .foregroundStyle(DesignTokens.Status.warning)
            .padding(.horizontal, 10)
            .frame(minHeight: DesignTokens.Panel.controlHeight)
            .background(
                DesignTokens.Settings.recordingBackground,
                in: RoundedRectangle(cornerRadius: DesignTokens.Settings.keyWellRadius, style: .continuous)
            )
            .overlay {
                KeyCaptureView(
                    title: title,
                    onCapture: { event in
                        setRecording(false)
                        handle(event)
                    },
                    onResign: { setRecording(false) }
                )
            }
    }

    private func handle(_ event: NSEvent) {
        guard event.keyCode != UInt16(kVK_Escape) else { return }
        let candidate = Hotkey(
            keyCode: UInt32(event.keyCode),
            modifiers: Hotkey.carbonModifiers(from: event.modifierFlags)
        )
        guard candidate.isValid else {
            message = "无效组合：需包含 ⌘、⌥ 或 ⌃ 至少一个修饰键。"
            return
        }
        guard rebind(candidate) else {
            message = "注册失败：组合键可能已被占用，或与另一快捷键相同。"
            return
        }
        message = nil
    }
}

private struct KeyCaptureView: NSViewRepresentable {
    let title: String
    let onCapture: (NSEvent) -> Void
    let onResign: () -> Void

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.onCapture = onCapture
        view.onResign = onResign
        view.wantsLayer = true
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.textField)
        view.setAccessibilityLabel("录入\(title)快捷键")
        view.setAccessibilityHelp("按下组合键完成录入，Escape 取消")
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onCapture = onCapture
        view.onResign = onResign
    }

    final class KeyView: NSView {
        var onCapture: ((NSEvent) -> Void)?
        var onResign: (() -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
            onCapture?(event)
            return true
        }

        override func keyDown(with event: NSEvent) { onCapture?(event) }

        override func resignFirstResponder() -> Bool {
            onResign?()
            return super.resignFirstResponder()
        }
    }
}
