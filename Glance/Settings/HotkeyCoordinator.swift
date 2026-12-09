import Foundation
import Observation

@MainActor
@Observable
final class HotkeyCoordinator {
    private enum Slot: Hashable, CaseIterable {
        case fallback, screenshot, input
    }

    private let center: any HotkeyRegistrationPort
    private let capture: CaptureCoordinator
    private let persisters: [Slot: (Hotkey) -> Void]
    private let persistInputEnabled: (Bool) -> Void
    private var activeHotkeys: [Slot: Hotkey] = [:]
    private var registeredHotkeys: Set<Hotkey> = []
    private var isAppEnabled = true
    private var recordingSuspensionCount = 0

    var activeHotkey: Hotkey? { activeHotkeys[.fallback] }
    var activeScreenshotHotkey: Hotkey? { activeHotkeys[.screenshot] }
    var activeInputHotkey: Hotkey? { activeHotkeys[.input] }
    private(set) var fallbackHotkeyRegistrationFailed = false
    private(set) var screenshotHotkeyRegistrationFailed = false
    private(set) var inputHotkeyRegistrationFailed = false

    private var isLiveInCenter: Bool { isAppEnabled && recordingSuspensionCount == 0 }

    var onScreenshotTrigger: (() -> Void)?
    var onInputTrigger: (() -> Void)?

    func bindScreenshot(_ screenshot: ScreenshotCoordinator) {
        onScreenshotTrigger = { screenshot.selectAndTranslate() }
    }

    init(
        center: any HotkeyRegistrationPort = HotkeyCenter(),
        capture: CaptureCoordinator,
        persist: @escaping (Hotkey) -> Void = { _ in },
        persistScreenshot: @escaping (Hotkey) -> Void = { _ in },
        persistInput: @escaping (Hotkey) -> Void = { _ in },
        persistInputEnabled: @escaping (Bool) -> Void = { _ in }
    ) {
        self.center = center
        self.capture = capture
        self.persisters = [.fallback: persist, .screenshot: persistScreenshot, .input: persistInput]
        self.persistInputEnabled = persistInputEnabled
        center.onTrigger = { [weak self] hotkey in self?.dispatch(hotkey) }
    }

    func setAppEnabled(_ enabled: Bool) {
        guard isAppEnabled != enabled else { return }
        let wasLive = isLiveInCenter
        isAppEnabled = enabled
        syncRegistrations(wasLive: wasLive)
    }

    func beginRecordingSuspension() {
        let wasLive = isLiveInCenter
        recordingSuspensionCount += 1
        syncRegistrations(wasLive: wasLive)
    }

    func endRecordingSuspension() {
        guard recordingSuspensionCount > 0 else { return }
        let wasLive = isLiveInCenter
        recordingSuspensionCount -= 1
        syncRegistrations(wasLive: wasLive)
    }

    @discardableResult
    func rebind(_ hotkey: Hotkey) -> Bool {
        let succeeded = rebind(hotkey, for: .fallback)
        fallbackHotkeyRegistrationFailed = !succeeded && activeHotkey == nil
        return succeeded
    }

    @discardableResult
    func rebindScreenshot(_ hotkey: Hotkey) -> Bool {
        let succeeded = rebind(hotkey, for: .screenshot)
        screenshotHotkeyRegistrationFailed = !succeeded && activeScreenshotHotkey == nil
        return succeeded
    }

    @discardableResult
    func rebindInput(_ hotkey: Hotkey) -> Bool {
        let succeeded = rebind(hotkey, for: .input)
        inputHotkeyRegistrationFailed = !succeeded && activeInputHotkey == nil
        return succeeded
    }

    func setInputEnabled(_ enabled: Bool, hotkey: Hotkey) {
        if enabled {
            inputHotkeyRegistrationFailed = !activateInput(hotkey)
        } else {
            if let old = activeHotkeys.removeValue(forKey: .input) {
                unregisterIfLive(old)
            }
            inputHotkeyRegistrationFailed = false
        }
        persistInputEnabled(enabled)
    }

    func activateConfiguredInput(_ hotkey: Hotkey) {
        inputHotkeyRegistrationFailed = !activateInput(hotkey)
    }

    @discardableResult
    func activate(_ hotkey: Hotkey) -> Bool {
        let ok = activate(hotkey, for: .fallback)
        fallbackHotkeyRegistrationFailed = !ok && activeHotkey == nil
        return ok
    }

    @discardableResult
    func activateScreenshot(_ hotkey: Hotkey) -> Bool {
        let ok = activate(hotkey, for: .screenshot)
        screenshotHotkeyRegistrationFailed = !ok && activeScreenshotHotkey == nil
        return ok
    }

    @discardableResult
    func activateInput(_ hotkey: Hotkey) -> Bool { activate(hotkey, for: .input) }

    func handleTrigger() { capture.capture() }

    private func rebind(_ hotkey: Hotkey, for slot: Slot) -> Bool {
        guard hotkey.isValid, activate(hotkey, for: slot) else { return false }
        persisters[slot]?(hotkey)
        return true
    }

    private func activate(_ hotkey: Hotkey, for slot: Slot) -> Bool {
        let current = activeHotkeys[slot]
        if current == hotkey { return true }
        guard !activeHotkeys.contains(where: { $0.key != slot && $0.value == hotkey }) else { return false }
        if isLiveInCenter {
            guard center.register(hotkey) else {
                GlanceLog.hotkey.error("热键 \(hotkey.display, privacy: .public) 注册冲突")
                return false
            }
            registeredHotkeys.insert(hotkey)
            if let old = current { unregisterIfLive(old) }
        }
        activeHotkeys[slot] = hotkey
        return true
    }

    private func syncRegistrations(wasLive: Bool) {
        let nowLive = isLiveInCenter
        guard wasLive != nowLive else { return }
        if !nowLive {
            for hotkey in registeredHotkeys {
                center.unregister(hotkey)
            }
            registeredHotkeys.removeAll()
        } else {
            for slot in Slot.allCases {
                guard let hotkey = activeHotkeys[slot] else { continue }
                let ok = center.register(hotkey)
                if ok { registeredHotkeys.insert(hotkey) }
                setRegistrationFailed(!ok, for: slot)
            }
        }
    }

    private func unregisterIfLive(_ hotkey: Hotkey) {
        guard registeredHotkeys.remove(hotkey) != nil else { return }
        center.unregister(hotkey)
    }

    private func setRegistrationFailed(_ failed: Bool, for slot: Slot) {
        switch slot {
        case .fallback: fallbackHotkeyRegistrationFailed = failed
        case .screenshot: screenshotHotkeyRegistrationFailed = failed
        case .input: inputHotkeyRegistrationFailed = failed
        }
    }

    private func dispatch(_ hotkey: Hotkey) {
        guard isLiveInCenter else { return }
        switch activeHotkeys.first(where: { $0.value == hotkey })?.key {
        case .input: onInputTrigger?()
        case .screenshot: onScreenshotTrigger?()
        case .fallback: handleTrigger()
        case nil: break
        }
    }
}
