import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Darwin
import Foundation

@MainActor
final class AccessibilityCapturer: AccessibilityCapturePort {
    private let executor: AXCaptureExecutor
    private let environment: () -> AXCaptureEnvironment?
    private let isTrustedCheck: (Bool) -> Bool
    private let excludedBundleIDs: () -> [String]

    init(
        executor: AXCaptureExecutor = AXCaptureExecutor(),
        environment: @escaping () -> AXCaptureEnvironment? = { AXCaptureEnvironment.current() },
        excludedBundleIDs: @escaping () -> [String] = { [] },
        isTrusted: @escaping (Bool) -> Bool = { promptIfNeeded in
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": promptIfNeeded] as CFDictionary)
        }
    ) {
        self.executor = executor
        self.environment = environment
        self.excludedBundleIDs = excludedBundleIDs
        self.isTrustedCheck = isTrusted
    }

    func makeRequest(kind: AXWorkKind, isCurrent: @escaping @MainActor () -> Bool) -> AccessibilityCaptureRequest {
        let source = environment()
        let context = AccessibilityCaptureRequest.Context(
            source: source?.identity,
            currentSource: { [environment] in environment()?.identity },
            intentIsCurrent: isCurrent
        )
        return AccessibilityCaptureRequest(
            context: context,
            isTrusted: isTrustedCheck,
            isSecureInput: { IsSecureEventInputEnabled() },
            checkEligibility: { [self] promptIfNeeded in
                guard isTrustedCheck(promptIfNeeded) else { return .denied(.untrusted) }
                guard !IsSecureEventInputEnabled() else { return .denied(.secureInput) }
                if CapturePrivacyPolicy.isExcluded(bundleID: source?.targetApp, customExcluded: excludedBundleIDs()) {
                    return .denied(.excludedApp)
                }
                return await perform(.eligibility, source: source, kind: kind, context: context)?.eligibility
                    ?? .denied(.unavailable)
            },
            fetchSelection: { [self] _ in
                if CapturePrivacyPolicy.isExcluded(bundleID: source?.targetApp, customExcluded: excludedBundleIDs()) {
                    return .denied(.excludedApp)
                }
                guard let result = await perform(.read, source: source, kind: kind, context: context) else {
                    return .denied(.unavailable)
                }
                if case .denied(let denial) = result.eligibility { return .denied(denial) }
                return result.selection.map(AccessibilityCaptureRequest.SelectionResult.selected)
                    ?? .missing(eligibilityVerified: true)
            }
        )
    }

    func prepareAccessibilityTree() {
        guard isTrustedCheck(false), !IsSecureEventInputEnabled(), let snapshot = environment() else { return }
        guard !CapturePrivacyPolicy.isExcluded(bundleID: snapshot.targetApp, customExcluded: excludedBundleIDs()) else {
            return
        }
        executor.prepare(snapshot, canStart: { [environment] in environment()?.identity == snapshot.identity })
    }

    private func perform(
        _ operation: AXCaptureOperation,
        source: AXCaptureEnvironment?,
        kind: AXWorkKind,
        context: AccessibilityCaptureRequest.Context
    ) async -> AXCaptureResult? {
        guard context.isCurrent, let source else { return nil }
        guard let result = await executor.perform(
            operation,
            source: source,
            kind: kind,
            canStart: { context.isCurrent }
        ) else { return nil }
        guard context.isCurrent, isTrustedCheck(false), !IsSecureEventInputEnabled() else { return nil }
        return result
    }
}

struct AccessibilitySelectionReader {
    typealias AttributeRead = (status: AXError, value: CFTypeRef?)
    private static let maxShortSelectionLength = 40
    private static let contextRadius = 120

    struct Selection {
        let text: String
        let range: CFRange?
        var markerRange: CFTypeRef? = nil
        var selectionContext: String? = nil
    }

    enum ReadResult {
        case selected(Selection)
        case empty
        case unavailable
    }

    let attribute: (CFString) -> AttributeRead
    let parameterizedAttribute: (CFString, CFTypeRef) -> AttributeRead

    func read(targetApp: String? = nil, role: String? = nil) -> ReadResult {
        let rangeRead = attribute(kAXSelectedTextRangeAttribute as CFString)
        guard ReadEligibility.isNonErrorStatus(rangeRead.status) else { return .unavailable }
        var rawRange = CFRange()
        var range: CFRange?
        if let value = rangeRead.value, rangeRead.status == .success,
           CFGetTypeID(value) == AXValueGetTypeID(),
           AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &rawRange),
           rawRange.length > 0 {
            range = rawRange
        }

        let textRead = attribute(kAXSelectedTextAttribute as CFString)
        guard ReadEligibility.isNonErrorStatus(textRead.status) else { return .unavailable }
        if textRead.status == .success, let text = textRead.value as? String, !text.isEmpty {
            return .selected(Selection(
                text: text,
                range: range,
                selectionContext: readSelectionContext(for: text, range: range)
            ))
        }

        if let range {
            let textReadForRange = readString(in: range)
            guard ReadEligibility.isNonErrorStatus(textReadForRange.status) else { return .unavailable }
            if textReadForRange.status == .success, let text = textReadForRange.value as? String, !text.isEmpty {
                return .selected(Selection(
                    text: text,
                    range: range,
                    selectionContext: readSelectionContext(for: text, range: range)
                ))
            }
        }

