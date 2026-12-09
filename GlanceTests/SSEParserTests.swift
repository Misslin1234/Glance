import XCTest
@testable import Glance

final class SSEParserTests: XCTestCase {
    override func tearDown() {
        URLProtocolStub.reset()
        GatewayCompatibilityCache.shared.reset()
        super.tearDown()
    }

    private func parse(_ chunks: [String], finish: Bool = true) throws -> [SSEEvent] {
        var parser = SSEParser()
        var events: [SSEEvent] = []
        for chunk in chunks {
            events += try parser.append(contentsOf: chunk.utf8)
        }
        if finish {
            events += try parser.finish()
        }
        return events
    }

    func testSingleEventInOneChunk() throws {
        let events = try parse(["data: hello\n\n"])
        XCTAssertEqual(events, [SSEEvent(data: "hello")])
    }

    /// 分片包：整段流按字节切开，事件必须完整重组。
    func testEventReassembledWhenSplitByteByByte() throws {
        let raw = "event: message\ndata: {\"a\":1}\n\ndata: tail\n\n"
        let events = try parse(raw.utf8.map { String(UnicodeScalar($0)) })
        XCTAssertEqual(events, [
            SSEEvent(data: "{\"a\":1}"),
            SSEEvent(data: "tail"),
        ])
    }

    func testMultipleEventsInOneChunk() throws {
        let events = try parse(["data: one\n\ndata: two\n\n"])
        XCTAssertEqual(events, [
            SSEEvent(data: "one"),
            SSEEvent(data: "two"),
        ])
    }

    /// 多 data 行：按 SSE 规范以 \n 拼接成一个事件的载荷。
    func testMultipleDataLinesJoinedWithNewline() throws {
        let events = try parse(["data: first\ndata: second\n\n"])
        XCTAssertEqual(events, [SSEEvent(data: "first\nsecond")])
    }

    func testCRLFLineEndings() throws {
        let events = try parse(["event: e\r\ndata: v\r\n\r\n"])
        XCTAssertEqual(events, [SSEEvent(data: "v")])
    }

    func testBareCRLineEndings() throws {
        let events = try parse(["event: e\rdata: one\rdata: two\r\r"])
        XCTAssertEqual(events, [SSEEvent(data: "one\ntwo")])
    }

    func testColonWithoutSpaceAfterFieldIsAccepted() throws {
        let events = try parse(["data:nospace\n\n"])
        XCTAssertEqual(events, [SSEEvent(data: "nospace")])
    }

    func testCommentLinesIgnored() throws {
        let events = try parse([": keep-alive\ndata: x\n\n"])
        XCTAssertEqual(events, [SSEEvent(data: "x")])
    }

    func testUnknownFieldsIgnored() throws {
        let events = try parse(["id: 7\nretry: 100\ndata: x\n\n"])
        XCTAssertEqual(events, [SSEEvent(data: "x")])
    }

    func testBareBlankLineProducesNoEvent() throws {
        let events = try parse(["\n\n"])
        XCTAssertTrue(events.isEmpty)
    }

    /// 流结束但没有空行收尾：finish() 兜底派发最后一个事件。
    func testFinishFlushesTrailingEventWithoutBlankLine() throws {
        let events = try parse(["data: tail"])
        XCTAssertEqual(events, [SSEEvent(data: "tail")])
    }

    func testFinishWithoutPendingDataProducesNothing() throws {
        let events = try parse(["data: x\n\n"], finish: true)
        XCTAssertEqual(events.count, 1)
    }

    /// 单字节零数组分配路径（工单 #99）：逐字节 `appendByte` 与批量 `append(contentsOf:)` 在含注释、CRLF、多行 data 与末尾 `finish()` 的流上产出完全一致。
    func testAppendByteMatchesBatchAppendAcrossComplexStream() throws {
        let raw = ": keep-alive\r\nevent: delta\r\ndata: line1\r\ndata: line2\r\n\r\nid: 9\ndata: {\"ok\":true}\n\ndata: trailing"
        var byteParser = SSEParser()
        var singleByteEvents: [SSEEvent] = []
        for byte in raw.utf8 {
            if let event = try byteParser.appendByte(byte) {
                singleByteEvents.append(event)
            }
        }
        singleByteEvents += try byteParser.finish()

        XCTAssertEqual(singleByteEvents, [
            SSEEvent(data: "line1\nline2"),
            SSEEvent(data: "{\"ok\":true}"),
            SSEEvent(data: "trailing"),
        ])
        XCTAssertEqual(singleByteEvents, try parse([raw], finish: true))
    }

    func testExceedingBufferLimitThrowsProviderError() {
        var lineParser = SSEParser(maxBufferedBytes: 16)
        XCTAssertThrowsError(try lineParser.append(contentsOf: String(repeating: "a", count: 17).utf8)) { error in
            guard case .provider = (error as? LLMError)?.code else {
                return XCTFail("Expected provider error, got \(error)")
            }
        }

        var eventParser = SSEParser(maxBufferedBytes: 16)
        XCTAssertThrowsError(try eventParser.append(contentsOf: "data: 1234567890\ndata: 1234567890\n\n".utf8)) { error in
            guard case .provider = (error as? LLMError)?.code else {
                return XCTFail("Expected provider error, got \(error)")
            }
        }

        var finishOverflowParser = SSEParser(maxBufferedBytes: 16)
        XCTAssertNoThrow(try finishOverflowParser.append(contentsOf: "data: 1234567890\ndata: 1234567890".utf8))
        XCTAssertThrowsError(try finishOverflowParser.finish()) { error in
            guard case .provider = (error as? LLMError)?.code else {
                return XCTFail("Expected provider error on finish(), got \(error)")
            }
        }
    }

