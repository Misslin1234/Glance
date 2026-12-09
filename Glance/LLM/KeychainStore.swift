import Foundation
import os
import Security

enum KeychainReadResult: Equatable, Sendable {
    case found(String)
    case notFound
    case failed(OSStatus)

    var value: String? {
        if case .found(let value) = self { return value }
        return nil
    }
}

enum KeychainStore {
    private static let logger = Logger(subsystem: "dev.lin.Glance", category: "KeychainStore")

    static func readResult(service: String, account: String) -> KeychainReadResult {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let decoded = String(data: data, encoding: .utf8) else {
                logger.error("Keychain read decoded invalid UTF-8 for service \(service, privacy: .public)")
                return .failed(errSecDecode)
            }
            return .found(decoded)
        case errSecItemNotFound:
            return .notFound
        default:
            logger.error("Keychain read failed for service \(service, privacy: .public) status \(status)")
            return .failed(status)
        }
    }

    static func read(service: String, account: String) -> String? {
        readResult(service: service, account: account).value
    }

    @discardableResult
    static func write(_ value: String, service: String, account: String) -> OSStatus {
        guard !value.isEmpty else { return delete(service: service, account: account) }
        let query = baseQuery(service: service, account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            }
        }
        if status != errSecSuccess {
            logger.error("Keychain write failed for service \(service, privacy: .public) status \(status)")
        }
        return status
    }

    @discardableResult
    static func delete(service: String, account: String) -> OSStatus {
        let status = SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        if status == errSecItemNotFound { return errSecSuccess }
        if status != errSecSuccess {
            logger.error("Keychain delete failed for service \(service, privacy: .public) status \(status)")
        }
        return status
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

struct KeychainStorage: Sendable {
    var readResult: @Sendable (_ service: String, _ account: String) -> KeychainReadResult
    var write: @Sendable (_ value: String, _ service: String, _ account: String) -> OSStatus

    init(
        readResult: @escaping @Sendable (_ service: String, _ account: String) -> KeychainReadResult,
        write: @escaping @Sendable (_ value: String, _ service: String, _ account: String) -> OSStatus
    ) {
        self.readResult = readResult
        self.write = write
    }

    init(
        read: @escaping @Sendable (_ service: String, _ account: String) -> String?,
        write: @escaping @Sendable (_ value: String, _ service: String, _ account: String) -> OSStatus
    ) {
        self.readResult = { service, account in
            read(service, account).map(KeychainReadResult.found) ?? .notFound
        }
        self.write = write
    }

    var read: @Sendable (_ service: String, _ account: String) -> String? {
        let reader = readResult
        return { service, account in reader(service, account).value }
    }

    func read(service: String, account: String) -> String? { readResult(service, account).value }

    func readResult(service: String, account: String) -> KeychainReadResult { readResult(service, account) }

    @discardableResult
    func write(_ value: String, service: String, account: String) -> OSStatus { write(value, service, account) }

    @discardableResult
    func delete(service: String, account: String) -> OSStatus { write("", service, account) }

    static let live = KeychainStorage(readResult: KeychainStore.readResult, write: KeychainStore.write)

    static func inMemory(initial: [String: String] = [:]) -> KeychainStorage {
        let storage = OSAllocatedUnfairLock(initialState: initial.filter { !$0.value.isEmpty })
        return KeychainStorage(
            readResult: { service, account in
                storage.withLock { $0["\(service):\(account)"] }.map(KeychainReadResult.found) ?? .notFound
            },
            write: { value, service, account in
                storage.withLock { $0["\(service):\(account)"] = value.isEmpty ? nil : value }
                return errSecSuccess
            }
        )
    }
}
