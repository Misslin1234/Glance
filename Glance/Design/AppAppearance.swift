import AppKit
import Observation

/// 应用外观偏好独立于翻译配置；跟随系统时清除应用级覆盖。
enum AppAppearanceMode: String, Codable, CaseIterable, Sendable {
    case system, light, dark

    var displayName: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    @MainActor var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// 统一应用级外观，已有窗口和新建面板都由 AppKit 继承，不逐窗固定主题。
@MainActor
final class AppAppearanceController {
    private let store: SettingsStore
    private let application: NSApplication?
    private var isStarted = false

    init(store: SettingsStore, application: NSApplication? = nil) {
        self.store = store
        self.application = application
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        observe()
    }

    private func observe() {
        withObservationTracking {
            (application ?? NSApplication.shared).appearance = store.appearanceMode.appearance
        } onChange: { [weak self] in
            // Observation 的回调在属性写入前发生，下一主线程轮次读取最新选择。
            Task { @MainActor [weak self] in self?.observe() }
        }
    }
}
