import XCTest
@testable import Glance

/// 直连真实 Keychain（测试宿主即本机登录钥匙串）；用独立 service 隔离并在后台任务执行，
/// 避免阻塞主线程触发 Main Thread Checker。
final class KeychainStoreTests: XCTestCase {
    private let service = "dev.lin.Glance.tests.keychain"
    private let account = "apiKey"

    override func setUp() async throws {
        try await super.setUp()
        let service = self.service
        let account = self.account
        await Task.detached {
            _ = KeychainStore.delete(service: service, account: account)
        }.value
    }

    override func tearDown() async throws {
        let service = self.service
        let account = self.account
        await Task.detached {
            _ = KeychainStore.delete(service: service, account: account)
        }.value
        try await super.tearDown()
    }

    func testWriteReadRoundtrip() async {
        let service = self.service
        let account = self.account
        let read = await Task.detached { () -> String? in
            KeychainStore.write("sk-secret", service: service, account: account)
            return KeychainStore.read(service: service, account: account)
        }.value
        XCTAssertEqual(read, "sk-secret")
    }

    func testWriteOverwritesExistingValue() async {
        let service = self.service
        let account = self.account
        let read = await Task.detached { () -> String? in
            KeychainStore.write("first", service: service, account: account)
            KeychainStore.write("second", service: service, account: account)
            return KeychainStore.read(service: service, account: account)
        }.value
        XCTAssertEqual(read, "second")
    }

    func testReadMissingReturnsNil() async {
        let service = self.service
        let account = self.account
        let read = await Task.detached {
            KeychainStore.read(service: service, account: account)
        }.value
        XCTAssertNil(read)
    }

    /// 空串等价于删除：不留旧机密。
    func testWritingEmptyStringDeletes() async {
        let service = self.service
        let account = self.account
        let read = await Task.detached { () -> String? in
            KeychainStore.write("sk-secret", service: service, account: account)
            KeychainStore.write("", service: service, account: account)
            return KeychainStore.read(service: service, account: account)
        }.value
        XCTAssertNil(read)
    }

    func testDeleteMissingItemDoesNotCrash() async {
        let service = self.service
        let account = self.account
        let read = await Task.detached { () -> String? in
            KeychainStore.delete(service: service, account: account)
            return KeychainStore.read(service: service, account: account)
        }.value
        XCTAssertNil(read)
    }
}