        guard role == "AXWebArea" else { return .empty }
        let markerRead = attribute("AXSelectedTextMarkerRange" as CFString)
        guard ReadEligibility.isNonErrorStatus(markerRead.status) else { return .unavailable }
        guard markerRead.status == .success, let marker = markerRead.value else { return .empty }
        let markerTextRead = parameterizedAttribute("AXStringForTextMarkerRange" as CFString, marker)
        guard ReadEligibility.isNonErrorStatus(markerTextRead.status) else { return .unavailable }
        guard markerTextRead.status == .success, let text = markerTextRead.value as? String, !text.isEmpty else {
            return .empty
        }
        return .selected(Selection(text: text, range: nil, markerRange: marker))
    }

    private func readSelectionContext(for text: String, range: CFRange?) -> String? {
        guard let range, range.location != kCFNotFound, range.location >= 0, range.length > 0 else {
            return nil
        }
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              normalized.count <= Self.maxShortSelectionLength,
              !normalized.contains("\n"),
              !normalized.contains("\r") else {
            return nil
        }
        let start = max(0, range.location - Self.contextRadius)
        let selectionEnd = range.location + range.length
        let length = (selectionEnd - start) + Self.contextRadius
        let contextRead = readString(in: CFRange(location: start, length: length))
        let rawContext: String
        if contextRead.status == .success, let value = contextRead.value as? String {
            rawContext = value
        } else if contextRead.status == .noValue,
                  let clampedValue = queryClampedContextString(start: start, range: range, requestedLength: length) {
            rawContext = clampedValue
        } else {
            return nil
        }
        let lineClamped = Self.clampToSelectionLine(rawContext, selectionOffset: range.location - start, selectionLength: range.length, normalizedSelection: normalized)
        guard let lineClamped else { return nil }
        let trimmedContext = lineClamped.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmedContext.isEmpty && trimmedContext != normalized ? trimmedContext : nil
    }

    private static func clampToSelectionLine(
        _ rawContext: String,
        selectionOffset: Int,
        selectionLength: Int,
        normalizedSelection: String
    ) -> String? {
        let ns = rawContext as NSString
        guard ns.length > 0 else { return nil }
        let relStart: Int
        let relEnd: Int
        if selectionOffset >= 0, selectionOffset + selectionLength <= ns.length {
            relStart = selectionOffset
            relEnd = selectionOffset + selectionLength
        } else {
            let found = ns.range(of: normalizedSelection)
            guard found.location != NSNotFound else {
                return rawContext.contains("\n") || rawContext.contains("\r") ? nil : rawContext
            }
            relStart = found.location
            relEnd = found.location + found.length
        }

        var lineStart = relStart
        while lineStart > 0 {
            let unit = ns.character(at: lineStart - 1)
            if unit == 0x0A || unit == 0x0D { break }
            lineStart -= 1
        }
        var lineEnd = relEnd
        while lineEnd < ns.length {
            let unit = ns.character(at: lineEnd)
            if unit == 0x0A || unit == 0x0D { break }
            lineEnd += 1
        }
        return ns.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart))
    }

    private func queryClampedContextString(start: Int, range: CFRange, requestedLength: Int) -> String? {
        let countRead = attribute(kAXNumberOfCharactersAttribute as CFString)
        guard ReadEligibility.isNonErrorStatus(countRead.status) else { return nil }
        let selectionEnd = range.location + range.length
        let clampedEnd: Int
        if countRead.status == .success,
           let totalCount = (countRead.value as? NSNumber)?.intValue,
           totalCount >= selectionEnd,
           totalCount < start + requestedLength {
            clampedEnd = totalCount
        } else if start < range.location {
            clampedEnd = selectionEnd
        } else {
            return nil
        }
        let clampedLength = clampedEnd - start
        guard clampedLength > range.length else { return nil }
        let read = readString(in: CFRange(location: start, length: clampedLength))
        return read.status == .success ? read.value as? String : nil
    }

    private func readString(in range: CFRange) -> AttributeRead {
        var queriedRange = range
        guard let query = AXValueCreate(.cfRange, &queriedRange) else { return (.failure, nil) }
        return parameterizedAttribute(kAXStringForRangeParameterizedAttribute as CFString, query)
    }
}

struct ProcessIdentity: Equatable, Hashable, Sendable {
    let pid: pid_t
    let startedAt: TimeInterval

    nonisolated static func resolve(pid: pid_t, launchDate: Date? = nil) -> ProcessIdentity? {
        if let launchDate {
            return ProcessIdentity(pid: pid, startedAt: launchDate.timeIntervalSince1970)
        }
        guard pid > 0, let startedAt = kernelStartTime(pid: pid) else { return nil }
        return ProcessIdentity(pid: pid, startedAt: startedAt)
    }

    nonisolated static func kernelStartTime(pid: pid_t) -> TimeInterval? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        let status = mib.withUnsafeMutableBufferPointer { ptr in
            sysctl(ptr.baseAddress, UInt32(ptr.count), &info, &size, nil, 0)
        }
        guard status == 0, size > 0 else { return nil }
        let tv = info.kp_proc.p_starttime
        guard tv.tv_sec > 0 || tv.tv_usec > 0 else { return nil }
        return TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000.0
    }
}

struct AccessibilityTreeGate {
    private var opened: Set<ProcessIdentity> = []

    mutating func markOpened(_ identity: ProcessIdentity) {
        opened.insert(identity)
    }

    func contains(_ identity: ProcessIdentity) -> Bool {
        opened.contains(identity)
    }
}
