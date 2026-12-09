import AppKit
import Foundation
import os
import OSLog
import UniformTypeIdentifiers

enum GlanceLog {
    static let subsystem = "dev.lin.Glance"

    static let network = Logger(subsystem: subsystem, category: "network")
    static let translation = Logger(subsystem: subsystem, category: "translation")
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let permissions = Logger(subsystem: subsystem, category: "permissions")
    static let hotkey = Logger(subsystem: subsystem, category: "hotkey")
    static let storage = Logger(subsystem: subsystem, category: "storage")
    static let dictionary = Logger(subsystem: subsystem, category: "dictionary")
}

enum DiagnosticsExporter {
    static let maxEntries = 1_000
    static let maxReportBytes = 256 * 1024

    struct EnvironmentSnapshot: Sendable {
        let appVersion: String
        let buildNumber: String
        let osVersion: String
        let accessibilityTrusted: Bool
        let screenRecordingTrusted: Bool
        let generatedAt: Date

        @MainActor
        static func current(permission: PermissionCoordinator) -> EnvironmentSnapshot {
            let info = Bundle.main.infoDictionary
            return EnvironmentSnapshot(
                appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown",
                buildNumber: info?["CFBundleVersion"] as? String ?? "unknown",
                osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                accessibilityTrusted: permission.isTrusted,
                screenRecordingTrusted: permission.isScreenRecordingTrusted,
                generatedAt: Date()
            )
        }
    }

    private static let redactionRules: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: #"(?i)\bBearer\s+(?!\[REDACTED\])[A-Za-z0-9._~+/=-]{8,}"#), "Bearer [REDACTED]"),
        (try! NSRegularExpression(pattern: #"(?i)\b(x-api-key|authorization|api[_-]?key|access[_-]?token|secret)\s*([:=]\s*)(?!Bearer\b|\[REDACTED\])[^\s,;\"']+"#), "$1$2[REDACTED]"),
        (try! NSRegularExpression(pattern: #"\b(?:sk|rk|pk)-[A-Za-z0-9._-]{12,}\b"#), "[REDACTED_KEY]"),
        (try! NSRegularExpression(pattern: #"(https?://)([^/\s:@]+:[^/\s@]+)@"#), "$1[REDACTED]@"),
    ]

    static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        for (regex, template) in redactionRules {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return result
    }

    static func collectReport(
        snapshot: EnvironmentSnapshot,
        sinceHours: Double = 24
    ) async -> String {
        await Task.detached(priority: .userInitiated) {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

            var lines: [String] = [
                "# Glance Diagnostics Report",
                "Generated: \(formatter.string(from: snapshot.generatedAt))",
                "Version: \(snapshot.appVersion) (\(snapshot.buildNumber))",
                "macOS: \(snapshot.osVersion)",
                "Accessibility Trusted: \(snapshot.accessibilityTrusted)",
                "Screen Recording Trusted: \(snapshot.screenRecordingTrusted)",
                "",
                "## Recent Logs (last \(Int(sinceHours))h, redacted)",
            ]

            do {
                let store = try OSLogStore(scope: .currentProcessIdentifier)
                let since = snapshot.generatedAt.addingTimeInterval(-max(1, sinceHours) * 3600)
                let position = store.position(date: since)
                let predicate = NSPredicate(format: "subsystem == %@", GlanceLog.subsystem)
                let rawEntries = try store.getEntries(at: position, matching: predicate)

                var logLines: [String] = []
                for entry in rawEntries {
                    guard let log = entry as? OSLogEntryLog else { continue }
                    let timestamp = formatter.string(from: log.date)
                    let level = levelLabel(log.level)
                    let message = redact(log.composedMessage)
                    logLines.append("[\(timestamp)] [\(level)] [\(log.category)] \(message)")
                }

                if logLines.isEmpty {
                    lines.append("(No matching log entries in current process)")
                } else {
                    if logLines.count > maxEntries {
                        lines.append("... (\(logLines.count - maxEntries) earlier entries omitted)")
                        logLines = Array(logLines.suffix(maxEntries))
                    }
                    lines.append(contentsOf: logLines)
                }
            } catch {
                lines.append("Failed to read OSLogStore: \(redact(error.localizedDescription))")
            }

            return trimToByteLimit(lines.joined(separator: "\n"), maxBytes: maxReportBytes)
        }.value
    }

    @MainActor
    static func exportWithSavePanel(permission: PermissionCoordinator) async -> Result<URL?, Error> {
        let snapshot = EnvironmentSnapshot.current(permission: permission)
        let report = await collectReport(snapshot: snapshot)

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        let stamp = filenameTimestamp(snapshot.generatedAt)
        panel.nameFieldStringValue = "glance-diagnostics-\(stamp).txt"
        panel.title = "导出脱敏诊断日志"
        panel.prompt = "导出"

        guard panel.runModal() == .OK, let url = panel.url else {
            return .success(nil)
        }
        do {
            try report.write(to: url, atomically: true, encoding: .utf8)
            return .success(url)
        } catch {
            GlanceLog.storage.error("导出诊断日志失败：\(error.localizedDescription, privacy: .public)")
            return .failure(error)
        }
    }

    private static func filenameTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    private static func levelLabel(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "DEBUG"
        case .info: "INFO"
        case .notice: "NOTICE"
        case .error: "ERROR"
        case .fault: "FAULT"
        default: "LOG"
        }
    }

    private static func trimToByteLimit(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let suffix = "\n... (truncated)"
        let budget = max(0, maxBytes - suffix.utf8.count)
        var end = text.startIndex
        var bytes = 0
        for char in text {
            let charBytes = char.utf8.count
            guard bytes + charBytes <= budget else { break }
            bytes += charBytes
            end = text.index(after: end)
        }
        return String(text[..<end]) + suffix
    }
}
