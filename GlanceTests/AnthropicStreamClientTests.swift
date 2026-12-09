import AppKit
import os
import XCTest
@testable import Glance

/// Anthropic 兼容协议流式客户端：URLProtocol mock 覆盖分片包、多 data 行、终止符、错误响应。
final class AnthropicStreamClientTests: XCTestCase {
    override func tearDown() {
        URLProtocolStub.reset()
        GatewayCompatibilityCache.shared.reset()
        super.tearDown()
    }

    private func makeClient() -> AnthropicStreamClient {
        AnthropicStreamClient(session: URLProtocolStub.makeSession())
    }

    private func stream(apiKey: String = "sk-ant-test") throws -> LLMStream {
        var settings = LLMSettings()
        settings.baseURL = "https://unit.test"
        settings.model = "claude-sonnet-4-5"
        settings.apiKey = apiKey
        settings.anthropicMaxOutputTokens = 65_536
        return try makeClient().stream(system: "sys", user: "hello", settings: settings)
    }

    private func sse(_ string: String) -> Data { Data(string.utf8) }

    func testPrematureEOFReportsFailureAndPreservesPartialText() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"partial\"}}\n\n"),
        ]))
        var partial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
            XCTFail("没有 message_stop 的流不应成功")
        } catch let error as LLMError {
            XCTAssertTrue(error.localizedDescription.contains("不完整"))
        }
        XCTAssertEqual(partial, "partial")
    }

    /// 完整事件序列：控制事件忽略，text_delta 增量拼接。
    func testConcatenatesTextDeltasAndIgnoresControlEvents() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: message_start\ndata: {\"type\":\"message_start\",\"message\":{}}\n\n"),
            sse("event: ping\ndata: {\"type\":\"ping\"}\n\n"),
            sse("event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\"}}\n\n"),
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"你\"}}\n\n"),
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"好\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        let text = try await collectText(from: try stream())
        XCTAssertEqual(text, "你好")
    }

    /// 分片包：一条 content_block_delta 事件跨多个 chunk 下发。
    func testEventReassembledAcrossChunkedPackets() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"inde"),
            sse("x\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"你\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        let text = try await collectText(from: try stream())
        XCTAssertEqual(text, "你")
    }

    /// 多 data 行：载荷拆成两条 data 行，拼接后仍是合法 JSON（\n 是 JSON 空白）。
    func testPayloadSplitAcrossMultipleDataLines() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\ndata: \"delta\":{\"type\":\"text_delta\",\"text\":\"你\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        let text = try await collectText(from: try stream())
        XCTAssertEqual(text, "你")
    }

    /// 终止符：message_stop 缺少空行收尾，连接关闭后由 finish() 兜底派发并正常结束。
    func testMessageStopWithoutTrailingBlankLineFinishesStream() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"好\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}"),
        ]))
        let text = try await collectText(from: try stream())
        XCTAssertEqual(text, "好")
    }

    /// 错误响应：401 鉴权失败映射为可读信息，带服务端 message。
    func testAuthFailureMapsToReadableError() async throws {
        URLProtocolStub.install(.init(status: 401, chunks: [
            sse("{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"invalid x-api-key\"}}"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("401 应当抛错")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .http(status: 401, message: "invalid x-api-key"))
            let description = try XCTUnwrap(error.errorDescription)
            XCTAssertTrue(description.contains("鉴权失败"), "应包含可读的鉴权失败说明：\(description)")
        }
    }

    /// 流中错误事件（HTTP 200 但 event: error）：抛出服务端 message。
    func testMidStreamErrorEventThrowsReadableError() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("流中错误事件应当抛错")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .provider("Overloaded"))
        }
    }

    func testMissingAPIKeyFailsFastWithoutNetwork() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        do {
            _ = try await collectText(from: try stream(apiKey: ""))
            XCTFail("缺少 API Key 应当抛错")
        } catch {
            XCTAssertEqual((error as? LLMError)?.code, .missingAPIKey)
        }
        XCTAssertTrue(recorder.all.isEmpty)
    }

    /// 请求构造：端点拼接、x-api-key 与版本头、模型 / max_tokens / system。
    func testRequestConstruction() async throws {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        _ = try? await collectText(from: try stream())

        let request = try XCTUnwrap(recorder.all.first)
        XCTAssertEqual(request.url?.absoluteString, "https://unit.test/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-ant-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")

        let body = try XCTUnwrap(request.drainedBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "claude-sonnet-4-5")
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertGreaterThan(try XCTUnwrap(json["max_tokens"] as? Int), 0)
        XCTAssertEqual(json["system"] as? String, "sys")
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages.first?["role"] as? String, "user")
    }

    /// 已写全端点的 Base URL 直接沿用；官方风格 base（无 /v1 或带 /v1）都正确拼接且不重复 /v1。
    func testEndpointToleratesFullURLAndVariants() throws {
        XCTAssertEqual(
            try SSETransport.endpoint(baseURL: "https://unit.test/v1/messages", path: "/v1/messages").absoluteString,
            "https://unit.test/v1/messages"
        )
        XCTAssertEqual(
            try SSETransport.endpoint(baseURL: "https://unit.test", path: "/v1/messages").absoluteString,
            "https://unit.test/v1/messages"
        )
        XCTAssertEqual(
            try SSETransport.endpoint(baseURL: "https://unit.test/v1", path: "/v1/messages").absoluteString,
            "https://unit.test/v1/messages"
        )
        XCTAssertEqual(
            try SSETransport.endpoint(baseURL: "https://unit.test/v1/", path: "/v1/messages").absoluteString,
            "https://unit.test/v1/messages"
        )
        XCTAssertEqual(
            try AnthropicOutputCapacity.modelURL(baseURL: "https://unit.test/v1", model: "claude-sonnet-4-5").absoluteString,
            "https://unit.test/v1/models/claude-sonnet-4-5"
        )
    }

    /// 纯文本请求的 content 保持字符串（工单 #28 引入图文部件前的既有格式，逐字节兼容）。
    func testTextRequestKeepsStringContent() async throws {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200, chunks: [sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n")]))
        _ = try? await collectText(from: try stream())

        let body = try XCTUnwrap(recorder.all.first?.drainedBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["content"] as? String, "hello")
    }

    /// 截图请求组装（工单 #28 验收）：user content 变图文部件数组——
    /// image 部件（base64 source，按惯例图在前）+ text 部件。
    func testImageRequestConstruction() async throws {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200, chunks: [sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n")]))
        let image = makeTestImage()
        var settings = LLMSettings()
        settings.baseURL = "https://unit.test"
        settings.model = "claude-sonnet-4-5"
        settings.apiKey = "sk-ant-test"
        settings.anthropicMaxOutputTokens = 65_536
        _ = try? await collectText(from: try makeClient().stream(system: "sys", user: "hello", settings: settings, image: image))

        let body = try XCTUnwrap(recorder.all.first?.drainedBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages.first?["role"] as? String, "user")
        let parts = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        // 图在前、文在后
        XCTAssertEqual(parts.first?["type"] as? String, "image")
        let source = try XCTUnwrap(parts.first?["source"] as? [String: Any])
        XCTAssertEqual(source["type"] as? String, "base64")
        XCTAssertEqual(source["media_type"] as? String, "image/png")
        XCTAssertEqual(source["data"] as? String, image.base64Encoded, "data 字段是完整 base64 PNG")
        XCTAssertEqual(parts.last?["type"] as? String, "text")
        XCTAssertEqual(parts.last?["text"] as? String, "hello")
    }

    // MARK: - 工单 #88：未完成原因、结构化思考与兼容兜底

    func testMaxTokensAndContextWindowExceededPreservePartialTextEvenWhenMessageStopFollows() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"半截译文\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"max_tokens\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        var partial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
            XCTFail("stop_reason=max_tokens 即使收到 message_stop 也不得算成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .truncated(.maxTokens))
            XCTAssertTrue(error.localizedDescription.contains("输出长度上限"))
        }
        XCTAssertEqual(partial, "半截译文")

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"半截上下文\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"model_context_window_exceeded\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        var contextPartial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { contextPartial += delta } }
            XCTFail("stop_reason=model_context_window_exceeded 不得算成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .truncated(.contextWindowExceeded))
            XCTAssertTrue(error.localizedDescription.contains("上下文窗口"))
        }
        XCTAssertEqual(contextPartial, "半截上下文")
    }

    func testRefusalStopReasonPreservesPartialTextEvenWhenMessageStopFollows() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"前半\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"refusal\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        var partial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
            XCTFail("stop_reason=refusal 不得算成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .refused(nil))
            XCTAssertTrue(error.localizedDescription.contains("拒绝"))
        }
        XCTAssertEqual(partial, "前半")
    }

    func testStructuredThinkingAndRedactedThinkingWithoutTextReportThinkingOnly() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\"}}\n\n"),
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"先理解原文语气\"}}\n\n"),
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"signature_delta\",\"signature\":\"sig-123\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        var partial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
            XCTFail("仅返回 thinking 块不应算成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .thinkingOnly)
            XCTAssertEqual(error.localizedDescription, "只返回思考内容，未产生译文")
        }
        XCTAssertEqual(partial, "")

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"redacted_thinking\",\"data\":\"enc\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("仅返回 redacted_thinking 块不应算成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .thinkingOnly)
        }
    }

    func testStructuredThinkingFollowedByTextExcludesThinkingFromTranslation() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\"}}\n\n"),
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"这段思考不能进译文\"}}\n\n"),
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"signature_delta\",\"signature\":\"sig-abc\"}}\n\n"),
            sse("event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n"),
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"这是正式译文\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        let result = try await collectStream(from: try stream())
        XCTAssertEqual(result.text, "这是正式译文")
        XCTAssertGreaterThanOrEqual(result.thinkingCount, 2, "解码到 Anthropic thinking 块与增量时应向当前流式执行任务发出思考活动通知")
    }

    func testTruncationAndRefusalTakePriorityOverThinkingOnly() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"思考耗尽预算\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"max_tokens\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("思考耗尽 max_tokens 应优先报截断")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .truncated(.maxTokens))
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"安全审查\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"refusal\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("思考后拒绝应优先报拒绝")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .refused(nil))
        }
    }

    func testToolUseAndPauseTurnReportUnsupportedStopReason() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_1\",\"name\":\"search\"}}\n\n"),
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"q\\\":\\\"hi\\\"}\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("tool_use 不应算成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .unsupportedStopReason("tool_use"))
            XCTAssertTrue(error.localizedDescription.contains("未产生完整译文"))
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"半句\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"pause_turn\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        var partial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
            XCTFail("pause_turn 不应算成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .unsupportedStopReason("pause_turn"))
        }
        XCTAssertEqual(partial, "半句")
    }

    func testOrdinaryEmptyAndUnknownStopReasonCompatibility() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: message_start\ndata: {\"type\":\"message_start\",\"message\":{}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("普通空返回应报 emptyTranslation，不猜测为拒绝或仅思考")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .emptyTranslation)
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"兼容结果\"}}\n\n"),
            sse("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"custom_vendor_end\"}}\n\n"),
            sse("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]))
        let text = try await collectText(from: try stream())
        XCTAssertEqual(text, "兼容结果")
    }
}

