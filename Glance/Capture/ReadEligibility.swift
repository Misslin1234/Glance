import ApplicationServices
import Foundation

enum ReadEligibility: Equatable, Sendable {
    case eligible
    case denied(Denial)

    enum Denial: Equatable, Sendable {
        case untrusted
        case secureInput
        case passwordField
        case excludedApp
        case unavailable
    }

    nonisolated static func isNonErrorStatus(_ status: AXError) -> Bool {
        switch status {
        case .success, .noValue, .attributeUnsupported, .parameterizedAttributeUnsupported, .notImplemented:
            true
        default:
            false
        }
    }

    nonisolated static func subroleEligibility(
        _ subrole: AccessibilitySelectionReader.AttributeRead
    ) -> ReadEligibility {
        guard isNonErrorStatus(subrole.status) else { return .denied(.unavailable) }
        if subrole.value as? String == "AXSecureTextField" { return .denied(.passwordField) }
        return .eligible
    }
}

enum CapturePrivacyPolicy {
    static let builtInExcludedBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",
        "com.bitwarden.desktop",
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "org.keepassxc.keepassxc",
        "com.lastpass.LastPass",
        "com.dashlane.Dashlane",
        "in.sinew.Enpass-Desktop",
    ]

    private static let normalizedBuiltIn: Set<String> = Set(builtInExcludedBundleIDs.map { $0.lowercased() })

    nonisolated static func normalizeBundleID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func isBuiltInExcluded(_ bundleID: String?) -> Bool {
        guard let normalized = bundleID.flatMap(normalizeBundleID)?.lowercased() else { return false }
        return normalizedBuiltIn.contains(normalized)
    }

    nonisolated static func isExcluded(bundleID: String?, customExcluded: [String]) -> Bool {
        guard let normalized = bundleID.flatMap(normalizeBundleID)?.lowercased() else { return false }
        if normalizedBuiltIn.contains(normalized) { return true }
        return customExcluded.contains { normalizeBundleID($0)?.lowercased() == normalized }
    }
}