    func testRepeatedEmptyDataLinesCountTowardBufferLimit() {
        var parser = SSEParser(maxBufferedBytes: 8)
        let payload = String(repeating: "data:\n", count: 10)
        XCTAssertThrowsError(try parser.append(contentsOf: payload.utf8)) { error in
            guard case .provider = (error as? LLMError)?.code else {
                return XCTFail("连续空 data 行应计入缓冲上限并抛 provider 错误，实际：\(error)")
            }
        }
    }

    func testParseRetryAfterSecondsSupportsNumericAndHTTPDateAndRejectsInvalid() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(SSETransport.parseRetryAfterSeconds("12", now: now), 12)
        XCTAssertEqual(SSETransport.parseRetryAfterSeconds(" 2.3 ", now: now), 3)
        XCTAssertEqual(SSETransport.parseRetryAfterSeconds("99999", now: now), 3_600)
        XCTAssertNil(SSETransport.parseRetryAfterSeconds("0", now: now))
        XCTAssertNil(SSETransport.parseRetryAfterSeconds("-5", now: now))
        XCTAssertNil(SSETransport.parseRetryAfterSeconds("not-a-date", now: now))

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let futureHeader = formatter.string(from: now.addingTimeInterval(45))
        let pastHeader = formatter.string(from: now.addingTimeInterval(-10))
        XCTAssertEqual(SSETransport.parseRetryAfterSeconds(futureHeader, now: now), 45)
        XCTAssertNil(SSETransport.parseRetryAfterSeconds(pastHeader, now: now))
    }

    func testHTTP429SurfacesRetryAfterHint() async throws {
        URLProtocolStub.install(.init(
            status: 429,
            headers: ["Retry-After": "15"],
            chunks: [Data("{\"error\":{\"message\":\"too many requests\"}}".utf8)]
        ))
        var settings = LLMSettings()
        settings.baseURL = "https://unit.test/v1"
        settings.model = "gpt-test"
        settings.apiKey = "sk-test"
        let client = OpenAIStreamClient(session: URLProtocolStub.makeSession())

        do {
            for try await _ in try client.stream(system: "sys", user: "hi", settings: settings) {}
            XCTFail("HTTP 429 必须抛出限流错误")
        } catch let error as LLMError {
            XCTAssertTrue(error.localizedDescription.contains("请约 15 秒后重试"), "实际错误：\(error.localizedDescription)")
        }
    }

    func testHTTP200JSONAndHTMLContentTypesThrowClearProviderError() async throws {
        var settings = LLMSettings()
        settings.baseURL = "https://unit.test/v1"
        settings.model = "gpt-test"
        settings.apiKey = "sk-test"
        let client = OpenAIStreamClient(session: URLProtocolStub.makeSession())

        URLProtocolStub.install(.init(
            status: 200,
            headers: ["Content-Type": "application/json; charset=utf-8"],
            chunks: [Data("{\"error\":{\"message\":\"gateway auth rejected\"}}".utf8)]
        ))
        do {
            for try await _ in try client.stream(system: "sys", user: "hi", settings: settings) {}
            XCTFail("HTTP 200 application/json 应报错而不是误判空译文")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .provider("gateway auth rejected"))
        }

        URLProtocolStub.install(.init(
            status: 200,
            headers: ["Content-Type": "text/html; charset=utf-8"],
            chunks: [Data("<html><body>Login Required</body></html>".utf8)]
        ))
        do {
            for try await _ in try client.stream(system: "sys", user: "hi", settings: settings) {}
            XCTFail("HTTP 200 text/html 应报错")
        } catch let error as LLMError {
            guard case .provider(let message) = error.code else {
                return XCTFail("Expected provider error, got \(error)")
            }
            XCTAssertTrue(message.contains("text/html"))
        }
    }

    func testMidStreamFailureDoesNotInvokeFallbackOnCommitted() async throws {
        let committed = LockedFlag()
        let errorGate = URLProtocolStub.ResponseGate()
        let request = URLRequest(url: URL(string: "https://unit.test/v1/chat/completions")!)
        var attempts = 0
        URLProtocolStub.installHandler { _ in
            attempts += 1
            if attempts == 1 {
                return .init(status: 400, chunks: [Data("{\"error\":{\"message\":\"unsupported field\"}}".utf8)])
            }
            return .init(
                status: 200,
                chunks: [
                    Data("data: partial\n\n".utf8),
                    Data((": " + String(repeating: "x", count: 16_384) + "\n\n").utf8),
                ],
                error: URLError(.networkConnectionLost),
                errorGate: errorGate
            )
        }
        struct FlushOnFinishDecoder: SSEStreamDecoding {
            var buffered = ""
            let onBuffered: @Sendable () -> Void
            mutating func step(for event: SSEEvent) throws -> SSEEventStep {
                buffered += event.data
                onBuffered()
                return .ignore
            }
            mutating func finish() throws -> SSEEventStep {
                let text = buffered
                buffered = ""
                return text.isEmpty ? .ignore : .text(text)
            }
        }

        let stream = SSETransport.streamText(
            prepare: { () },
            makeRequest: { _ in request },
            makeDecoder: { FlushOnFinishDecoder(onBuffered: { errorGate.release() }) },
            session: URLProtocolStub.makeSession(),
            fallback: SSETransport.StreamFallback(
                makeRequest: { _ in request },
                isRetryableError: { _ in true },
                onCommitted: { committed.set() }
            )
        )

        var collected = ""
        do {
            for try await chunk in stream {
                if case .text(let delta) = chunk { collected += delta }
            }
            XCTFail("中断流必须抛出网络错误")
        } catch {
            XCTAssertEqual(collected, "partial", "中断时仍应冲刷解码器残余文本")
            XCTAssertFalse(committed.value, "中断失败的回退尝试不得写入网关兼容缓存")
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}
