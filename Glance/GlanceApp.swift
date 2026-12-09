import AppKit
import SwiftUI

@main
struct GlanceApp: App {
    @State private var runtime = AppRuntime()

    @MainActor
    static func activateRuntime(
        settingsStore: SettingsStore,
        appearanceController: AppAppearanceController,
        hotkey: HotkeyCoordinator,
        hint: HintBarCoordinator,
        permission: PermissionCoordinator,
        onboarding: OnboardingWindowController,
        purgeLegacyDiskCache: () -> Void = { SharedNetworkSession.purgeLegacyDiskCache() },
        isRunningTests: Bool = NSClassFromString("XCTestCase") != nil
    ) {
        guard !isRunningTests else { return }
        appearanceController.start()
        purgeLegacyDiskCache()
        hotkey.activate(settingsStore.hotkey)
        hotkey.activateScreenshot(settingsStore.screenshotHotkey)
        if settingsStore.inputHotkeyEnabled { hotkey.activateConfiguredInput(settingsStore.inputHotkey) }
        hint.start()
        permission.startMonitoring()
        onboarding.presentIfNeeded()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environment(runtime.appState)
                .environment(runtime.permission)
                .environment(runtime.favoritesWindow)
                .environment(runtime.inputTranslation)
                .environment(runtime.screenshotCoordinator)
        } label: {
            Group {
                if runtime.permission.isTrusted {
                    Image(nsImage: GlanceMenuBarIcon.image)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
            }
            .accessibilityLabel(runtime.permission.isTrusted ? "Glance" : "Glance：辅助功能未授权")
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(session: runtime.settingsSession, availabilityStore: runtime.availabilityStore)
                .environment(runtime.settingsStore)
                .environment(runtime.loginItem)
                .environment(runtime.hotkeyCoordinator)
                .environment(runtime.permission)
                .environment(runtime.favoritesWindow)
        }
        .defaultSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
private final class AppRuntime {
    let appState = AppState()
    let settingsStore: SettingsStore
    let settingsSession: SettingsSession
    let appearanceController: AppAppearanceController
    let loginItem = LoginItemCoordinator()
    let hotkeyCoordinator: HotkeyCoordinator
    let hintBarCoordinator: HintBarCoordinator
    let screenshotCoordinator: ScreenshotCoordinator
    let permission = PermissionCoordinator()
    let onboarding: OnboardingWindowController
    let inputTranslation: InputTranslationController
    let favoritesWindow: FavoritesWindowController
    let translationEngine: TranslationEngine
    let availabilityStore: SystemTranslationAvailabilityStore

    init() {
        let isRunningTests = NSClassFromString("XCTestCase") != nil
        let favoriteStore: FavoriteStore
        if isRunningTests {
            let suiteName = "dev.lin.Glance.testHost"
            let testDefaults = UserDefaults(suiteName: suiteName) ?? UserDefaults()
            testDefaults.removePersistentDomain(forName: suiteName)
            settingsStore = SettingsStore(defaults: testDefaults, keychain: .inMemory())
            favoriteStore = FavoriteStore(inMemory: true)
        } else {
            settingsStore = SettingsStore()
            favoriteStore = FavoriteStore()
        }
        let store = settingsStore
        let settingsSession = SettingsSession(store: store)
        self.settingsSession = settingsSession
        let permission = self.permission
        let appState = self.appState
        appearanceController = AppAppearanceController(store: store)
        favoritesWindow = FavoritesWindowController(store: favoriteStore, readingTextSize: { store.readingTextSize })
        let loanAccess = ClipboardLoanAccess.shared
        let preWarmer = ConnectionPreWarmer(settings: { store.settings })
        if !isRunningTests {
            store.onDefaultProviderDidChange = { preWarmer.preWarm() }
            store.onProvidersDidChange = {
                SessionTranslationCache.shared.removeAll()
                Task { await AnthropicOutputCapacity.shared.invalidateAll() }
            }
        }
        let systemEngine: any SystemTranslationPort = isRunningTests ? SystemTranslationEngine.disabled : SystemTranslationEngine.shared
        availabilityStore = SystemTranslationAvailabilityStore(port: systemEngine)
        translationEngine = TranslationEngine(
            cloud: TranslationService(), dictionary: .shared, systemEngine: systemEngine,
            availabilityStore: availabilityStore, cache: .shared
        )
        let engine = translationEngine
        let makeSession: () -> TranslationSession = {
            TranslationSession(engine: engine, settingsForProvider: { store.settings(for: $0) })
        }
        let configureDefaultService: () -> Void = { settingsSession.openDefaultProvider() }
        let followUpWindow = FollowUpWindowController(
            settingsForProvider: { store.strictSettings(for: $0) },
            readingTextSize: { store.readingTextSize },
            configureProvider: { settingsSession.openProvider($0) },
            preWarm: preWarmer
        )
        let capturePanel = CaptureResultPanelController()
        capturePanel.openPermissionGuide = { [weak permission] in permission?.openSystemSettings() }
        capturePanel.openScreenRecordingGuide = { [weak permission] in permission?.openScreenRecordingSettings() }
        let translationPanel = TranslationPanelController(
            settings: { store.settings }, makeSession: makeSession,
            providerProfiles: { store.usableProviderProfiles },
            loanAccess: loanAccess, favoriteStore: favoriteStore,
            readingTextSize: { store.readingTextSize }, followUpWindow: followUpWindow,
            configureService: configureDefaultService
        )
        translationPanel.onWillPresent = { [weak capturePanel] in capturePanel?.dismiss() }
        let presentOutcome: (CaptureOutcome, HintAction, PanelAppearOrigin) -> Void = { [weak permission] outcome, action, appearOrigin in
            switch outcome {
            case .captured(let captured):
                translationPanel.show(captured: captured, action: action, appearOrigin: appearOrigin)
            case .failed(.accessibilityPermission), .failed(.screenRecordingPermission):
                permission?.refresh()
                capturePanel.show(outcome)
            case .skipped, .failed:
                capturePanel.show(outcome)
            }
        }
        let accessibility = AccessibilityCapturer(excludedBundleIDs: { store.excludedBundleIDs })
        let arbiter = IntentArbiter()
        let capture = CaptureCoordinator(
            accessibility: accessibility,
            forced: ForcedCapturer(loanAccess: loanAccess, excludedBundleIDs: { store.excludedBundleIDs }),
            arbiter: arbiter, preWarm: preWarmer, isEnabled: { appState.isEnabled }, present: presentOutcome
        )
        screenshotCoordinator = ScreenshotCoordinator(
            capture: ScreenCaptureKitCapturer(), regionSelect: RegionSelectWindowController(),
            arbiter: arbiter, preWarm: preWarmer, isEnabled: { appState.isEnabled },
            presentImage: { [weak permission] image, frame in
                if permission?.isScreenRecordingTrusted == false { permission?.refresh() }
                translationPanel.show(image: image, selectionFrame: frame)
            },
            presentOutcome: { presentOutcome($0, .translate, .standard) }
        )
        hotkeyCoordinator = HotkeyCoordinator(
            capture: capture,
            persist: { store.hotkey = $0 }, persistScreenshot: { store.screenshotHotkey = $0 },
            persistInput: { store.inputHotkey = $0 }, persistInputEnabled: { store.inputHotkeyEnabled = $0 }
        )
        inputTranslation = InputTranslationController(
            makeSession: makeSession, settings: { store.settings },
            providerProfiles: { store.usableProviderProfiles },
            defaultProviderProfileID: { store.defaultProviderProfileID },
            readingTextSize: { store.readingTextSize }, favoriteStore: favoriteStore,
            followUpWindow: followUpWindow, arbiter: arbiter, preWarm: preWarmer,
            onWillSubmit: { [weak translationPanel] in translationPanel?.dismissForCompetingIntent() },
            configureService: configureDefaultService
        )
        let input = inputTranslation
        hotkeyCoordinator.onInputTrigger = { [weak input] in input?.toggle() }
        hotkeyCoordinator.bindScreenshot(screenshotCoordinator)
        hintBarCoordinator = HintBarCoordinator(
            accessibility: accessibility, capture: capture, arbiter: arbiter, preWarm: preWarmer,
            speculator: engine, settings: { store.settings }, isEnabled: { appState.isEnabled }
        )
        let hint = hintBarCoordinator
        let screenshot = screenshotCoordinator
        let hotkey = hotkeyCoordinator
        appState.onDisable = {
            hotkey.setAppEnabled(false)
            hint.disable()
            screenshot.unlockRegion()
            arbiter.invalidate(.hotkeyCapture)
            SessionTranslationCache.shared.removeAll()
        }
        appState.onEnable = {
            hotkey.setAppEnabled(true)
        }
        onboarding = OnboardingWindowController(
            permission: permission,
            serviceConfigured: { store.draft(for: store.defaultProviderProfile.id)?.isComplete == true },
            configureService: configureDefaultService
        )
        Task { @MainActor in
            GlanceApp.activateRuntime(
                settingsStore: self.settingsStore, appearanceController: self.appearanceController,
                hotkey: self.hotkeyCoordinator, hint: self.hintBarCoordinator,
                permission: self.permission, onboarding: self.onboarding
            )
        }
    }
}

@MainActor
private enum GlanceMenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1.7
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            let strokes: [[(CGFloat, CGFloat)]] = [
                [(5, 15), (2, 15), (2, 3), (5, 3)],
                [(13, 15), (16, 15), (16, 3), (13, 3)],
                [(6, 11), (12, 11), (12, 7), (8, 7)],
            ]
            for points in strokes {
                path.move(to: NSPoint(x: points[0].0, y: points[0].1))
                for index in 1..<(points.count - 1) {
                    path.appendArc(
                        from: NSPoint(x: points[index].0, y: points[index].1),
                        to: NSPoint(x: points[index + 1].0, y: points[index + 1].1),
                        radius: 1
                    )
                }
                path.line(to: NSPoint(x: points.last!.0, y: points.last!.1))
            }
            path.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Glance"
        return image
    }()
}