extension AnthropicStreamClientTests {
    private var completedReply: URLProtocolStub.Stub {
        .init(status: 200, chunks: [Data("data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"完整回答\"}}\n\ndata: {\"type\":\"message_stop\"}\n\n".utf8)])
    }

    private func automaticSettings() -> LLMSettings {
        LLMSettings(apiProtocol: .anthropic, baseURL: "https://unit.test/gateway/v1/messages", model: "model-a", apiKey: "key-a")
    }

    @MainActor
    func testColdAndExpiredCapacityNeverBlocksPostAndDeduplicatesBackgroundRefresh() async throws {
        let clock = OSAllocatedUnfairLock<ContinuousClock.Instant>(initialState: .now)
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        let coldGate = URLProtocolStub.ResponseGate()
        defer { coldGate.release() }
        let refreshGate = URLProtocolStub.ResponseGate()
        defer { refreshGate.release() }
        let getCounter = LockedCounter()
        let reply = completedReply
        URLProtocolStub.installHandler { request in
            if request.httpMethod == "GET" {
                let count = getCounter.value
                getCounter.increment()
                if count == 0 {
                    return .init(status: 200, chunks: [Data(#"{"id":"model-a","max_tokens":131072}"#.utf8)], responseGate: coldGate)
                }
                return .init(status: 200, chunks: [Data(#"{"id":"model-a","max_tokens":262144}"#.utf8)], responseGate: refreshGate)
            }
            return reply
        }
        let network = URLProtocolStub.makeSession()
        defer { network.invalidateAndCancel() }
        let capacity = AnthropicOutputCapacity(now: { clock.withLock { $0 } })
        let client = AnthropicStreamClient(session: network, outputCapacity: capacity)
        let settings = automaticSettings()

        let firstOutput = try await collectText(from: try client.stream(system: "sys", user: "首次", settings: settings))
        let secondOutput = try await collectText(from: try client.stream(system: "sys", user: "二次", settings: settings))
        XCTAssertEqual(firstOutput, "完整回答")
        XCTAssertEqual(secondOutput, "完整回答")
        await waitUntil { coldGate.pendingCount == 1 }

        let coldPosts = recorder.all.filter { $0.httpMethod == "POST" }
        let coldGets = recorder.all.filter { $0.httpMethod == "GET" }
        XCTAssertEqual(coldPosts.count, 2, "冷启动 POST 不得等待 GET /v1/models 返回")
        XCTAssertEqual(coldGets.count, 1, "并发冷启动仅触发一次去重后台刷新")
        XCTAssertEqual(coldGets.first?.url?.absoluteString, "https://unit.test/gateway/v1/models/model-a")
        XCTAssertEqual(coldGets.first?.value(forHTTPHeaderField: "x-api-key"), "key-a")
        XCTAssertEqual(coldGets.first?.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertNil(coldGets.first?.drainedBody, "模型查询不携带用户原文")
        for post in coldPosts {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(post.drainedBody)) as? [String: Any])
            XCTAssertEqual(json["max_tokens"] as? Int, AnthropicOutputCapacity.fallbackMaxOutputTokens)
        }

        coldGate.release()
        let deadline1 = Date().addingTimeInterval(5)
        while Date() < deadline1 {
            if (try? await capacity.resolveImmediately(settings: settings, session: network)) == 131_072 {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let warmTokens = try await capacity.resolveImmediately(settings: settings, session: network)
        XCTAssertEqual(warmTokens, 131_072)

        _ = try await collectText(from: try client.stream(system: "sys", user: "热缓存", settings: settings))
        _ = try await collectText(from: try client.stream(system: "sys", user: "image", settings: settings, image: makeTestImage()))
        let history = [ChatMessage(role: .user, content: "原文"), ChatMessage(role: .assistant, content: "答"), ChatMessage(role: .user, content: "继续问")]
        _ = try await collectText(from: try client.stream(system: "sys", messages: history, settings: settings))
        let warmPosts = Array(recorder.all.filter { $0.httpMethod == "POST" }.suffix(3))
        XCTAssertEqual(recorder.all.filter { $0.httpMethod == "GET" }.count, 1, "未过期缓存不重复查询")
        for post in warmPosts {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(post.drainedBody)) as? [String: Any])
            XCTAssertEqual(json["max_tokens"] as? Int, 131_072)
        }

        clock.withLock { $0 += .seconds(301) }
        _ = try await collectText(from: try client.stream(system: "sys", user: "过期复用旧值", settings: settings))
        await waitUntil { refreshGate.pendingCount == 1 }
        let stalePost = try XCTUnwrap(recorder.all.last { $0.httpMethod == "POST" })
        let staleJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(stalePost.drainedBody)) as? [String: Any])
        XCTAssertEqual(staleJSON["max_tokens"] as? Int, 131_072, "缓存过期立即返回旧值而不回退 4096")

        refreshGate.release()
        let deadline2 = Date().addingTimeInterval(5)
        while Date() < deadline2 {
            if (try? await capacity.resolveImmediately(settings: settings, session: network)) == 262_144 {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let refreshedTokens = try await capacity.resolveImmediately(settings: settings, session: network)
        XCTAssertEqual(refreshedTokens, 262_144)
        _ = try await collectText(from: try client.stream(system: "sys", user: "刷新后", settings: settings))
        let refreshedPost = try XCTUnwrap(recorder.all.last { $0.httpMethod == "POST" })
        let refreshedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(refreshedPost.drainedBody)) as? [String: Any])
        XCTAssertEqual(refreshedJSON["max_tokens"] as? Int, 262_144)
    }

    func testCapacityCacheSeparatesCredentialsModelsAndEndpointsAndHonorsConfiguration() async throws {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200, chunks: [Data("{\"max_tokens\":65536}".utf8)]))
        let resolver = AnthropicOutputCapacity()
        let network = URLProtocolStub.makeSession()
        defer { network.invalidateAndCancel() }
        var settings = automaticSettings()
        _ = try await resolver.resolveImmediately(settings: settings, session: network)
        await resolver.awaitPendingRefreshes()
        let first = try await resolver.resolveImmediately(settings: settings, session: network)
        let cached = try await resolver.resolveImmediately(settings: settings, session: network)
        XCTAssertEqual(first, 65_536)
        XCTAssertEqual(cached, first)
        XCTAssertEqual(recorder.all.count, 1)
        settings.apiKey = "key-b"
        _ = try await resolver.resolveImmediately(settings: settings, session: network)
        await resolver.awaitPendingRefreshes()
        settings.model = "model-b"
        _ = try await resolver.resolveImmediately(settings: settings, session: network)
        await resolver.awaitPendingRefreshes()
        settings.baseURL = "https://unit.test/another"
        _ = try await resolver.resolveImmediately(settings: settings, session: network)
        await resolver.awaitPendingRefreshes()
        XCTAssertEqual(recorder.all.count, 4)
        settings.anthropicMaxOutputTokens = 262_144
        let configured = try await resolver.resolveImmediately(settings: settings, session: network)
        XCTAssertEqual(configured, 262_144)
        XCTAssertEqual(recorder.all.count, 4, "显式服务容量直接生效，无需额外模型查询")
    }

    @MainActor
    func testUnsupportedDiscoveryDoesNotBlockPostCachesFallbackAndExplicitConfigurationOverrides() async throws {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        let network = URLProtocolStub.makeSession()
        defer { network.invalidateAndCancel() }
        let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let capacity = AnthropicOutputCapacity(now: { clock.withLock { $0 } })
        let client = AnthropicStreamClient(session: network, outputCapacity: capacity)
        var settings = automaticSettings()
        let reply = completedReply
        URLProtocolStub.installHandler { request in
            request.httpMethod == "GET" ? .init(status: 404) : reply
        }

        let output = try await collectText(from: try client.stream(system: "sys", user: "原文", settings: settings))
        XCTAssertEqual(output, "完整回答", "不支持 /v1/models 的兼容网关不阻塞翻译 POST")
        await capacity.awaitPendingRefreshes()
        let firstPost = try XCTUnwrap(recorder.all.first { $0.httpMethod == "POST" })
        let firstJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(firstPost.drainedBody)) as? [String: Any])
        XCTAssertEqual(firstJSON["max_tokens"] as? Int, AnthropicOutputCapacity.fallbackMaxOutputTokens)
        XCTAssertEqual(recorder.all.filter { $0.httpMethod == "GET" }.count, 1)

