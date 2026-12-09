import AppKit
import ImageIO
import XCTest
@testable import Glance

/// OpenAI 兼容协议流式客户端：URLProtocol mock 覆盖分片包、多 data 行、终止符、错误响应。
final class OpenAIStreamClientTests: XCTestCase {
    override func tearDown() {
        URLProtocolStub.reset()
        GatewayCompatibilityCache.shared.reset()
        super.tearDown()
    }

    private func makeClient() -> OpenAIStreamClient {
        OpenAIStreamClient(session: URLProtocolStub.makeSession())
    }

    private func stream(apiKey: String = "sk-test", baseURL: String = "https://unit.test/v4") throws -> LLMStream {
        var settings = LLMSettings()
        settings.baseURL = baseURL
        settings.model = "glm-4.6"
        settings.apiKey = apiKey
        return try makeClient().stream(system: "sys", user: "hello", settings: settings)
    }

    private func sse(_ string: String) -> Data { Data(string.utf8) }

    func testPrematureEOFReportsFailureAndPreservesPartialText() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n"),
        ]))
        var partial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
            XCTFail("没有结束标记的流不应成功")
        } catch let error as LLMError {
            XCTAssertTrue(error.localizedDescription.contains("不完整"))
        }
        XCTAssertEqual(partial, "partial")
    }

    func testEmptyDeltaDoesNotCountAsTranslation() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"\"}}]}\n\ndata: [DONE]\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("空增量应报未收到译文")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .emptyTranslation)
        }
    }

    func testEmptyDeltaIsSkippedButWhitespaceAndFinalUnterminatedDoneAreKept() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"content\":\" \"}}]}\n\n"),
            sse("data: [DONE]"),
        ]))
        var deltas: [String] = []
        for try await chunk in try stream() { if case .text(let delta) = chunk { deltas.append(delta) } }
        XCTAssertEqual(deltas, [" "], "忽略零长度增量，不丢失空格")
    }

    /// 分片包：一个事件跨多个 chunk 下发 + 一个 chunk 内含多个事件。
    func testConcatenatesDeltasAcrossChunkedPackets() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"你\"}}]}\n\ndata: {\"choices\":[{\"del"),
            sse("ta\":{\"content\":\"好\"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        let text = try await collectText(from: try stream())
        XCTAssertEqual(text, "你好")
    }

    /// 多 data 行：载荷被服务端拆成两条 data 行，拼接后仍是合法 JSON（\n 是 JSON 空白）。
    func testPayloadSplitAcrossMultipleDataLines() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[\ndata: {\"delta\":{\"content\":\"你\"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        let text = try await collectText(from: try stream())
        XCTAssertEqual(text, "你")
    }

    /// 终止符：[DONE] 后即停止，其后误发的事件不再消费。
    func testDoneTerminatorStopsConsumption() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"你\"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"X\"}}]}\n\n"),
        ]))
        let text = try await collectText(from: try stream())
        XCTAssertEqual(text, "你")
    }

    /// 会话路由头（opencode Zen 网关约定，#9/#23）：网关域名（含子域）的请求
    /// 携带同一稳定值；其余服务商一个多余字节不发——安装级 UUID 是跨服务商
    /// 可关联的安装指纹，只给认它的网关。
    func testGatewayRequestsCarryStableRoutingSessionHeader() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }

        _ = try await collectText(from: try stream(baseURL: "https://zen.opencode.ai/zen/go/v1"))
        _ = try await collectText(from: try stream(baseURL: "https://opencode.ai/zen/go/v1"))

        let ids = recorder.all.compactMap { $0.value(forHTTPHeaderField: SSETransport.routingSessionHeader) }
        XCTAssertEqual(ids.count, 2, "网关域名（含子域）的请求都带头")
        XCTAssertFalse(ids[0].isEmpty)
        XCTAssertEqual(ids[0], ids[1], "同一安装内会话 ID 稳定（网关据此路由到同一上游）")
    }

    /// 非网关服务商（#23）：不携带路由头，不广播安装指纹。
    func testNonGatewayRequestsSendNoRoutingHeader() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }

        _ = try await collectText(from: try stream())

        XCTAssertNil(
            recorder.all.first?.value(forHTTPHeaderField: SSETransport.routingSessionHeader),
            "非网关 host 不携带路由头"
        )
    }

    /// 白名单后缀匹配边界（#23）：子域命中、大小写不敏感、仿冒域不命中。
    func testGatewayHostMatching() {
        XCTAssertTrue(SSETransport.isRoutingGateway("opencode.ai"))
        XCTAssertTrue(SSETransport.isRoutingGateway("zen.opencode.ai"))
        XCTAssertTrue(SSETransport.isRoutingGateway("OPenCode.AI"), "大小写不敏感")
        XCTAssertFalse(SSETransport.isRoutingGateway("notopencode.ai"), "非子域的后缀撞名不命中")
        XCTAssertFalse(SSETransport.isRoutingGateway("opencode.ai.evil.com"), "后缀在中间不命中")
        XCTAssertFalse(SSETransport.isRoutingGateway("api.openai.com"))
    }

    func testEmptyStreamRaisesReadableError() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [sse("data: [DONE]\n\n")]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("空译文流应当抛错")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .emptyTranslation)
        }
    }

    /// 错误响应：401 鉴权失败映射为可读信息，带服务端 message。
    func testAuthFailureMapsToReadableError() async throws {
        URLProtocolStub.install(.init(status: 401, chunks: [
            sse("{\"error\":{\"message\":\"Invalid API key provided\"}}"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("401 应当抛错")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .http(status: 401, message: "Invalid API key provided"))
            let description = try XCTUnwrap(error.errorDescription)
            XCTAssertTrue(description.contains("鉴权失败"), "应包含可读的鉴权失败说明：\(description)")
            XCTAssertTrue(description.contains("Invalid API key provided"))
        }
    }

    /// 网络错误：URLError 映射为可读信息。
    func testNetworkFailureMapsToReadableError() async throws {
        URLProtocolStub.install(.init(status: 0, error: URLError(.notConnectedToInternet)))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("网络错误应当抛错")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .network("网络未连接"))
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

    func testInvalidBaseURLFailsFast() async {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        var settings = LLMSettings()
        settings.baseURL = "not a url"
        settings.apiKey = "k"
        do {
            _ = try await collectText(from: try makeClient().stream(system: "s", user: "u", settings: settings))
            XCTFail("非法 Base URL 应当抛错")
        } catch {
            if case .invalidBaseURL = (error as? LLMError)?.code {} else {
                XCTFail("应为 invalidBaseURL，实际 \(error)")
            }
        }
        XCTAssertTrue(recorder.all.isEmpty)
    }

    @MainActor
    func testStreamTextExecutesRequestBuilderClosureInBackgroundTask() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        let flag = LockedFlag()
        let settings = self.settings()
        let stream = SSETransport.streamText(
            prepare: {
                flag.recordCurrentThread()
                return try OpenAIStreamClient.makeRequest(settings: settings, system: "sys", user: "hello")
            },
            makeRequest: { $0 },
            makeDecoder: { OpenAIStreamDecoder() },
            session: URLProtocolStub.makeSession()
        )
        XCTAssertFalse(flag.wasCalled, "创建流时不应在主线程同步执行请求构建闭包")
        let output = try await collectText(from: stream)
        XCTAssertEqual(output, "ok")
        XCTAssertTrue(flag.wasCalled)
        XCTAssertEqual(flag.ranOnMainThread, false, "请求构建闭包应在后台流任务中执行")
    }

    /// 请求构造：端点拼接、Bearer 头、模型与流式开关、system/user 消息。
    func testRequestConstruction() async throws {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200, chunks: [sse("data: [DONE]\n\n")]))
        _ = try? await collectText(from: try stream())

        let request = try XCTUnwrap(recorder.all.first)
        XCTAssertEqual(request.url?.absoluteString, "https://unit.test/v4/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")

        let body = try XCTUnwrap(request.drainedBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "glm-4.6")
        XCTAssertEqual(json["stream"] as? Bool, true)
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system", "user"])
    }

    /// 已写全端点的 Base URL 直接沿用，不重复拼接；校验 host 并保留 query 参数。
    func testEndpointToleratesFullURLAndTrailingSlash() throws {
        XCTAssertEqual(
            try SSETransport.endpoint(baseURL: "https://unit.test/v4/chat/completions", path: "/chat/completions").absoluteString,
            "https://unit.test/v4/chat/completions"
        )
        XCTAssertEqual(
            try SSETransport.endpoint(baseURL: "https://unit.test/v4/", path: "/chat/completions").absoluteString,
            "https://unit.test/v4/chat/completions"
        )
        XCTAssertEqual(
            try SSETransport.endpoint(baseURL: "https://unit.test/v4///", path: "/chat/completions").absoluteString,
            "https://unit.test/v4/chat/completions"
        )
        XCTAssertEqual(
            try SSETransport.endpoint(baseURL: "https://unit.test/v4?api-version=2024-10-21", path: "/chat/completions").absoluteString,
            "https://unit.test/v4/chat/completions?api-version=2024-10-21"
        )
        for invalid in ["https://", "http:", "https:///v4", "ftp://unit.test/v4", ""] {
            XCTAssertThrowsError(try SSETransport.endpoint(baseURL: invalid, path: "/chat/completions"), invalid) { error in
                guard case .invalidBaseURL = (error as? LLMError)?.code else {
                    return XCTFail("Expected invalidBaseURL for \(invalid), got \(error)")
                }
            }
        }
    }

    /// 纯文本请求的 content 保持字符串（工单 #28 引入图文部件前的既有格式，逐字节兼容）。
    func testTextRequestKeepsStringContent() async throws {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200, chunks: [sse("data: [DONE]\n\n")]))
        _ = try? await collectText(from: try stream())

        let body = try XCTUnwrap(recorder.all.first?.drainedBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages[0]["content"] as? String, "sys")
        XCTAssertEqual(messages[1]["content"] as? String, "hello")
    }

    /// 截图请求组装（工单 #28 验收）：user content 变图文部件数组——
    /// text 部件照旧 + image_url 部件用 data URL 内联 base64 PNG。
    func testImageRequestConstruction() async throws {
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 200, chunks: [sse("data: [DONE]\n\n")]))
        let image = makeTestImage()
        _ = try? await collectText(from: try makeClient().stream(system: "sys", user: "hello", settings: settings(), image: image))

        let body = try XCTUnwrap(recorder.all.first?.drainedBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system", "user"])
        // system 消息不受影响，仍是纯字符串
        XCTAssertEqual(messages[0]["content"] as? String, "sys")
        // user 消息变部件数组：text 在前、image_url 在后
        let parts = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(parts.first?["type"] as? String, "text")
        XCTAssertEqual(parts.first?["text"] as? String, "hello")
        let imagePart = try XCTUnwrap(parts.first { ($0["type"] as? String) == "image_url" })
        let url = try XCTUnwrap((imagePart["image_url"] as? [String: Any])?["url"] as? String)
        XCTAssertTrue(url.hasPrefix("data:image/png;base64,"))
        XCTAssertEqual(String(url.dropFirst("data:image/png;base64,".count)), image.base64Encoded, "data URL 内联的是完整 base64 PNG")
    }

    private func settings(apiKey: String = "sk-test") -> LLMSettings {
        var settings = LLMSettings()
        settings.baseURL = "https://unit.test/v4"
        settings.model = "glm-4.6"
        settings.apiKey = apiKey
        return settings
    }

    // MARK: - 工单 #88：未完成原因、结构化思考与兼容兜底

    func testLengthFinishReasonPreservesPartialTextEvenWhenDoneFollows() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"半截\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"译文\"},\"finish_reason\":\"length\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        var partial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
            XCTFail("finish_reason=length 即使随后收到 [DONE] 也不得算成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .truncated(.maxTokens))
            XCTAssertTrue(error.localizedDescription.contains("输出长度上限"))
        }
        XCTAssertEqual(partial, "半截译文")
    }

    func testContentFilterFinishReasonPreservesPartialText() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"前半段\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"content_filter\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        var partial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
            XCTFail("finish_reason=content_filter 不得算成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .contentFiltered)
            XCTAssertTrue(error.localizedDescription.contains("安全策略拦截"))
        }
        XCTAssertEqual(partial, "前半段")
    }

    func testExplicitRefusalDeltaAndFinishReasonReportRefusal() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"refusal\":\"I cannot \"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"refusal\":\"translate this.\"},\"finish_reason\":\"stop\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("显式 delta.refusal 即使 finish_reason=stop 也应判为拒绝")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .refused("I cannot translate this."))
            XCTAssertTrue(error.localizedDescription.contains("拒绝"))
            XCTAssertTrue(error.localizedDescription.contains("I cannot translate this."))
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"refusal\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("finish_reason=refusal 应判为拒绝")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .refused(nil))
        }
    }

    func testStructuredThinkingWithoutTranslationReportsThinkingOnly() async throws {
        let payloads = [
            "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"先分析句子结构\"}}]}\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
            "data: {\"choices\":[{\"delta\":{\"reasoning\":\"step by step\"}}]}\n\ndata: [DONE]\n\n",
            "data: {\"choices\":[{\"delta\":{\"thinking\":\"internal thought\"}}]}\n\ndata: [DONE]\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":[{\"type\":\"thinking\",\"thinking\":\"part thought\"}]}}]}\n\ndata: [DONE]\n\n",
        ]
        for payload in payloads {
            URLProtocolStub.install(.init(status: 200, chunks: [sse(payload)]))
            var partial = ""
            do {
                for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
                XCTFail("仅返回结构化思考不应算成功")
            } catch let error as LLMError {
                XCTAssertEqual(error.code, .thinkingOnly)
                XCTAssertEqual(error.localizedDescription, "只返回思考内容，未产生译文")
            }
            XCTAssertEqual(partial, "", "结构化思考不混入译文")
        }
    }

    func testStructuredThinkingFollowedByTextExcludesThinkingFromTranslation() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"这是内部思考过程，不应显示\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"你好，世界\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        let result = try await collectStream(from: try stream())
        XCTAssertEqual(result.text, "你好，世界")
        XCTAssertEqual(result.thinkingCount, 1, "解码到 OpenAI 推理增量时应向当前流式执行任务发出思考活动通知")
    }

    func testTruncationAndRefusalTakePriorityOverThinkingOnly() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"思考耗尽了输出预算\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"length\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("思考耗尽预算截断应报截断而非仅思考")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .truncated(.maxTokens))
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"检查策略\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"refusal\":\"无法处理\"},\"finish_reason\":\"stop\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("思考后拒绝应报拒绝而非仅思考")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .refused("无法处理"))
        }
    }

    func testToolCallsAndPauseTurnReportUnsupportedStopReason() async throws {
        let cases: [(String, String)] = [
            (
                "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"name\":\"lookup\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n",
                "tool_calls"
            ),
            (
                "data: {\"choices\":[{\"delta\":{\"function_call\":{\"name\":\"lookup\"}},\"finish_reason\":\"function_call\"}]}\n\ndata: [DONE]\n\n",
                "function_call"
            ),
            (
                "data: {\"choices\":[{\"delta\":{\"content\":\"半句\"},\"finish_reason\":\"pause_turn\"}]}\n\ndata: [DONE]\n\n",
                "pause_turn"
            ),
        ]
        for (payload, expectedReason) in cases {
            URLProtocolStub.install(.init(status: 200, chunks: [sse(payload)]))
            do {
                _ = try await collectText(from: try stream())
                XCTFail("停止原因 \(expectedReason) 不应算成功")
            } catch let error as LLMError {
                XCTAssertEqual(error.code, .unsupportedStopReason(expectedReason))
                XCTAssertTrue(error.localizedDescription.contains("未产生完整译文"))
            }
        }
    }

    func testUnknownFinishReasonAndLaterNormalStopPreserveCompatibilityAndAbnormality() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"兼容网关正常结果\"},\"finish_reason\":\"eos\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        let text = try await collectText(from: try stream())
        XCTAssertEqual(text, "兼容网关正常结果")

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"被截断\"},\"finish_reason\":\"length\"}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("后续 stop 不得覆盖先前的 length 异常原因")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .truncated(.maxTokens))
        }
    }

    func testInlineLeadingThinkBlocksStripAcrossChunksAndPreserveLiteralThinkInTranslation() async throws {
        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"  \\n<\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"thi\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"nk>先分析语境 </</t\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"hink>\\n\\n<think>二次核对</think>\\n\\n\"}}]}\n\n"),
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"正文保留 <think> 字面量与 <3 符号\"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        let translated = try await collectStream(from: try stream())
        XCTAssertEqual(translated.text, "正文保留 <think> 字面量与 <3 符号")
        XCTAssertGreaterThan(translated.thinkingCount, 0, "内联 <think> 思考阶段应触发思考活动通知")

        for (chunks, expected) in [
            (
                [
                    "data: {\"choices\":[{\"delta\":{\"content\":\"  <3\"}}]}\n\n",
                    "data: [DONE]\n\n",
                ],
                "  <3"
            ),
            (
                [
                    "data: {\"choices\":[{\"delta\":{\"content\":\"<t\"}}]}\n\n",
                    "data: {\"choices\":[{\"delta\":{\"content\":\"able><tr></tr></table>\"}}]}\n\n",
                    "data: [DONE]\n\n",
                ],
                "<table><tr></tr></table>"
            ),
            (
                [
                    "data: {\"choices\":[{\"delta\":{\"content\":\"<thi\"}}]}\n\n",
                    "data: [DONE]\n\n",
                ],
                "<thi"
            ),
        ] {
            URLProtocolStub.install(.init(status: 200, chunks: chunks.map(sse)))
            let output = try await collectStream(from: try stream())
            XCTAssertEqual(output.text, expected)
            XCTAssertEqual(output.thinkingCount, 0, "非 <think> 前缀不得误触发思考通知：\(expected)")
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"<thi\"}}]}\n\n"),
        ]))
        var partial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
            XCTFail("未收到结束标记的半截前缀流应报不完整")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .incompleteTranslation)
        }
        XCTAssertEqual(partial, "<thi", "提前断流时半截非闭合 <thi 前缀必须原样冲刷保留")
    }

    @MainActor
    func testInlineThinkOnlyReportsThinkingOnlyAndDefersFirstTokenLatencyUntilVisibleText() async throws {
        for payload in [
            "data: {\"choices\":[{\"delta\":{\"content\":\"<think>仅内部思考</think>\\n\\n\"}}]}\n\ndata: [DONE]\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"<think>思考未闭合\"}}]}\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"<think>思考中途断流\"}}]}\n\n",
        ] {
            URLProtocolStub.install(.init(status: 200, chunks: [sse(payload)]))
            var partial = ""
            do {
                for try await chunk in try stream() { if case .text(let delta) = chunk { partial += delta } }
                XCTFail("仅有内联 <think> 思考且无正文不应算成功")
            } catch let error as LLMError {
                XCTAssertEqual(error.code, .thinkingOnly)
            }
            XCTAssertEqual(partial, "")
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"<think>思考耗尽输出上限\"},\"finish_reason\":\"length\"}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("内联思考耗尽长度应优先报截断")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .truncated(.maxTokens))
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"<think>仅推理无正文</think>\"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        let service = TranslationService(session: URLProtocolStub.makeSession())
        var llmSettings = settings()
        llmSettings.apiProtocol = .openAI
        let session = TranslationSession(
            service: service,
            settings: { llmSettings },
            deltaFlushInterval: 0
        )
        session.translate("source sentence")
        await waitUntil { session.phase?.content != .streaming }
        XCTAssertEqual(session.phase?.content, .failed("只返回思考内容，未产生译文"))
        XCTAssertNil(session.firstTokenLatency.milliseconds, "内联 <think> 思考不得计入首字延迟")

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"<think>正在推理</think>\\n正式译文\"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        session.resend()
        await waitUntil { session.phase?.content == .done }
        XCTAssertEqual(session.phase?.translation, "正式译文")
        XCTAssertNotNil(session.firstTokenLatency.milliseconds)
    }

    func testLeadingThinkPreservesFirstLineIndentationAndMatchesCaseInsensitivelyAcrossChunkSplits() async throws {
        let singleEventCases: [(String, String)] = [
            ("<think>推理</think>\n    let x = 1\n    return x", "    let x = 1\n    return x"),
            ("<think>推理</think>\r\n\tfunc f()", "\tfunc f()"),
            ("<THINK>upper</THINK>\n  indented", "  indented"),
            ("<ThInK>mixed</tHiNk>\n  indented", "  indented"),
            ("<think>推理</think> Answer", "Answer"),
            ("<think>推理</think>\n\n正式译文", "正式译文"),
        ]
        for (content, expected) in singleEventCases {
            let encoded = try String(decoding: JSONEncoder().encode(content), as: UTF8.self)
            URLProtocolStub.install(.init(status: 200, chunks: [
                sse("data: {\"choices\":[{\"delta\":{\"content\":\(encoded)}}]}\n\n"),
                sse("data: [DONE]\n\n"),
            ]))
            let actual = try await collectText(from: try stream())
            XCTAssertEqual(actual, expected)
        }

        for full in [
            "<think>推理</think>\n    let x = 1\n    return x",
            "<THINK>upper</THINK>\r\n\tfunc f()",
        ] {
            let expected = full.contains("let x") ? "    let x = 1\n    return x" : "\tfunc f()"
            let scalars = Array(full)
            for step in [1, 2, 3, 5, 7] {
                var events: [Data] = []
                var index = 0
                while index < scalars.count {
                    let end = min(index + step, scalars.count)
                    let piece = String(scalars[index..<end])
                    let encoded = try String(decoding: JSONEncoder().encode(piece), as: UTF8.self)
                    events.append(sse("data: {\"choices\":[{\"delta\":{\"content\":\(encoded)}}]}\n\n"))
                    index = end
                }
                events.append(sse("data: [DONE]\n\n"))
                URLProtocolStub.install(.init(status: 200, chunks: events))
                let actual = try await collectText(from: try stream())
                XCTAssertEqual(actual, expected, "分片步长 \(step) 时首行缩进必须保留")
            }
        }

        URLProtocolStub.install(.init(status: 200, chunks: [
            sse("data: {\"choices\":[{\"delta\":{\"content\":\"<think>仅推理</think>\\n   \"}}]}\n\n"),
            sse("data: [DONE]\n\n"),
        ]))
        do {
            _ = try await collectText(from: try stream())
            XCTFail("仅推理加空白尾随应报 thinkingOnly")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .thinkingOnly)
        }
    }

    func testMidStreamErrorFlushesBufferedNonThinkPrefixWithoutLeakingIncompleteThink() async throws {
        let flushPadding = sse(": " + String(repeating: "x", count: 16_384) + "\n\n")
        let prefixErrorGate = URLProtocolStub.ResponseGate()
        URLProtocolStub.install(.init(
            status: 200,
            chunks: [
                sse("data: {\"choices\":[{\"delta\":{\"content\":\"<thi\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"reasoning_content\":\"tick\"}}]}\n\n"),
                flushPadding,
            ],
            error: URLError(.networkConnectionLost),
            errorGate: prefixErrorGate
        ))
        var partialPrefix = ""
        do {
            for try await chunk in try stream() {
                switch chunk {
                case .thinking: prefixErrorGate.release()
                case .text(let delta): partialPrefix += delta
                }
            }
            XCTFail("中途断网应当抛错")
        } catch let error as LLMError {
            if case .network = error.code {} else {
                XCTFail("应映射为网络错误，实际 \(error)")
            }
        }
        XCTAssertEqual(partialPrefix, "<thi", "中途报错前已缓冲的非 <think> 前缀必须先冲刷")

        URLProtocolStub.install(.init(
            status: 200,
            chunks: [
                sse("data: {\"choices\":[{\"delta\":{\"content\":\"<thi\"}}]}\n\n"),
                sse("data: {\"error\":{\"message\":\"upstream boom\"}}\n\n"),
            ]
        ))
        var providerPartial = ""
        do {
            for try await chunk in try stream() { if case .text(let delta) = chunk { providerPartial += delta } }
            XCTFail("中途上游报错应当抛错")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .provider("upstream boom"))
        }
        XCTAssertEqual(providerPartial, "<thi")

        let thinkErrorGate = URLProtocolStub.ResponseGate()
        URLProtocolStub.install(.init(
            status: 200,
            chunks: [
                sse("data: {\"choices\":[{\"delta\":{\"content\":\"<think>secret\"}}]}\n\n"),
                flushPadding,
            ],
            error: URLError(.networkConnectionLost),
            errorGate: thinkErrorGate
        ))
        var leakedThink = ""
        do {
            for try await chunk in try stream() {
                switch chunk {
                case .thinking: thinkErrorGate.release()
                case .text(let delta): leakedThink += delta
                }
            }
            XCTFail("思考中途断网应当抛错")
        } catch let error as LLMError {
            if case .network = error.code {} else {
                XCTFail("应映射为网络错误，实际 \(error)")
            }
        }
        XCTAssertEqual(leakedThink, "", "未闭合 <think> 内的思考内容在报错路径不得泄露")
    }

    func testThinkingPolicyAndWireSuppressionEncodeExpectedRequestFields() throws {
        XCTAssertEqual(ThinkingPolicy.policy(for: .translate, isContextualDictionary: false), .disabled)
        XCTAssertEqual(ThinkingPolicy.policy(for: .translate, isContextualDictionary: true), .providerDefault)
        XCTAssertEqual(ThinkingPolicy.policy(for: .explain, isContextualDictionary: false), .providerDefault)
        XCTAssertEqual(
            ThinkingPolicy.policy(for: .custom(CustomActionConfig(name: "润色", prompt: "Polish")), isContextualDictionary: false),
            .providerDefault
        )

        func bodyJSON(baseURL: String, model: String, policy: ThinkingPolicy = .disabled) throws -> [String: Any] {
            var s = LLMSettings()
            s.baseURL = baseURL
            s.model = model
            s.apiKey = "sk-test"
            let req = try OpenAIStreamClient.makeRequest(settings: s, system: "sys", user: "hi", thinkingPolicy: policy)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
        }

        for (baseURL, model) in [
            ("https://open.bigmodel.cn/api/paas/v4", "glm-4.6"),
            ("https://api.z.ai/api/paas/v4", "custom-alias"),
            ("https://proxy.unit.test/v1", "glm-4.7"),
        ] {
            let json = try bodyJSON(baseURL: baseURL, model: model)
            XCTAssertEqual((json["thinking"] as? [String: String])?["type"], "disabled", "\(baseURL) / \(model)")
            XCTAssertNil(json["reasoning_effort"])
            XCTAssertNil(json["enable_thinking"])
        }

        let gpt5 = try bodyJSON(baseURL: "https://api.openai.com/v1", model: "openai/gpt-5-mini")
        XCTAssertEqual(gpt5["reasoning_effort"] as? String, "minimal")
        XCTAssertNil(gpt5["thinking"])

        for model in ["o1", "o3-mini", "o4-mini"] {
            let json = try bodyJSON(baseURL: "https://api.openai.com/v1", model: model)
            XCTAssertEqual(json["reasoning_effort"] as? String, "low", model)
        }

        for (baseURL, model) in [
            ("https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen3-32b"),
            ("https://dashscope.aliyuncs.com/compatible-mode/v1", "qwq-32b"),
            ("https://api.deepseek.com/v1", "deepseek-reasoner"),
            ("https://api.moonshot.cn/v1", "kimi-k2-thinking"),
            ("https://api.minimax.chat/v1", "MiniMax-M1"),
            ("https://zen.opencode.ai/zen/go/v1", "generic-model"),
        ] {
            let json = try bodyJSON(baseURL: baseURL, model: model)
            XCTAssertEqual(json["enable_thinking"] as? Bool, false, "\(baseURL) / \(model)")
        }

        let plain = try bodyJSON(baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini")
        XCTAssertNil(plain["thinking"])
        XCTAssertNil(plain["reasoning_effort"])
        XCTAssertNil(plain["enable_thinking"])

        let defaultPolicy = try bodyJSON(baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-4.6", policy: .providerDefault)
        XCTAssertNil(defaultPolicy["thinking"])
    }

    func testThinkingSuppressionRetriesOnceOn400And422AndCachesUnsupportedGateway() async throws {
        for status in [400, 422] {
            URLProtocolStub.reset()
            let cache = GatewayCompatibilityCache()
            let client = OpenAIStreamClient(session: URLProtocolStub.makeSession(), compatibilityCache: cache)
            let recorder = RequestRecorder()
            URLProtocolStub.observeRequests { recorder.append($0) }
            let attemptCounter = LockedCounter()
            URLProtocolStub.installHandler { _ in
                if attemptCounter.value == 0 {
                    attemptCounter.increment()
                    return .init(status: status, chunks: [Data(#"{"error":{"message":"Unknown parameter: thinking"}}"#.utf8)])
                }
                return .init(status: 200, chunks: [
                    Data("data: {\"choices\":[{\"delta\":{\"content\":\"回退成功\"}}]}\n\ndata: [DONE]\n\n".utf8),
                ])
            }

            let config = settings()
            let first = try await collectText(
                from: try client.stream(system: "sys", user: "hello", settings: config, thinkingPolicy: .disabled)
            )
            XCTAssertEqual(first, "回退成功")
            XCTAssertEqual(recorder.all.count, 2, "HTTP \(status) 应仅重试一次")
            let firstBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorder.all[0].drainedBody)) as? [String: Any])
            let retryBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorder.all[1].drainedBody)) as? [String: Any])
            XCTAssertNotNil(firstBody["thinking"])
            XCTAssertNil(retryBody["thinking"])

            let second = try await collectText(
                from: try client.stream(system: "sys", user: "again", settings: config, thinkingPolicy: .disabled)
            )
            XCTAssertEqual(second, "回退成功")
            XCTAssertEqual(recorder.all.count, 3, "兼容缓存命中后不再重复试探")
            let cachedBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorder.all[2].drainedBody)) as? [String: Any])
            XCTAssertNil(cachedBody["thinking"])
        }

        URLProtocolStub.reset()
        let cache = GatewayCompatibilityCache()
        let client = OpenAIStreamClient(session: URLProtocolStub.makeSession(), compatibilityCache: cache)
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 400, chunks: [Data(#"{"error":{"message":"This model does not support image input"}}"#.utf8)]))
        do {
            _ = try await collectText(
                from: try client.stream(system: "sys", user: "hello", settings: settings(), image: makeTestImage(), thinkingPolicy: .disabled)
            )
            XCTFail("图片不支持错误不得静默成功")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .http(status: 400, message: "This model does not support image input"))
        }
        XCTAssertEqual(recorder.all.count, 1, "明确图片不支持错误不应触发思考降级重试")
        XCTAssertTrue(cache.supports(.thinkingSuppression, settings: settings()))
    }

    func testUnrelated400WhenBothPrimaryAndFallbackFailDoesNotPoisonCompatibilityCache() async throws {
        let cache = GatewayCompatibilityCache()
        let client = OpenAIStreamClient(session: URLProtocolStub.makeSession(), compatibilityCache: cache)
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        URLProtocolStub.install(.init(status: 400, chunks: [Data(#"{"error":{"message":"Your credit balance is too low"}}"#.utf8)]))

        let config = settings()
        do {
            _ = try await collectText(
                from: try client.stream(system: "sys", user: "hello", settings: config, thinkingPolicy: .disabled)
            )
            XCTFail("双次 400 应抛出服务端错误")
        } catch let error as LLMError {
            XCTAssertEqual(error.code, .http(status: 400, message: "Your credit balance is too low"))
        }
        XCTAssertEqual(recorder.all.count, 2)
        XCTAssertTrue(cache.supports(.thinkingSuppression, settings: config), "回退同样失败时不得污染兼容缓存")

        URLProtocolStub.install(.init(status: 200, chunks: [
            Data("data: {\"choices\":[{\"delta\":{\"content\":\"恢复\"}}]}\n\ndata: [DONE]\n\n".utf8),
        ]))
        let recovered = try await collectText(
            from: try client.stream(system: "sys", user: "retry", settings: config, thinkingPolicy: .disabled)
        )
        XCTAssertEqual(recovered, "恢复")
        let thirdBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorder.all.last?.drainedBody)) as? [String: Any])
        XCTAssertNotNil(thirdBody["thinking"], "缓存未受污染时后续请求仍发送关闭思考参数")
    }

    func testCGImageVisionPayloadDownscalesTo1568AndUsesAdaptiveJPEG() throws {
        let largeCGImage = try makeTestCGImage(width: 2000, height: 1000)
        let captured = CapturedImage(cgImage: largeCGImage)
        let payload = captured.visionPayload
        XCTAssertEqual(payload.mediaType, "image/jpeg")
        XCTAssertFalse(payload.data.isEmpty)

        let source = try XCTUnwrap(CGImageSourceCreateWithData(payload.data as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, 1568)
        XCTAssertEqual(decoded.height, 784)

        let request = try OpenAIStreamClient.makeRequest(settings: settings(), system: "sys", user: "read", image: captured)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        let parts = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        let imageURL = try XCTUnwrap((parts[1]["image_url"] as? [String: Any])?["url"] as? String)
        XCTAssertEqual(imageURL, "data:image/jpeg;base64," + payload.base64Encoded)

        captured.releasePixels()
        XCTAssertTrue(captured.visionPayload.data.isEmpty)

        let tinyCGImage = try makeTestCGImage(width: 4, height: 4)
        let tinyCaptured = CapturedImage(cgImage: tinyCGImage)
        let existingPNG = tinyCaptured.pngData
        XCTAssertEqual(tinyCaptured.visionPayload.mediaType, "image/png")
        XCTAssertEqual(tinyCaptured.visionPayload.data, existingPNG)
    }

    private func makeTestCGImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var called = false
    private var mainThread: Bool?

    var wasCalled: Bool { lock.withLock { called } }
    var ranOnMainThread: Bool? { lock.withLock { mainThread } }

    func recordCurrentThread() { record(isMainThread: Thread.isMainThread) }

    func record(isMainThread: Bool) {
        lock.withLock {
            called = true
            mainThread = isMainThread
        }
    }
}

extension OpenAIStreamClient {
    func stream(
        system: @autoclosure @escaping @Sendable () -> String,
        user: @autoclosure @escaping @Sendable () -> String,
        settings: LLMSettings,
        image: CapturedImage? = nil,
        thinkingPolicy: ThinkingPolicy = .providerDefault
    ) throws -> LLMStream {
        stream(makePayload: { (system(), [ChatMessage(role: .user, content: user(), image: image)]) }, settings: settings, thinkingPolicy: thinkingPolicy)
    }

    static func makeRequest(
        settings: LLMSettings,
        system: String,
        user: String,
        image: CapturedImage? = nil,
        thinkingPolicy: ThinkingPolicy = .providerDefault
    ) throws -> URLRequest {
        try makeRequest(settings: settings, system: system, messages: [ChatMessage(role: .user, content: user, image: image)], thinkingPolicy: thinkingPolicy)
    }

    static func makeRequest(
        settings: LLMSettings,
        system: String,
        messages: [ChatMessage],
        thinkingPolicy: ThinkingPolicy = .providerDefault
    ) throws -> URLRequest {
        try makeRequest(settings: settings, system: system, messages: messages, thinkingSuppression: ThinkingWireSuppression.resolve(for: settings, policy: thinkingPolicy))
    }
}
