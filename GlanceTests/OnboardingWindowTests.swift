import AppKit
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class OnboardingWindowTests: XCTestCase {
    private let suiteName = "OnboardingWindowTests"
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    func testPresentIfNeededShowsForFreshUntrusted() {
        let onboarding = makeOnboarding(trusted: false)
        XCTAssertTrue(onboarding.presentIfNeeded())
        XCTAssertEqual(onboarding.showCalls, 1)
        XCTAssertFalse(defaults.bool(forKey: OnboardingWindowController.completedKey), "弹窗期间不算完成")
    }

    func testPresentIfNeededMarksCompletedWhenAlreadyTrusted() {
        let onboarding = makeOnboarding(trusted: true)
        XCTAssertFalse(onboarding.presentIfNeeded())
        XCTAssertEqual(onboarding.showCalls, 0)
        XCTAssertTrue(defaults.bool(forKey: OnboardingWindowController.completedKey))
    }

    func testPresentIfNeededSkipsWhenCompleted() {
        defaults.set(true, forKey: OnboardingWindowController.completedKey)
        let onboarding = makeOnboarding(trusted: false)
        XCTAssertFalse(onboarding.presentIfNeeded())
        XCTAssertEqual(onboarding.showCalls, 0)
    }

    func testFinishMarksCompleted() {
        let onboarding = makeOnboarding(trusted: false)
        onboarding.markCompleted()
        XCTAssertTrue(defaults.bool(forKey: OnboardingWindowController.completedKey))
        XCTAssertFalse(onboarding.presentIfNeeded())
    }

    func testAlreadyAuthorizedWithoutServiceCompletesImmediately() {
        let onboarding = makeOnboarding(trusted: true, serviceConfigured: false)
        XCTAssertFalse(onboarding.presentIfNeeded())
        XCTAssertEqual(onboarding.showCalls, 0)
        XCTAssertTrue(defaults.bool(forKey: OnboardingWindowController.completedKey))
    }

    func testOnboardingViewCanFinishRequiresOnlyAccessibilityTrust() {
        var trusted = false
        let permission = PermissionCoordinator(
            isTrustedNow: { trusted },
            openSettingsAction: {},
            runResetCommand: { .success("") }
        )
        let view = OnboardingView(
            permission: permission,
            onFinish: {},
            serviceConfigured: { false }
        )
        XCTAssertFalse(view.canFinish)

        trusted = true
        permission.refresh()
        XCTAssertTrue(view.canFinish)
    }

    func testPresentIfNeededCreatesWindowWithoutExtraTaskHop() async {
        await requireSoleGlanceInstance()
        let permission = PermissionCoordinator(
            isTrustedNow: { false },
            openSettingsAction: {},
            runResetCommand: { .success("") }
        )
        let onboarding = OnboardingWindowController(
            permission: permission,
            defaults: defaults,
            serviceConfigured: { false }
        )
        XCTAssertTrue(onboarding.presentIfNeeded())
        onboarding.finish()
        XCTAssertTrue(defaults.bool(forKey: OnboardingWindowController.completedKey))
    }

    func testActivateRuntimeSkipsSideEffectsWhenRunningUnderXCTest() async {
        await requireSoleGlanceInstance()
        let application = NSApplication.shared
        let previousAppearance = application.appearance
        application.appearance = nil
        let fixture = RuntimeActivationFixture(defaults: defaults, suiteName: suiteName, application: application)
        fixture.store.appearanceMode = .dark
        fixture.store.inputHotkeyEnabled = true
        defer {
            fixture.tearDown()
            application.appearance = previousAppearance
        }

        fixture.activateDefault()

        XCTAssertNil(application.appearance)
        XCTAssertEqual(fixture.purgeCalls, 0)
        XCTAssertNil(fixture.hotkey.activeHotkey)
        XCTAssertNil(fixture.hotkey.activeScreenshotHotkey)
        XCTAssertNil(fixture.hotkey.activeInputHotkey)
        XCTAssertFalse(fixture.monitor.isStarted)
        XCTAssertEqual(fixture.onboarding.showCalls, 0)
    }

    func testActivateRuntimeStartsAllServicesInProductionMode() async throws {
        await requireSoleGlanceInstance()
        let application = NSApplication.shared
        let previousAppearance = application.appearance
        let fixture = RuntimeActivationFixture(defaults: defaults, suiteName: suiteName, application: application)
        fixture.store.appearanceMode = .dark
        fixture.store.inputHotkeyEnabled = false
        defer {
            fixture.tearDown()
            application.appearance = previousAppearance
        }

        fixture.activateProduction()

        XCTAssertEqual(application.appearance?.name, .darkAqua)
        XCTAssertEqual(fixture.purgeCalls, 1)
        XCTAssertEqual(fixture.hotkey.activeHotkey, fixture.store.hotkey)
        XCTAssertEqual(fixture.hotkey.activeScreenshotHotkey, fixture.store.screenshotHotkey)
        XCTAssertNil(fixture.hotkey.activeInputHotkey)
        XCTAssertTrue(fixture.monitor.isStarted)
        XCTAssertEqual(fixture.onboarding.showCalls, 1)

        fixture.store.inputHotkeyEnabled = true
        fixture.activateProduction()
        XCTAssertEqual(fixture.hotkey.activeInputHotkey, fixture.store.inputHotkey)

        fixture.trusted = true
        await waitUntil { fixture.permission.isTrusted }
        XCTAssertTrue(fixture.permission.isTrusted)
    }


    private func makeOnboarding(trusted: Bool, serviceConfigured: Bool = true) -> TestOnboarding {
        let permission = PermissionCoordinator(
            isTrustedNow: { trusted },
            openSettingsAction: {},
            runResetCommand: { .success("") }
        )
        return TestOnboarding(permission: permission, defaults: defaults, serviceConfigured: { serviceConfigured })
    }
}