        _ = try await collectText(from: try client.stream(system: "sys", user: "二次", settings: settings))
        _ = try await collectText(from: try client.stream(system: "sys", user: "三次", settings: settings))
        await capacity.awaitPendingRefreshes()
        XCTAssertEqual(
            recorder.all.filter { $0.httpMethod == "GET" }.count,
            1,
            "404 后在 TTL 内缓存 4096，后续翻译不得重复请求 GET /v1/models"
        )

        clock.withLock { $0 += .seconds(301) }
        _ = try await collectText(from: try client.stream(system: "sys", user: "过期后重探", settings: settings))
        await capacity.awaitPendingRefreshes()
        XCTAssertEqual(recorder.all.filter { $0.httpMethod == "GET" }.count, 2)

        settings.anthropicMaxOutputTokens = 65_536
        _ = try await collectText(from: try client.stream(system: "sys", user: "原文", settings: settings))
        let configuredPost = try XCTUnwrap(recorder.all.last { $0.httpMethod == "POST" })
        let configuredJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(configuredPost.drainedBody)) as? [String: Any])
        XCTAssertEqual(configuredJSON["max_tokens"] as? Int, 65_536)

        for status in [400, 403, 405, 501] {
            URLProtocolStub.reset()
            let statusRecorder = RequestRecorder()
            URLProtocolStub.observeRequests { statusRecorder.append($0) }
            URLProtocolStub.installHandler { request in
                request.httpMethod == "GET" ? .init(status: status) : reply
            }
            let perStatusCapacity = AnthropicOutputCapacity()
            let perStatusClient = AnthropicStreamClient(session: network, outputCapacity: perStatusCapacity)
            let auto = automaticSettings()
            _ = try await collectText(from: try perStatusClient.stream(system: "sys", user: "一", settings: auto))
            await perStatusCapacity.awaitPendingRefreshes()
            _ = try await collectText(from: try perStatusClient.stream(system: "sys", user: "二", settings: auto))
            await perStatusCapacity.awaitPendingRefreshes()
            XCTAssertEqual(statusRecorder.all.filter { $0.httpMethod == "GET" }.count, 1, "HTTP \(status) 不应反复刷 GET /v1/models")
        }
    }

    func testInvalidModelCapacitiesDoNotPoisonCacheAndInvalidConfiguredValuesFailSynchronously() async throws {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        let network = URLProtocolStub.makeSession()
        defer { network.invalidateAndCancel() }
        let settings = automaticSettings()
        for body in ["{}", "{\"max_tokens\":0}", "{\"max_tokens\":-1}", "{\"max_tokens\":true}", "{\"max_tokens\":1.5}", "{\"max_tokens\":999999999999999999999999}"] {
            URLProtocolStub.install(.init(status: 200, chunks: [Data(body.utf8)]))
            let resolver = AnthropicOutputCapacity()
            let initial = try await resolver.resolveImmediately(settings: settings, session: network)
            XCTAssertEqual(initial, AnthropicOutputCapacity.fallbackMaxOutputTokens)
            await resolver.awaitPendingRefreshes()
            URLProtocolStub.install(.init(status: 200, chunks: [Data(#"{"max_tokens":131072}"#.utf8)]))
            _ = try await resolver.resolveImmediately(settings: settings, session: network)
            await resolver.awaitPendingRefreshes()
            let recovered = try await resolver.resolveImmediately(settings: settings, session: network)
            XCTAssertEqual(recovered, 131_072, "无效容量不应污染缓存：\(body)")
        }
        let count = recorder.all.count
        for invalid in [0, -1] {
            var bad = automaticSettings()
            bad.anthropicMaxOutputTokens = invalid
            do {
                _ = try await AnthropicOutputCapacity().resolveImmediately(settings: bad, session: network)
                XCTFail("不接受非正配置")
            } catch let error as LLMError {
                XCTAssertEqual(error.code, .invalidOutputCapacity)
            }
        }
        var badURL = automaticSettings()
        badURL.baseURL = "not a url"
        do {
            _ = try await AnthropicOutputCapacity().resolveImmediately(settings: badURL, session: network)
            XCTFail("非法 Base URL 须同步抛错")
        } catch let error as LLMError {
            if case .invalidBaseURL = error.code {} else {
                XCTFail("应为 invalidBaseURL，实际 \(error)")
            }
        }
        XCTAssertEqual(recorder.all.count, count)
    }

    func testModelURLPreservesGatewayPrefixAndEncodesModelAsOnePathSegment() throws {
        XCTAssertEqual(
            try AnthropicOutputCapacity.modelURL(baseURL: "https://unit.test/team%20one/v1/messages/", model: "alias/name?#").absoluteString,
            "https://unit.test/team%20one/v1/models/alias%2Fname%3F%23"
        )
    }

    func testCapacityDiscoveryPreservesTransientHTTPFailuresWithoutCaching() async throws {
        for status in [401, 429, 503] {
            URLProtocolStub.reset()
            let detail = "discovery failure \(status)"
            let errorBody = try JSONSerialization.data(withJSONObject: ["error": ["message": detail]])
            URLProtocolStub.install(.init(status: status, chunks: [errorBody]))
            let network = URLProtocolStub.makeSession()
            defer { network.invalidateAndCancel() }
            let resolver = AnthropicOutputCapacity()
            let settings = automaticSettings()
            let initial = try await resolver.resolveImmediately(settings: settings, session: network)
            XCTAssertEqual(initial, AnthropicOutputCapacity.fallbackMaxOutputTokens)
            await resolver.awaitPendingRefreshes()

            URLProtocolStub.install(.init(status: 200, chunks: [Data(#"{"max_tokens":131072}"#.utf8)]))
            _ = try await resolver.resolveImmediately(settings: settings, session: network)
            await resolver.awaitPendingRefreshes()
            let recovered = try await resolver.resolveImmediately(settings: settings, session: network)
            XCTAssertEqual(recovered, 131_072)
        }
    }

    func testAutomaticCapacityDiscoveryWithBlankModelThrowsMissingModel() async throws {
        let network = URLProtocolStub.makeSession()
        defer { network.invalidateAndCancel() }
        let client = AnthropicStreamClient(session: network, outputCapacity: AnthropicOutputCapacity())
        var settings = automaticSettings()
        settings.model = "   \n"
        settings.anthropicMaxOutputTokens = nil

        do {
            _ = try await collectText(from: try client.stream(system: "sys", user: "原文", settings: settings))
            XCTFail("空模型应直接报 missingModel，不得伪装为容量不可用")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .missingModel)
        }
    }

    func testPromptCachingEncodesSystemAndPenultimateFollowUpMessageAndFallsBackOn400Or422() async throws {
        var settings = LLMSettings(
            apiProtocol: .anthropic,
            baseURL: "https://api.anthropic.com",
            model: "claude-sonnet-4-5",
            anthropicMaxOutputTokens: 65_536,
            apiKey: "sk-ant"
        )
        let singleReq = try AnthropicStreamClient.makeRequest(
            settings: settings,
            system: "explain rules",
            user: "hello",
            enablePromptCaching: true
        )
        let singleJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(singleReq.httpBody)) as? [String: Any])
        let systemBlocks = try XCTUnwrap(singleJSON["system"] as? [[String: Any]])
        XCTAssertEqual(systemBlocks.count, 1)
        XCTAssertEqual(systemBlocks[0]["type"] as? String, "text")
        XCTAssertEqual(systemBlocks[0]["text"] as? String, "explain rules")
        XCTAssertEqual((systemBlocks[0]["cache_control"] as? [String: String])?["type"], "ephemeral")
        let singleMessages = try XCTUnwrap(singleJSON["messages"] as? [[String: Any]])
        XCTAssertEqual(singleMessages[0]["content"] as? String, "hello")

        let followUpMessages = [
            ChatMessage(role: .user, content: "原文"),
            ChatMessage(role: .assistant, content: "初始解释"),
            ChatMessage(role: .user, content: "追问"),
        ]
        let followUpReq = try AnthropicStreamClient.makeRequest(
            settings: settings,
            system: "follow-up rules",
            messages: followUpMessages,
            enablePromptCaching: true
        )
        let followUpJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(followUpReq.httpBody)) as? [String: Any])
        let encodedMsgs = try XCTUnwrap(followUpJSON["messages"] as? [[String: Any]])
        XCTAssertEqual(encodedMsgs[0]["content"] as? String, "原文")
        let penultimateParts = try XCTUnwrap(encodedMsgs[1]["content"] as? [[String: Any]])
        XCTAssertEqual(penultimateParts.count, 1)
        XCTAssertEqual(penultimateParts[0]["text"] as? String, "初始解释")
        XCTAssertEqual((penultimateParts[0]["cache_control"] as? [String: String])?["type"], "ephemeral")
        XCTAssertEqual(encodedMsgs[2]["content"] as? String, "追问")

        settings.baseURL = "https://proxy.unit.test"
        for status in [400, 422] {
            URLProtocolStub.reset()
            let cache = GatewayCompatibilityCache()
            let client = AnthropicStreamClient(session: URLProtocolStub.makeSession(), compatibilityCache: cache)
            let recorder = RequestRecorder()
            URLProtocolStub.observeRequests { recorder.append($0) }
            let attempts = LockedCounter()
            let reply = completedReply
            URLProtocolStub.installHandler { _ in
                if attempts.value == 0 {
                    attempts.increment()
                    return .init(status: status, chunks: [Data(#"{"error":{"message":"cache_control not supported"}}"#.utf8)])
                }
                return reply
            }

            let first = try await collectText(
                from: try client.stream(system: "sys", messages: followUpMessages, settings: settings, enablePromptCaching: true)
            )
            XCTAssertEqual(first, "完整回答")
            XCTAssertEqual(recorder.all.count, 2)
            let firstJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorder.all[0].drainedBody)) as? [String: Any])
            let retryJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorder.all[1].drainedBody)) as? [String: Any])
            XCTAssertNotNil(firstJSON["system"] as? [[String: Any]])
            XCTAssertEqual(retryJSON["system"] as? String, "sys")

            let second = try await collectText(
                from: try client.stream(system: "sys", messages: followUpMessages, settings: settings, enablePromptCaching: true)
            )
            XCTAssertEqual(second, "完整回答")
            XCTAssertEqual(recorder.all.count, 3, "降级后缓存命中不再重试")
            let cachedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorder.all[2].drainedBody)) as? [String: Any])
            XCTAssertEqual(cachedJSON["system"] as? String, "sys")
        }
    }

    func testProxyThinkingSuppressionInjectsOnlyOffOfficialHostAndFallsBackOn400() async throws {
        var official = LLMSettings(
            apiProtocol: .anthropic,
            baseURL: "https://api.anthropic.com",
            model: "claude-sonnet-4-5",
            anthropicMaxOutputTokens: 65_536,
            apiKey: "sk-ant"
        )
        let officialReq = try AnthropicStreamClient.makeRequest(
            settings: official,
            system: "sys",
            user: "hi",
            thinkingPolicy: .disabled
        )
        let officialJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(officialReq.httpBody)) as? [String: Any])
        XCTAssertNil(officialJSON["thinking"], "官方 Anthropic 端点不注入 thinking 参数")

        official.baseURL = "https://proxy.unit.test"
        let cache = GatewayCompatibilityCache()
        let client = AnthropicStreamClient(session: URLProtocolStub.makeSession(), compatibilityCache: cache)
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        let attempts = LockedCounter()
        let reply = completedReply
        URLProtocolStub.installHandler { _ in
            if attempts.value == 0 {
                attempts.increment()
                return .init(status: 400, chunks: [Data(#"{"error":{"message":"unknown field thinking"}}"#.utf8)])
            }
            return reply
        }

        let output = try await collectText(
            from: try client.stream(system: "sys", user: "hi", settings: official, thinkingPolicy: .disabled)
        )
        XCTAssertEqual(output, "完整回答")
        XCTAssertEqual(recorder.all.count, 2)
        let firstJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorder.all[0].drainedBody)) as? [String: Any])
        let retryJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorder.all[1].drainedBody)) as? [String: Any])
        XCTAssertEqual((firstJSON["thinking"] as? [String: String])?["type"], "disabled")
        XCTAssertNil(retryJSON["thinking"])
        XCTAssertFalse(cache.supports(.thinkingSuppression, settings: official))
    }

    func testUnrelated400WhenBothPrimaryAndFallbackFailDoesNotPoisonAnthropicCompatibilityCache() async throws {
        let proxy = LLMSettings(
            apiProtocol: .anthropic,
            baseURL: "https://proxy.unit.test",
            model: "claude-sonnet-4-5",
            anthropicMaxOutputTokens: 65_536,
            apiKey: "sk-ant"
        )
        let cache = GatewayCompatibilityCache()
        let client = AnthropicStreamClient(session: URLProtocolStub.makeSession(), compatibilityCache: cache)
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 400, chunks: [Data(#"{"error":{"message":"Your credit balance is too low"}}"#.utf8)]))

        do {
            _ = try await collectText(
                from: try client.stream(
                    system: "sys",
                    user: "hi",
                    settings: proxy,
                    thinkingPolicy: .disabled,
                    enablePromptCaching: true
                )
            )
            XCTFail("双次 400 应抛出错误")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .http(status: 400, message: "Your credit balance is too low"))
        }
        XCTAssertEqual(recorder.all.count, 2)
        XCTAssertTrue(cache.supports(.thinkingSuppression, settings: proxy))
        XCTAssertTrue(cache.supports(.anthropicPromptCaching, settings: proxy))
    }

    func testCGImageVisionPayloadUsesJPEGMediaTypeInAnthropicRequest() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 1800,
            height: 900,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.1, green: 0.3, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1800, height: 900))
        let image = CapturedImage(cgImage: try XCTUnwrap(context.makeImage()))
        var settings = automaticSettings()
        settings.anthropicMaxOutputTokens = 65_536

        let request = try AnthropicStreamClient.makeRequest(settings: settings, system: "sys", user: "read", image: image)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        let parts = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
        let source = try XCTUnwrap(parts[0]["source"] as? [String: Any])
        XCTAssertEqual(source["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(source["data"] as? String, image.visionPayload.base64Encoded)
    }
}

