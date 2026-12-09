import ApplicationServices
import XCTest
@testable import Glance

@MainActor
final class AccessibilitySelectionReaderTests: XCTestCase {
    @MainActor
    private final class Fixture {
        var directStatus = AXError.noValue
        var directText: String?
        var rangeStatus = AXError.success
        var range = CFRange(location: 0, length: 0)
        var rangeStringStatus = AXError.noValue
        var rangeText: String?
        var contextStringStatus: AXError?
        var contextText: String?
        var documentText: String?
        var numberOfCharactersStatus = AXError.attributeUnsupported
        var numberOfCharacters: Int?
        var queriedRanges: [CFRange] = []
        var markerStatus = AXError.success
        var markerStringStatus = AXError.success
        var markerText: String? = "selected through markers"
        let marker: CFTypeRef = Data([1, 2, 3]) as CFData
        var hasMarker = true
        var calls: [String] = []

        func reader() -> AccessibilitySelectionReader {
            AccessibilitySelectionReader(
                attribute: { name in
                    let name = name as String
                    self.calls.append(name)
                    switch name {
                    case kAXSelectedTextAttribute: return (self.directStatus, self.directText.map { $0 as CFString })
                    case kAXSelectedTextRangeAttribute:
                        var range = self.range
                        return (self.rangeStatus, AXValueCreate(.cfRange, &range))
                    case kAXNumberOfCharactersAttribute:
                        return (self.numberOfCharactersStatus, self.numberOfCharacters.map { $0 as CFNumber })
                    case "AXSelectedTextMarkerRange":
                        return (self.markerStatus, self.markerStatus == .success && self.hasMarker ? self.marker : nil)
                    default: XCTFail("Unexpected attribute: \(name)"); return (.attributeUnsupported, nil)
                    }
                },
                parameterizedAttribute: { name, parameter in
                    let name = name as String
                    self.calls.append(name)
                    switch name {
                    case kAXStringForRangeParameterizedAttribute:
                        XCTAssertEqual(CFGetTypeID(parameter), AXValueGetTypeID())
                        var queried = CFRange()
                        XCTAssertTrue(AXValueGetValue(unsafeDowncast(parameter, to: AXValue.self), .cfRange, &queried))
                        self.queriedRanges.append(queried)
                        if let documentText = self.documentText {
                            let utf16 = Array(documentText.utf16)
                            guard queried.location >= 0, queried.length >= 0,
                                  queried.location + queried.length <= utf16.count else {
                                return (.noValue, nil)
                            }
                            let slice = Array(utf16[queried.location..<(queried.location + queried.length)])
                            return (.success, String(utf16CodeUnits: slice, count: slice.count) as CFString)
                        }
                        if queried.location == self.range.location && queried.length == self.range.length {
                            return (self.rangeStringStatus, self.rangeText.map { $0 as CFString })
                        }
                        let status = self.contextStringStatus ?? self.rangeStringStatus
                        let text = self.contextText ?? self.rangeText
                        return (status, text.map { $0 as CFString })
                    case "AXStringForTextMarkerRange":
                        XCTAssertTrue(CFEqual(parameter, self.marker))
                        return (self.markerStringStatus, self.markerText.map { $0 as CFString })
                    default: XCTFail("Unexpected parameterized attribute: \(name)"); return (.parameterizedAttributeUnsupported, nil)
                    }
                }
            )
        }
    }

    private func selected(from result: AccessibilitySelectionReader.ReadResult) -> AccessibilitySelectionReader.Selection? {
        if case .selected(let selection) = result { return selection }
        return nil
    }