@MainActor
private final class RuntimeActivationFixture {
    let store: SettingsStore
    let appearance: AppAppearanceController
    let hotkey: HotkeyCoordinator
    let monitor: MouseGestureMonitor
    let hint: HintBarCoordinator
    var trusted = false
    private(set) var permission: PermissionCoordinator!
    private(set) var onboarding: TestOnboarding!
    var purgeCalls = 0

    init(defaults: UserDefaults, suiteName: String, application: NSApplication) {
        store = SettingsStore(defaults: defaults, keychainService: suiteName, keychain: .inMemory())
        appearance = AppAppearanceController(store: store, application: application)
        let center = StartupHotkeyStub()
        let capture = CaptureCoordinator(
            accessibility: AccessibilityCapturer(),
            forced: ForcedCapturer(),
            present: { _, _ in }
        )
        hotkey = HotkeyCoordinator(center: center, capture: capture)
        monitor = MouseGestureMonitor()
        hint = HintBarCoordinator(
            capture: capture,
            monitor: monitor,
            preWarm: ConnectionPreWarmer(settings: { [store] in store.settings }),
            settings: { [store] in store.settings }
        )
        permission = PermissionCoordinator(
            isTrustedNow: { [weak self] in self?.trusted ?? false },
            openSettingsAction: {},
            runResetCommand: { .success("") },
            isScreenRecordingTrustedNow: { true },
            pollInterval: 0.02
        )
        onboarding = TestOnboarding(permission: permission, defaults: defaults, serviceConfigured: { false })
    }

    func activateDefault() {
        GlanceApp.activateRuntime(
            settingsStore: store,
            appearanceController: appearance,
            hotkey: hotkey,
            hint: hint,
            permission: permission,
            onboarding: onboarding,
            purgeLegacyDiskCache: { [weak self] in self?.purgeCalls += 1 }
        )
    }