extension AnthropicStreamClient {
    func stream(
        system: @autoclosure @escaping @Sendable () -> String,
        user: @autoclosure @escaping @Sendable () -> String,
        settings: LLMSettings,
        image: CapturedImage? = nil,
        thinkingPolicy: ThinkingPolicy = .providerDefault,
        enablePromptCaching: Bool = false
    ) throws -> LLMStream {
        stream(makePayload: { (system(), [ChatMessage(role: .user, content: user(), image: image)]) }, settings: settings, thinkingPolicy: thinkingPolicy, enablePromptCaching: enablePromptCaching)
    }

    func stream(
        system: @autoclosure @escaping @Sendable () -> String,
        messages: @autoclosure @escaping @Sendable () -> [ChatMessage],
        settings: LLMSettings,
        thinkingPolicy: ThinkingPolicy = .providerDefault,
        enablePromptCaching: Bool = false
    ) throws -> LLMStream {
        stream(makePayload: { (system(), messages()) }, settings: settings, thinkingPolicy: thinkingPolicy, enablePromptCaching: enablePromptCaching)
    }

    static func makeRequest(
        settings: LLMSettings,
        system: String,
        user: String,
        image: CapturedImage? = nil,
        maxTokens: Int? = nil,
        thinkingPolicy: ThinkingPolicy = .providerDefault,
        enablePromptCaching: Bool = false
    ) throws -> URLRequest {
        try makeRequest(settings: settings, system: system, messages: [ChatMessage(role: .user, content: user, image: image)], maxTokens: maxTokens, thinkingPolicy: thinkingPolicy, enablePromptCaching: enablePromptCaching)
    }
}
