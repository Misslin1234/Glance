import Carbon.HIToolbox
import Foundation
import os

@MainActor
protocol HotkeyRegistrationPort: AnyObject {
    var onTrigger: ((Hotkey) -> Void)? { get set }
    @discardableResult func register(_ hotkey: Hotkey) -> Bool
    func unregister(_ hotkey: Hotkey)
}

@MainActor
final class HotkeyCenter: HotkeyRegistrationPort {
    private static let signature: OSType = 0x474C_4E43
    private static let logger = Logger(subsystem: "dev.lin.Glance", category: "hotkey")

    private var registrations: [UInt32: (hotkey: Hotkey, ref: EventHotKeyRef)] = [:]
    private var nextID: UInt32 = 1
    private var handler: EventHandlerRef?

    var onTrigger: ((Hotkey) -> Void)?

    isolated deinit {
        registrations.values.forEach { UnregisterEventHotKey($0.ref) }
        registrations.removeAll()
        if let handler { RemoveEventHandler(handler) }
    }

    @discardableResult
    func register(_ hotkey: Hotkey) -> Bool {
        guard hotkey.isValid else { return false }
        if registrations.values.contains(where: { $0.hotkey == hotkey }) { return true }
        guard installHandlerIfNeeded() else { return false }
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            hotkey.keyCode, hotkey.modifiers,
            EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else {
            Self.logger.error("热键 \(hotkey.display, privacy: .public) 注册失败，status=\(status)")
            return false
        }
        registrations[id] = (hotkey, ref)
        Self.logger.notice("热键 \(hotkey.display, privacy: .public) 注册成功")
        return true
    }

    func unregister(_ hotkey: Hotkey) {
        for (id, entry) in registrations where entry.hotkey == hotkey {
            UnregisterEventHotKey(entry.ref)
            registrations.removeValue(forKey: id)
        }
    }

    private func dispatch(id: UInt32) {
        guard let entry = registrations[id] else { return }
        Self.logger.notice("热键 \(entry.hotkey.display, privacy: .public) 触发")
        onTrigger?(entry.hotkey)
    }

    private func installHandlerIfNeeded() -> Bool {
        guard handler == nil else { return true }
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotkeyID = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotkeyID
            )
            guard status == noErr else { return status }
            guard hotkeyID.signature == HotkeyCenter.signature else { return OSStatus(eventNotHandledErr) }
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { center.dispatch(id: hotkeyID.id) }
            return OSStatus(noErr)
        }
        let status = InstallEventHandler(
            GetApplicationEventTarget(), callback, 1, &eventSpec,
            Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        guard status == noErr, handler != nil else {
            Self.logger.error("热键事件处理器安装失败，status=\(status)")
            handler = nil
            return false
        }
        return true
    }
}
