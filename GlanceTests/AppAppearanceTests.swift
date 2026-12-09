import AppKit
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class AppAppearanceTests: XCTestCase {
    func testStartupAndLiveChangesReachExistingSwiftUIWindowsAndNewFloatingPanels() async throws {
        await requireSoleGlanceInstance()
        let application = NSApplication.shared
        let previousAppearance = application.appearance
        application.appearance = nil
        let systemName = application.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let suite = "dev.lin.Glance.tests.appearance.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = SettingsStore(defaults: defaults, keychainService: suite, keychain: .inMemory())
        store.appearanceMode = .dark
        let controller = AppAppearanceController(store: store, application: application)
        controller.start()
        var windowScheme: ColorScheme?
        let window = NSWindow(contentViewController: NSHostingController(rootView:
            AppearanceProbe { windowScheme = $0 }))
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 240, height: 120))
        window.orderFront(nil)
        defer {
            window.close()
            application.appearance = previousAppearance
            defaults.removePersistentDomain(forName: suite)
        }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(windowScheme, .dark, "启动时应用已保存的选择，SwiftUI 也须继承")

        for mode in [AppAppearanceMode.light, .dark, .light, .system] {
            store.appearanceMode = mode
            try await Task.sleep(for: .milliseconds(120))
            let expectedName = mode.appearance?.name ?? systemName
            let expectedScheme: ColorScheme = expectedName == .darkAqua ? .dark : .light
            XCTAssertEqual(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), expectedName)
            XCTAssertEqual(windowScheme, expectedScheme, "已打开的 SwiftUI 窗口实时切换")
            XCTAssertNil(window.appearance)
            var panelScheme: ColorScheme?
            let panel = NonActivatingPanel.floating(contentViewController: NSHostingController(rootView:
                AppearanceProbe { panelScheme = $0 }))
            panel.isReleasedWhenClosed = false
            panel.setContentSize(NSSize(width: 240, height: 120))
            panel.orderFront(nil)
            try await Task.sleep(for: .milliseconds(120))
            XCTAssertEqual(panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), expectedName)
            XCTAssertEqual(panelScheme, expectedScheme, "新浮动面板继承当前选择")
            XCTAssertNil(panel.appearance)
            panel.close()
        }
        XCTAssertNil(application.appearance, "回到跟随系统必须清除覆盖")
        withExtendedLifetime(controller) {}
    }

    func testHighContrastTokensResolveDistinctValuesAndStreamingMeetsWCAGAA() throws {
        func resolve(_ color: Color, appearanceName: NSAppearance.Name) throws -> NSColor {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            var out: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                out = NSColor(color).usingColorSpace(.sRGB)
            }
            return try XCTUnwrap(out)
        }
        func composite(_ fg: NSColor, over bg: NSColor) -> (r: Double, g: Double, b: Double) {
            let a = Double(fg.alphaComponent)
            return (
                Double(fg.redComponent) * a + Double(bg.redComponent) * (1 - a),
                Double(fg.greenComponent) * a + Double(bg.greenComponent) * (1 - a),
                Double(fg.blueComponent) * a + Double(bg.blueComponent) * (1 - a)
            )
        }
        func luminance(_ c: (r: Double, g: Double, b: Double)) -> Double {
            func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        }
        func contrastRatio(_ fg: NSColor, over bg: NSColor) -> Double {
            let l1 = luminance(composite(fg, over: bg))
            let l2 = luminance((Double(bg.redComponent), Double(bg.greenComponent), Double(bg.blueComponent)))
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }

        defer { DesignTokens.highContrastOverride = nil }
        DesignTokens.highContrastOverride = false
        let lightStreaming = try resolve(DesignTokens.textStreaming, appearanceName: .aqua)
        let lightBG = try resolve(DesignTokens.Chrome.background, appearanceName: .aqua)
        XCTAssertGreaterThanOrEqual(contrastRatio(lightStreaming, over: lightBG), 4.5, "浅色流式正文应达到 WCAG AA 4.5:1")

        let darkStreaming = try resolve(DesignTokens.textStreaming, appearanceName: .darkAqua)
        let darkBG = try resolve(DesignTokens.Chrome.background, appearanceName: .darkAqua)
        XCTAssertGreaterThanOrEqual(contrastRatio(darkStreaming, over: darkBG), 4.5, "深色流式正文应达到 WCAG AA 4.5:1")

        let lightBorder = try resolve(DesignTokens.Chrome.hairlineBorder, appearanceName: .aqua)

        DesignTokens.highContrastOverride = true
        let lightHCStreaming = try resolve(DesignTokens.textStreaming, appearanceName: .aqua)
        let darkHCStreaming = try resolve(DesignTokens.textStreaming, appearanceName: .darkAqua)
        XCTAssertGreaterThan(contrastRatio(lightHCStreaming, over: lightBG), contrastRatio(lightStreaming, over: lightBG))
        XCTAssertGreaterThan(contrastRatio(darkHCStreaming, over: darkBG), contrastRatio(darkStreaming, over: darkBG))

        let lightHCBorder = try resolve(DesignTokens.Chrome.hairlineBorder, appearanceName: .aqua)
        XCTAssertGreaterThan(lightHCBorder.alphaComponent, lightBorder.alphaComponent)
    }
}

private struct AppearanceProbe: View {
    @Environment(\.colorScheme) private var colorScheme
    let record: (ColorScheme) -> Void

    var body: some View {
        Text("外观继承检查")
            .onAppear { record(colorScheme) }
            .onChange(of: colorScheme) { _, scheme in record(scheme) }
    }
}