    func testZeroStandardRangeCanRecoverViaTextMarkers() {
        let fixture = Fixture()
        let selection = selected(from: fixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea"))
        XCTAssertEqual(selection?.text, fixture.markerText)
        XCTAssertNil(selection?.range, "marker 的跨节点范围不能当作普通整数范围")
        XCTAssertEqual(fixture.calls, [
            kAXSelectedTextRangeAttribute, kAXSelectedTextAttribute,
            "AXSelectedTextMarkerRange", "AXStringForTextMarkerRange",
        ])
    }

    func testDirectSuccessDoesNotQueryMarkers() {
        let fixture = Fixture()
        fixture.directStatus = .success
        fixture.directText = "direct text"
        XCTAssertEqual(
            selected(from: fixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea"))?.text,
            fixture.directText
        )
        XCTAssertFalse(fixture.calls.contains("AXSelectedTextMarkerRange"))
    }

    func testStandardRangeSuccessDoesNotQueryMarkers() {
        let fixture = Fixture()
        fixture.range = CFRange(location: 10, length: 5)
        fixture.rangeStringStatus = .success
        fixture.rangeText = "range"
        let selection = selected(from: fixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea"))
        XCTAssertEqual(selection?.text, "range")
        XCTAssertEqual(selection?.range?.location, 10)
        XCTAssertFalse(fixture.calls.contains("AXSelectedTextMarkerRange"))
    }

    func testRangeStringFailureCanRecoverWithoutReusingIntegerRange() {
        let fixture = Fixture()
        fixture.range = CFRange(location: 10, length: 5)
        let selection = selected(from: fixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea"))
        XCTAssertEqual(selection?.text, fixture.markerText)
        XCTAssertNil(selection?.range)
    }

    func testUnsupportedOrMissingMarkersDoNotQueryMarkerText() {
        for status: AXError in [.noValue, .attributeUnsupported] {
            let fixture = Fixture()
            fixture.markerStatus = status
            guard case .empty = fixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea") else {
                return XCTFail("Expected .empty")
            }
            XCTAssertFalse(fixture.calls.contains("AXStringForTextMarkerRange"))
        }
    }

    func testEmptyOrFailedMarkerTextReturnsEmptyOrUnavailable() {
        let emptyFixture = Fixture()
        emptyFixture.markerStringStatus = .success
        emptyFixture.markerText = ""
        guard case .empty = emptyFixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea") else {
            return XCTFail("Expected .empty")
        }

        let failedFixture = Fixture()
        failedFixture.markerStringStatus = .cannotComplete
        failedFixture.markerText = ""
        guard case .unavailable = failedFixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea") else {
            return XCTFail("Expected .unavailable")
        }
    }

    func testNonWebAreaControlsSkipMarkerRangeWhileAnyWebAreaUsesIt() {
        for (app, role) in [("com.apple.Notes", "AXTextArea"), ("com.apple.Safari", "AXTextField"), ("com.google.Chrome", "AXTextField")] {
            let fixture = Fixture()
            guard case .empty = fixture.reader().read(targetApp: app, role: role) else {
                return XCTFail("Expected .empty")
            }
            XCTAssertFalse(fixture.calls.contains("AXSelectedTextMarkerRange"))
        }

        for app in ["com.apple.Safari", "company.thebrowser.Browser", "com.microsoft.VSCode"] {
            let fixture = Fixture()
            let selection = selected(from: fixture.reader().read(targetApp: app, role: "AXWebArea"))
            XCTAssertEqual(selection?.text, fixture.markerText, "\(app) 的 AXWebArea 应支持 TextMarkerRange 取词")
            XCTAssertTrue(fixture.calls.contains("AXSelectedTextMarkerRange"))
        }
    }

    func testUnresponsiveAppDoesNotAccumulateMarkerCalls() {
        let fixture = Fixture()
        fixture.directStatus = .cannotComplete
        guard case .unavailable = fixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea") else {
            return XCTFail("Expected .unavailable")
        }
        XCTAssertFalse(fixture.calls.contains("AXSelectedTextMarkerRange"))
    }

    func testMissingMarkerAfterSuccessfulReadDoesNotReusePreviousSelection() {
        let fixture = Fixture()
        XCTAssertNotNil(selected(from: fixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea")))
        fixture.calls = []
        fixture.hasMarker = false
        guard case .empty = fixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea") else {
            return XCTFail("Expected .empty")
        }
        XCTAssertFalse(fixture.calls.contains("AXStringForTextMarkerRange"))
    }

    func testTimedOutRangeStringDoesNotAttemptMarkers() {
        let fixture = Fixture()
        fixture.range = CFRange(location: 10, length: 5)
        fixture.rangeStringStatus = .cannotComplete
        guard case .unavailable = fixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea") else {
            return XCTFail("Expected .unavailable")
        }
        XCTAssertFalse(fixture.calls.contains("AXSelectedTextMarkerRange"))
    }

