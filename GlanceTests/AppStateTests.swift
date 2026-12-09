import XCTest
@testable import Glance

@MainActor
final class AppStateTests: XCTestCase {
    func testEnabledByDefault() {
        XCTAssertTrue(AppState().isEnabled, "新装用户默认启用取词")
    }

    /// 辅助功能授权按签名/Bundle ID 识别，改 bundle id 会让已授予的授权失效；测试宿主即 Glance.app，钉住构建产物里的值。
    func testAppBundleIdentifierIsFixed() {
        XCTAssertEqual(Bundle.main.bundleIdentifier, "dev.lin.Glance")
    }
}
