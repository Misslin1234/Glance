import XCTest
@testable import Glance

/// 划字预热（工单 #13）：注入 session 断言预热请求发出、同 host 窗口节流、
/// 换 host 不节流、非法 URL 静默跳过；失败静默经节流计数间接断言。
@MainActor
final class ConnectionPreWarmerTests: XCTestCase {
    override func tearDown() async throws {
        URLProtocolStub.reset()
        try await super.tearDown()
    }

    private func makeWarmer(baseURL: String, apiKey: String = "sk-test") -> ConnectionPreWarmer {
        ConnectionPreWarmer(
            session: URLProtocolStub.makeSession(),
            settings: { LLMSettings(baseURL: baseURL, apiKey: apiKey) }
        )
    }

    /// 预热打到 base URL 的 host 根路径，HEAD 方法。
    func testFiresHeadToProviderHostRoot() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200))
        let warmer = makeWarmer(baseURL: "https://unit.test/v4")

        warmer.preWarm()
        await waitUntil { !recorder.all.isEmpty }

        XCTAssertEqual(recorder.all.first?.url?.scheme, "https")
        XCTAssertEqual(recorder.all.first?.url?.host, "unit.test", "预热打到 host 根路径")
        XCTAssertTrue(recorder.all.first?.url?.path.isEmpty ?? false)
        XCTAssertEqual(recorder.all.first?.httpMethod, "HEAD")
    }

    func testTrimsWhitespaceAroundBaseURLBeforeWarmingHostRoot() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200))
        let warmer = makeWarmer(baseURL: "  https://unit.test/v4 \n")

        warmer.preWarm()
        await waitUntil { !recorder.all.isEmpty }

        XCTAssertEqual(recorder.all.first?.url?.absoluteString, "https://unit.test")
        XCTAssertEqual(recorder.all.first?.httpMethod, "HEAD")
    }

    /// 同 host 窗口内多次预热只发一次（节流在协调器侧的多次划选下生效）。
    func testThrottlesSameHostWithinWindow() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200))
        let warmer = makeWarmer(baseURL: "https://unit.test/v4")

        warmer.preWarm()
        warmer.preWarm()
        warmer.preWarm()
        await waitUntil { !recorder.all.isEmpty }
        try? await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(recorder.all.count, 1, "窗口内同 host 只预热一次")
    }

    /// 换服务商 host 不受彼此窗口约束。
    func testDifferentHostNotThrottled() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200))
        let current = SettingsBox(baseURL: "https://a.test/v4")
        let warmer = ConnectionPreWarmer(
            session: URLProtocolStub.makeSession(),
            settings: { LLMSettings(baseURL: current.baseURL, apiKey: "sk-test") }
        )

        warmer.preWarm()
        current.baseURL = "https://b.test/v4"
        warmer.preWarm()
        await waitUntil { recorder.all.count == 2 }

        XCTAssertEqual(Set(recorder.all.compactMap(\.url?.host)), ["a.test", "b.test"])
    }

    func testDifferentPortOrSchemeOnSameHostNotThrottled() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200))
        let current = SettingsBox(baseURL: "http://localhost:11434/v1")
        let warmer = ConnectionPreWarmer(
            session: URLProtocolStub.makeSession(),
            settings: { LLMSettings(baseURL: current.baseURL, apiKey: "sk-test") }
        )

        warmer.preWarm()
        current.baseURL = "http://localhost:8080/v1"
        warmer.preWarm()
        current.baseURL = "https://localhost:8080/v1"
        warmer.preWarm()
        await waitUntil { recorder.all.count == 3 }

        XCTAssertEqual(
            Set(recorder.all.compactMap(\.url?.absoluteString)),
            ["http://localhost:11434", "http://localhost:8080", "https://localhost:8080"]
        )
    }

    func testSkipsPreWarmWhenAPIKeyIsEmptyOrWhitespaceOnly() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200))

        for blankKey in ["", "   \n\t "] {
            let warmer = makeWarmer(baseURL: "https://unit.test/v4", apiKey: blankKey)
            warmer.preWarm()
        }
        try? await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(recorder.all.isEmpty, "未配置可用 API Key 时不应向默认服务商发预热请求")
    }

    /// 预热失败（网关不可达）静默：不抛、不影响后续；失败也计入节流窗口。
    func testFailedWarmIsSilentAndStillThrottles() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 0, error: URLError(.notConnectedToInternet)))
        let warmer = makeWarmer(baseURL: "https://unit.test/v4")

        warmer.preWarm()
        await waitUntil { !recorder.all.isEmpty }
        warmer.preWarm()
        try? await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(recorder.all.count, 1, "失败静默不重试，窗口内同样节流")
    }

    /// 生产默认会话必须是 SharedNetworkSession（工单 #18 收尾）：预热与翻译流共用
    /// 同一实例，免握手才成立；单独回归 `.shared` 会暖错连接池、HEAD 响应重新落盘。
    func testDefaultSessionIsSharedEphemeralInstance() {
        XCTAssertTrue(ConnectionPreWarmer(settings: { LLMSettings() }).session === SharedNetworkSession.shared)
    }

    /// 非法 base URL：静默跳过，不发请求。
    func testInvalidBaseURLSkipsSilently() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        let warmer = makeWarmer(baseURL: "not a url")

        warmer.preWarm()
        try? await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(recorder.all.isEmpty)
    }

    func testSwitchingDefaultProviderTriggersPreWarmForNewHost() async throws {
        let suiteName = "dev.lin.Glance.prewarm.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(defaults: defaults, keychain: .inMemory())

        var first = try XCTUnwrap(store.draft(for: store.defaultProviderProfile.id))
        first.baseURL = "https://first.unit.test/v1"
        first.model = "m1"
        first.apiKey = "sk-first"
        XCTAssertNil(store.saveProviderDraft(first))

        var second = store.newProviderDraft(copying: first)
        second.name = "备选"
        second.baseURL = "https://second.unit.test/v1"
        second.model = "m2"
        second.apiKey = "sk-second"
        XCTAssertNil(store.saveProviderDraft(second))

        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200))
        let warmer = ConnectionPreWarmer(session: URLProtocolStub.makeSession(), settings: { store.settings })
        store.onDefaultProviderDidChange = { warmer.preWarm() }

        XCTAssertTrue(store.setDefaultProvider(second.id))
        await waitUntil { recorder.all.count == 1 }
        XCTAssertEqual(recorder.all.first?.url?.host, "second.unit.test")
        XCTAssertEqual(recorder.all.first?.httpMethod, "HEAD")

        XCTAssertTrue(store.setDefaultProvider(second.id))
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(recorder.all.count, 1, "未切换方案时不重复触发预热")
    }
}

/// 可变设置盒：让注入的 settings 闭包能读到测试中变化的值。
@MainActor
private final class SettingsBox {
    var baseURL: String
    init(baseURL: String) {
        self.baseURL = baseURL
    }
}