    func testShortSelectionWithValidCFRangeCapturesSurroundingContextInSamePass() {
        let fixture = Fixture()
        fixture.directStatus = .success
        fixture.directText = "bank"
        fixture.range = CFRange(location: 10, length: 4)
        fixture.contextStringStatus = .success
        fixture.contextText = "The river bank was overflowing after the storm."

        let selection = selected(from: fixture.reader().read(targetApp: "com.apple.Safari", role: "AXStaticText"))
        XCTAssertEqual(selection?.text, "bank")
        XCTAssertEqual(selection?.range?.location, 10)
        XCTAssertEqual(selection?.range?.length, 4)
        XCTAssertEqual(selection?.selectionContext, "The river bank was overflowing after the storm.")
        XCTAssertEqual(fixture.queriedRanges.count, 1)
        XCTAssertEqual(fixture.queriedRanges.first?.location, 0)
        XCTAssertGreaterThan(fixture.queriedRanges.first?.length ?? 0, 4)
    }

    func testSelectionNearEndOfDocumentClampsExpandedRangeWhenAppKitRejectsOutOfBoundsQuery() {
        let fullSentence = "We went to the river bank."
        let fixtureWithCount = Fixture()
        fixtureWithCount.directStatus = .success
        fixtureWithCount.directText = "bank"
        fixtureWithCount.range = CFRange(location: 21, length: 4)
        fixtureWithCount.documentText = fullSentence
        fixtureWithCount.numberOfCharactersStatus = .success
        fixtureWithCount.numberOfCharacters = fullSentence.utf16.count

        let selectionWithCount = selected(from: fixtureWithCount.reader().read(targetApp: "com.apple.TextEdit", role: "AXTextArea"))
        XCTAssertEqual(selectionWithCount?.text, "bank")
        XCTAssertEqual(selectionWithCount?.selectionContext, "We went to the river bank.")

        let fixtureWithoutCount = Fixture()
        fixtureWithoutCount.directStatus = .success
        fixtureWithoutCount.directText = "bank"
        fixtureWithoutCount.range = CFRange(location: 21, length: 4)
        fixtureWithoutCount.documentText = fullSentence
        fixtureWithoutCount.numberOfCharactersStatus = .attributeUnsupported

        let selectionWithoutCount = selected(from: fixtureWithoutCount.reader().read(targetApp: "com.apple.TextEdit", role: "AXTextArea"))
        XCTAssertEqual(selectionWithoutCount?.text, "bank")
        XCTAssertEqual(selectionWithoutCount?.selectionContext, "We went to the river bank")
    }

