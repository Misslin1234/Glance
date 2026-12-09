import AppKit
import SwiftUI
import XCTest
@testable import Glance

@MainActor
final class SettingsNavigationRailTests: ProviderEditorTestCase {
    func testSettingsWindowKeepsTrafficLightsInsideSidebarWithoutShiftingPlainWindows() async throws {
        await requireSoleGlanceInstance()
        XCTAssertEqual(
            SettingsNavigationRail.railWidth,
            DesignTokens.Settings.sidebarWidth,
            "设置侧栏应与 DesignTokens.Settings.sidebarWidth（172pt）一致"
        )

        let window = makeWindow(section: .actions, size: NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        let contentView = try XCTUnwrap(window.contentView)
        let frameView = try XCTUnwrap(contentView.superview)
        frameView.layoutSubtreeIfNeeded()

        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let miniButton = try XCTUnwrap(window.standardWindowButton(.miniaturizeButton))
        let zoomButton = try XCTUnwrap(window.standardWindowButton(.zoomButton))

        let closeMidX = closeButton.convert(closeButton.bounds, to: nil).midX
        let miniMidX = miniButton.convert(miniButton.bounds, to: nil).midX
        let zoomMaxX = zoomButton.convert(zoomButton.bounds, to: nil).maxX

        XCTAssertLessThan(zoomMaxX, SettingsNavigationRail.railWidth, "三枚交通灯按钮必须完整落在侧栏以内")
        XCTAssertGreaterThan(miniMidX, closeMidX)

        window.setContentSize(NSSize(width: DesignTokens.Settings.minimumWidth, height: DesignTokens.Settings.minimumHeight))
        frameView.layoutSubtreeIfNeeded()
        let resizedZoomMaxX = zoomButton.convert(zoomButton.bounds, to: nil).maxX
        XCTAssertLessThan(resizedZoomMaxX, SettingsNavigationRail.railWidth, "缩到最小宽度后交通灯仍须完整落在侧栏内")

        let plainWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        plainWindow.isReleasedWhenClosed = false
        defer { plainWindow.close() }
        let plainObserver = SettingsWindowLifecycleObserver.LifecycleObserverView()
        plainWindow.contentView = plainObserver
        plainWindow.contentView?.superview?.layoutSubtreeIfNeeded()
        XCTAssertEqual(
            try windowButtonCenterX(.closeButton, in: plainWindow),
            closeMidX,
            accuracy: 0.5,
            "设置窗口保持原生交通灯坐标，不偏移普通窗口或自身交通灯"
        )
    }

    func testSettingsLabeledSidebarExposesMastheadAndAllSectionsWithoutCalloutOverlay() async throws {
        await requireSoleGlanceInstance()
        let session = SettingsSession(store: store, initialSection: .general, providerEditor: editor)
        let window = makeWindow(
            size: NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight),
            session: session
        )
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        let contentView = try XCTUnwrap(window.contentView)
        contentView.layoutSubtreeIfNeeded()

        XCTAssertNotNil(
            nativeAccessibleElement(containing: "Glance 设置", in: window),
            "侧栏顶部应展示 Glance 品牌标识"
        )

        for section in SettingsSection.allCases {
            XCTAssertNotNil(
                nativeAccessibleElement(containing: section.rawValue, role: .button, in: window),
                "常驻侧栏分类行应提供文字与无障碍标签：\(section.rawValue)"
            )
        }

        let glossaryButton = try XCTUnwrap(
            nativeAccessibleElement(containing: SettingsSection.glossary.rawValue, role: .button, in: window)
        )
        XCTAssertTrue(pressNativeButton(glossaryButton))
        await waitUntil { session.selectedSection == .glossary }
        XCTAssertEqual(session.selectedSection, .glossary)
    }

    func testClickingSettingsRailSectionsUpdatesSelectionAndAccessibilityState() async throws {
        await requireSoleGlanceInstance()
        let session = SettingsSession(store: store, initialSection: .general, providerEditor: editor)
        let window = makeWindow(
            size: NSSize(width: DesignTokens.Settings.initialWidth, height: DesignTokens.Settings.initialHeight),
            session: session
        )
        defer { window.close() }
        await waitUntil { nativeAccessibleElement(containing: "应用外观", in: window) != nil }

        let transitions: [(SettingsSection, String)] = [
            (.shortcuts, "选中文字取词"),
            (.glossary, "添加术语"),
            (.services, "测试连接"),
            (.actions, "添加动作"),
            (.translation, "目标语言"),
            (.general, "应用外观"),
        ]

        for (targetSection, expectedContentLabel) in transitions {
            let targetButton = try XCTUnwrap(
                nativeAccessibleElement(containing: targetSection.rawValue, role: .button, in: window)
            )
            XCTAssertTrue(pressNativeButton(targetButton))
            await waitUntil { session.selectedSection == targetSection }
            await waitUntil { nativeAccessibleElement(containing: expectedContentLabel, in: window) != nil }
            XCTAssertEqual(session.selectedSection, targetSection)
            XCTAssertNotNil(nativeAccessibleElement(containing: expectedContentLabel, in: window))

            let refreshedTarget = try XCTUnwrap(
                nativeAccessibleElement(containing: targetSection.rawValue, role: .button, in: window)
            )
            XCTAssertTrue(isNativeElementSelected(refreshedTarget), "选中后导航按钮应报告已选中状态")
            for other in SettingsSection.allCases where other != targetSection {
                let otherButton = try XCTUnwrap(
                    nativeAccessibleElement(containing: other.rawValue, role: .button, in: window)
                )
                XCTAssertFalse(isNativeElementSelected(otherButton), "未选中导航按钮不应保持选中状态")
            }
        }
    }
}