    func activateProduction() {
        GlanceApp.activateRuntime(
            settingsStore: store,
            appearanceController: appearance,
            hotkey: hotkey,
            hint: hint,
            permission: permission,
            onboarding: onboarding,
            purgeLegacyDiskCache: { [weak self] in self?.purgeCalls += 1 },
            isRunningTests: false
        )
    }

    func tearDown() {
        monitor.stop()
        permission.stopMonitoring()
    }
}

@MainActor
private final class TestOnboarding: OnboardingWindowController {
    var showCalls = 0

    override func showWindow() {
        showCalls += 1
    }
}

@MainActor
private final class StartupHotkeyStub: HotkeyRegistrationPort {
    var onTrigger: ((Hotkey) -> Void)?
    func register(_ hotkey: Hotkey) -> Bool { true }
    func unregister(_ hotkey: Hotkey) {}
}

@MainActor
final class NativePermissionReviewTests: XCTestCase {
    func testAuthorizationDoesNotAutoFinishBeforeServiceConfiguration() async throws {
        await requireSoleGlanceInstance()
        var trusted = false
        var finishCalls = 0
        let permission = PermissionCoordinator(isTrustedNow: { trusted })
        let host = NSHostingView(rootView: OnboardingView(permission: permission, onFinish: { finishCalls += 1 }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 644),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        trusted = true
        permission.refresh()
        XCTAssertEqual(finishCalls, 0, "授权成功不能结束缺服务配置的首启")
        XCTAssertTrue(window.isVisible)
        try NativeUIReviewCapture.save(host, name: "onboarding-configure-service-light")
        window.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(100))
        try NativeUIReviewCapture.save(host, name: "onboarding-configure-service-dark")
    }

    func testPermissionSurfacesRenderRequiredOptionalAndTroubleshootingStates() async throws {
        await requireSoleGlanceInstance()
        for dark in [false, true] {
            let permission = PermissionCoordinator(
                isTrustedNow: { false }, openSettingsAction: {}, runResetCommand: { .success("") },
                isScreenRecordingTrustedNow: { false }
            )
            let suffix = dark ? "dark" : "light"
            try await NativeUIReviewCapture.host(OnboardingView(permission: permission, onFinish: {}),
                name: "onboarding-\(suffix)", size: NSSize(width: 500, height: 644), dark: dark)
            try await NativeUIReviewCapture.host(PermissionGuideView(permission: permission),
                name: "permissions-\(suffix)", size: NSSize(width: 500, height: 560), dark: dark)
            try await NativeUIReviewCapture.host(MismatchGuideSection(permission: permission).padding(24),
                name: "permissions-troubleshooting-\(suffix)", size: NSSize(width: 500, height: 440), dark: dark)
        }
        let trusted = PermissionCoordinator(isTrustedNow: { true }, isScreenRecordingTrustedNow: { true })
        try await NativeUIReviewCapture.host(PermissionGuideView(permission: trusted),
            name: "permissions-trusted", size: NSSize(width: 500, height: 560))
    }

    func testRegionSelectionGuidanceRendersWithoutCapturingScreen() throws {
        let frame = NSRect(x: 0, y: 0, width: 800, height: 500)
        let view = RegionSelectOverlayView(frame: frame)
        try NativeUIReviewCapture.save(view, name: "region-guidance")
    }
}

@MainActor
enum NativeUIReviewCapture {
    static func host<V: View>(_ root: V, name: String, size: NSSize, dark: Bool = false) async throws {
        let host = NSHostingView(rootView: root
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DesignTokens.Settings.background)
            .preferredColorScheme(dark ? .dark : .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(180))
        try save(host, name: name)
    }

    static var savesReviewArtifacts: Bool {
        ProcessInfo.processInfo.environment["GLANCE_SAVE_REVIEW_ARTIFACTS"] == "1"
    }

    static func save(_ view: NSView, name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard savesReviewArtifacts else { return }
        let folder = URL(fileURLWithPath: "/tmp/glance-native-surfaces")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent("\(name).png"))
    }
}