    func testLongOrMultilineSelectionOrMarkerOrFailedContextReadLeavesSelectionContextNilWithoutBlocking() {
        let longFixture = Fixture()
        longFixture.directStatus = .success
        longFixture.directText = String(repeating: "a", count: 45)
        longFixture.range = CFRange(location: 10, length: 45)
        longFixture.contextStringStatus = .success
        longFixture.contextText = "Should not be queried"
        let longSelection = selected(from: longFixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea"))
        XCTAssertEqual(longSelection?.text, longFixture.directText)
        XCTAssertNil(longSelection?.selectionContext)
        XCTAssertTrue(longFixture.queriedRanges.isEmpty)

        let multilineFixture = Fixture()
        multilineFixture.directStatus = .success
        multilineFixture.directText = "line one\nline two"
        multilineFixture.range = CFRange(location: 5, length: 17)
        multilineFixture.contextStringStatus = .success
        multilineFixture.contextText = "Should not be queried"
        let multilineSelection = selected(from: multilineFixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea"))
        XCTAssertEqual(multilineSelection?.text, "line one\nline two")
        XCTAssertNil(multilineSelection?.selectionContext)
        XCTAssertTrue(multilineFixture.queriedRanges.isEmpty)

        for status: AXError in [.parameterizedAttributeUnsupported, .noValue, .cannotComplete] {
            let failedContextFixture = Fixture()
            failedContextFixture.directStatus = .success
            failedContextFixture.directText = "yield"
            failedContextFixture.range = CFRange(location: 20, length: 5)
            failedContextFixture.contextStringStatus = status
            failedContextFixture.contextText = nil
            let selection = selected(from: failedContextFixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea"))
            XCTAssertEqual(selection?.text, "yield")
            XCTAssertNil(selection?.selectionContext)
        }

        let markerFixture = Fixture()
        markerFixture.markerText = "bank"
        let markerSelection = selected(from: markerFixture.reader().read(targetApp: "com.google.Chrome", role: "AXWebArea"))
        XCTAssertEqual(markerSelection?.text, "bank")
        XCTAssertNil(markerSelection?.selectionContext)
        XCTAssertTrue(markerFixture.queriedRanges.isEmpty)
    }

    func testCapturedSelectionToCapturedTextPreservesContextOnlyForAccessibilityMethod() throws {
        let rawSelection = CapturedSelection(
            text: " bank ",
            frame: CGRect(x: 1, y: 2, width: 30, height: 14),
            selectionContext: "The river bank was steep."
        )
        let axCaptured = try XCTUnwrap(CapturedText(normalizing: rawSelection, method: .accessibility))
        XCTAssertEqual(axCaptured.text, "bank")
        XCTAssertEqual(axCaptured.selectionContext, "The river bank was steep.")

        let forcedCaptured = try XCTUnwrap(CapturedText(normalizing: rawSelection, method: .forced))
        XCTAssertEqual(forcedCaptured.text, "bank")
        XCTAssertNil(forcedCaptured.selectionContext, "强制取词不得携带选区上下文")
    }

    func testSelectionContextClampsStrictlyToSelectionLineAndNeverLeaksAdjacentLines() {
        let document = "OPENAI_API_KEY=sk-top-secret\n# revoke token if leaked\nDATABASE_URL=postgres://user:pass@host"
        let nsDoc = document as NSString
        let targetRange = nsDoc.range(of: "revoke")
        let fixture = Fixture()
        fixture.directStatus = .success
        fixture.directText = "revoke"
        fixture.range = CFRange(location: targetRange.location, length: targetRange.length)
        fixture.documentText = document
        fixture.numberOfCharactersStatus = .success
        fixture.numberOfCharacters = nsDoc.length

        let selection = selected(from: fixture.reader().read(targetApp: "com.apple.TextEdit", role: "AXTextArea"))
        XCTAssertEqual(selection?.selectionContext, "# revoke token if leaked", "选区上下文必须严格限制在选中词所在同一行")
        XCTAssertFalse(selection?.selectionContext?.contains("OPENAI_API_KEY") ?? false)
        XCTAssertFalse(selection?.selectionContext?.contains("DATABASE_URL") ?? false)
    }

    func testPrivacyPolicyExcludesBuiltInPasswordManagersAndCustomBundleIDs() {
        XCTAssertTrue(CapturePrivacyPolicy.isExcluded(bundleID: "com.1password.1password", customExcluded: []))
        XCTAssertTrue(CapturePrivacyPolicy.isExcluded(bundleID: "COM.APPLE.PASSWORDS", customExcluded: []))
        XCTAssertTrue(CapturePrivacyPolicy.isExcluded(bundleID: "com.bitwarden.desktop", customExcluded: []))
        XCTAssertFalse(CapturePrivacyPolicy.isExcluded(bundleID: "com.apple.Safari", customExcluded: []))
        XCTAssertTrue(CapturePrivacyPolicy.isExcluded(bundleID: "com.example.Banking", customExcluded: ["  com.example.banking "]))
    }

    func testProcessIdentityResolvesStartTimeViaSysctlWhenLaunchDateIsNil() {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let resolved = ProcessIdentity.resolve(pid: selfPID, launchDate: nil)
        XCTAssertNotNil(resolved, "launchDate 为空时应通过 sysctl KERN_PROC_PID 解析进程启动时间")
        XCTAssertEqual(resolved?.pid, selfPID)
        XCTAssertNil(ProcessIdentity.resolve(pid: 0, launchDate: nil))
    }
}
