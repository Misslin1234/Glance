import ServiceManagement
import XCTest
@testable import Glance

/// 登录启动协调器（工单 #26）：开关状态与系统真实登录项状态对齐，
/// 注册/注销失败有可感知提示且不崩溃。SMAppService 本体不可 mock，
/// 系统状态源经注入闭包替换——「系统设置手动移除后下次启动显示为关」
/// 由 init/refresh 读真实状态的分支覆盖。
@MainActor
final class LoginItemCoordinatorTests: XCTestCase {
    /// 可编程的登录项系统状态替身。
    private final class FakeService {
        var status: SMAppService.Status = .notRegistered
        var registerError: Error?
        var unregisterError: Error?
        var registerCalls = 0
        var unregisterCalls = 0
    }

    private struct StubError: LocalizedError {
        var errorDescription: String? { "stub failure" }
    }

    private func makeCoordinator(_ fake: FakeService) -> LoginItemCoordinator {
        LoginItemCoordinator(
            readStatus: { fake.status },
            register: {
                fake.registerCalls += 1
                if let error = fake.registerError { throw error }
                fake.status = .enabled
            },
            unregister: {
                fake.unregisterCalls += 1
                if let error = fake.unregisterError { throw error }
                fake.status = .notRegistered
            }
        )
    }

    /// 启动时同步读一次系统真实状态：已注册显示开，未注册显示关（不闪错状态）。
    func testInitialStateAlignsWithSystemStatus() {
        let registered = FakeService()
        registered.status = .enabled
        XCTAssertTrue(makeCoordinator(registered).isEnabled)

        let unregistered = FakeService()
        unregistered.status = .notRegistered
        XCTAssertFalse(makeCoordinator(unregistered).isEnabled)
    }

    /// 状态对齐分支：用户在系统设置手动移除登录项后，下次启动读到 .notRegistered，
    /// 开关显示为关（init 读真实状态，不读本地缓存）。
    func testLaunchAfterExternalRemovalShowsOff() {
        let fake = FakeService()
        fake.status = .enabled
        XCTAssertTrue(makeCoordinator(fake).isEnabled, "注册态启动显示开")

        fake.status = .notRegistered // 系统设置里手动移除
        XCTAssertFalse(makeCoordinator(fake).isEnabled, "下次启动开关对齐为关")
    }

    /// 已登记但需在系统设置里允许：开关不为开，且暴露待批准提示。
    func testRequiresApprovalShowsOffWithApprovalHint() {
        let fake = FakeService()
        fake.status = .requiresApproval
        let coordinator = makeCoordinator(fake)
        XCTAssertFalse(coordinator.isEnabled)
        XCTAssertTrue(coordinator.needsApproval)
    }

    /// 开启开关：注册成功，重读真实状态定格为开。
    func testEnableRegistersAndTurnsOn() {
        let fake = FakeService()
        let coordinator = makeCoordinator(fake)
        coordinator.setEnabled(true)
        XCTAssertEqual(fake.registerCalls, 1)
        XCTAssertEqual(fake.unregisterCalls, 0)
        XCTAssertTrue(coordinator.isEnabled)
        XCTAssertNil(coordinator.lastError)
    }

    /// 关闭开关：注销成功，重读真实状态定格为关。
    func testDisableUnregistersAndTurnsOff() {
        let fake = FakeService()
        fake.status = .enabled
        let coordinator = makeCoordinator(fake)
        coordinator.setEnabled(false)
        XCTAssertEqual(fake.unregisterCalls, 1)
        XCTAssertEqual(fake.registerCalls, 0)
        XCTAssertFalse(coordinator.isEnabled)
        XCTAssertNil(coordinator.lastError)
    }

    /// 注册失败：开关弹回实际状态（关），给出可感知提示，不崩溃。
    func testRegisterFailureKeepsOffAndSurfacesError() {
        let fake = FakeService()
        fake.registerError = StubError()
        let coordinator = makeCoordinator(fake)
        coordinator.setEnabled(true)
        XCTAssertFalse(coordinator.isEnabled, "失败时开关弹回系统实际状态")
        XCTAssertNotNil(coordinator.lastError)
    }

    /// 注销失败：开关弹回实际状态（开），给出可感知提示，不崩溃。
    func testUnregisterFailureKeepsOnAndSurfacesError() {
        let fake = FakeService()
        fake.status = .enabled
        fake.unregisterError = StubError()
        let coordinator = makeCoordinator(fake)
        coordinator.setEnabled(false)
        XCTAssertTrue(coordinator.isEnabled, "注销失败，登录项仍在，开关保持开")
        XCTAssertNotNil(coordinator.lastError)
    }

    /// 上一次失败的提示在下一次操作前清空，成功后不残留。
    func testSuccessfulToggleClearsPreviousError() {
        let fake = FakeService()
        fake.registerError = StubError()
        let coordinator = makeCoordinator(fake)
        coordinator.setEnabled(true)
        XCTAssertNotNil(coordinator.lastError)

        fake.registerError = nil
        coordinator.setEnabled(true)
        XCTAssertTrue(coordinator.isEnabled)
        XCTAssertNil(coordinator.lastError)
    }
}
