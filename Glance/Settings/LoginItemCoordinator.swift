import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
final class LoginItemCoordinator {
    private let readStatus: () -> SMAppService.Status
    private let registerService: () throws -> Void
    private let unregisterService: () throws -> Void

    private(set) var isEnabled = false
    private(set) var needsApproval = false
    private(set) var lastError: String?

    init(
        readStatus: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status },
        register: @escaping () throws -> Void = { try SMAppService.mainApp.register() },
        unregister: @escaping () throws -> Void = { try SMAppService.mainApp.unregister() }
    ) {
        self.readStatus = readStatus
        self.registerService = register
        self.unregisterService = unregister
        refresh()
    }

    func setEnabled(_ enabled: Bool) {
        lastError = nil
        do {
            try enabled ? registerService() : unregisterService()
        } catch {
            lastError = (enabled ? "无法开启登录启动：" : "无法关闭登录启动：")
                + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        refresh()
    }

    @discardableResult
    func refresh() -> Bool {
        let status = readStatus()
        isEnabled = status == .enabled
        needsApproval = status == .requiresApproval
        return isEnabled
    }
}
