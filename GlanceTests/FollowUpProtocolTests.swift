import XCTest
@testable import Glance

/// 追问请求的实际协议编码（工单 #60 / #61）：用 URLProtocolStub 抓取真实请求体，验证两家
/// 兼容协议的 system / user / assistant 角色序列、内容、模型、鉴权与端点；并保留既有
/// 单轮文本与截图多模态编码的回归——追问消息不带图。
final class FollowUpProtocolTests: XCTestCase {
    override func tearDown() {
        URLProtocolStub.reset()
        super.tearDown()
    }

    // MARK: - 追问（零轮：起点 + 当前问题）

    @MainActor
    func testBothProtocolsSendLongSeedQuestionAnswerAndHistoryWithoutClipping() async throws {
        for apiProtocol in [APIProtocol.openAI, .anthropic] {
            let seed = FollowUpSeed.fixture(
                originalText: "hotkey\ne\u{301} 👨‍👩‍👧‍👦\n" + String(repeating: "文", count: 30_000),
                initialExplanation: String(repeating: "释", count: 30_000),
                sourceLanguage: .english
            )
            let question = String(repeating: "e\u{301}", count: 30_000)
            let answer = String(repeating: "答", count: 30_001)
            let recorder = RequestRecorder()
            URLProtocolStub.observeRequests { recorder.append($0) }
            URLProtocolStub.install(.init(status: 200, chunks: Self.followUpChunks(text: answer, protocol: apiProtocol, complete: true)))
            let network = URLProtocolStub.makeSession()
            let settings = Self.settings(protocol: apiProtocol)
            let session = FollowUpSession(seed: seed, port: TranslationService(session: network), settingsForProvider: { _ in .ready(settings) })
            defer { session.close(); network.invalidateAndCancel() }
            session.draft = question
            session.submit()
            await waitUntil { session.turns.last?.isDone == true }
            let json = try Self.decodeBody(XCTUnwrap(recorder.all.first))
            var messages = try Self.messages(in: json)
            let system = try XCTUnwrap(apiProtocol == .openAI ? messages.removeFirst()["content"] as? String : json["system"] as? String)
            let contents = try messages.map { try XCTUnwrap($0["content"] as? String) }
            XCTAssertGreaterThan(system.count + contents.reduce(0, { $0 + $1.count }), 90_000)
            XCTAssertFalse(system.contains("Personal explanation preferences:"), "追问不附加已移除的个人解释要求")
            XCTAssertTrue(system.contains("- hotkey → 快捷键"))
            XCTAssertEqual(contents, [seed.originalText, seed.initialExplanation, question])
            XCTAssertEqual(session.turns.first?.answer, answer)
            XCTAssertNil(session.statusMessage)

            URLProtocolStub.install(.init(status: 200, chunks: Self.followUpChunks(text: "后续回答", protocol: apiProtocol, complete: true)))
            session.draft = "继续问"
            session.submit()
            await waitUntil { session.turns.count == 2 && session.turns.last?.isDone == true }
            XCTAssertEqual(recorder.all.count, 2)
            let nextJSON = try Self.decodeBody(XCTUnwrap(recorder.all.last))
            var nextMessages = try Self.messages(in: nextJSON)
            if apiProtocol == .openAI { nextMessages.removeFirst() }
            XCTAssertEqual(nextMessages.map { $0["role"] as? String }, ["user", "assistant", "user", "assistant", "user"])
            XCTAssertEqual(nextMessages.map { $0["content"] as? String }, [seed.originalText, seed.initialExplanation, question, answer, "继续问"])

            session.restart()
            XCTAssertTrue(session.turns.isEmpty)
            XCTAssertEqual(recorder.all.count, 2, "重新开始本身不发送")
            session.draft = "重置后的问题"
            session.submit()
            await waitUntil { session.turns.last?.isDone == true }
            XCTAssertEqual(recorder.all.count, 3)
            let restartedJSON = try Self.decodeBody(XCTUnwrap(recorder.all.last))
            var restartedMessages = try Self.messages(in: restartedJSON)
            if apiProtocol == .openAI { restartedMessages.removeFirst() }
            XCTAssertEqual(restartedMessages.map { $0["content"] as? String }, [seed.originalText, seed.initialExplanation, "重置后的问题"])
        }
    }

    @MainActor
    func testBothProtocolsNeverRequestWhenQuestionExceedsThirtyThousandCharacters() async throws {
        for apiProtocol in [APIProtocol.openAI, .anthropic] {
            let recorder = RequestRecorder()
            URLProtocolStub.observeRequests { recorder.append($0) }
            let network = URLProtocolStub.makeSession()
            defer { network.invalidateAndCancel() }
            let service = TranslationService(session: network)
            let settings = Self.settings(protocol: apiProtocol)
            let seed = FollowUpSeed.fixture()
            let question = String(repeating: "👨‍👩‍👧‍👦", count: 30_001)
            let session = FollowUpSession(seed: seed, port: service, settingsForProvider: { _ in .ready(settings) })
            defer { session.close() }
            session.draft = question
            session.submit()
            XCTAssertEqual(session.draft, question)
            XCTAssertTrue(session.turns.isEmpty)
            XCTAssertTrue(session.statusMessage?.contains("30000") == true)
            // 服务公开入口也拒绝，避免绕过会话时发出超限问题。
            do {
                _ = try await collectText(from: try service.stream(seed: seed, question: question, settings: settings))
                XCTFail("超限追问应当抛错")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("30000"))
            }
            for _ in 0..<10 { await Task.yield() }
            XCTAssertTrue(recorder.all.isEmpty)
        }
    }

    /// OpenAI 兼容路径：system 独立，原文与初始解释保持 user / assistant 材料角色，
    /// 当前问题收尾；不拼成单条 user、不提升为系统规则。
    func testOpenAIFollowUpEncodesMaterialRoles() async throws {
        let seed = FollowUpSeed.fixture()
        let request = try await recordFollowUp(seed: seed, protocol: .openAI)

        XCTAssertEqual(request.url?.absoluteString, "https://unit.test/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        let json = try Self.decodeBody(request)
        XCTAssertEqual(json["model"] as? String, "glm-4.6")
        XCTAssertEqual(json["stream"] as? Bool, true)

        let messages = try Self.messages(in: json)
        XCTAssertEqual(
            messages.map { $0["role"] as? String },
            ["system", "user", "assistant", "user"],
            "原文与初始解释保持材料角色，当前问题收尾"
        )
        XCTAssertEqual(messages[0]["content"] as? String, TranslationService.followUpSystemPrompt(seed: seed))
        XCTAssertEqual(messages[1]["content"] as? String, seed.originalText)
        XCTAssertEqual(messages[2]["content"] as? String, seed.initialExplanation)
        XCTAssertEqual(messages[3]["content"] as? String, "这里的 return 是什么意思？")
    }

    /// Anthropic 兼容路径：独立 system 字段 + user / assistant / user 消息序列。
    func testAnthropicFollowUpEncodesMaterialRoles() async throws {
        let seed = FollowUpSeed.fixture()
        let request = try await recordFollowUp(seed: seed, protocol: .anthropic)

        XCTAssertEqual(request.url?.absoluteString, "https://unit.test/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let json = try Self.decodeBody(request)
        XCTAssertEqual(json["model"] as? String, "glm-4.6")
        XCTAssertEqual(json["system"] as? String, TranslationService.followUpSystemPrompt(seed: seed))

        let messages = try Self.messages(in: json)
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user"])
        XCTAssertEqual(messages[0]["content"] as? String, seed.originalText)
        XCTAssertEqual(messages[1]["content"] as? String, seed.initialExplanation)
        XCTAssertEqual(messages[2]["content"] as? String, "这里的 return 是什么意思？")
    }

    /// 零轮、一轮、两轮都通过真实协议编码；初始解释只出现一次，问答按角色交替。
    func testBothProtocolsEncodeSuccessfulHistoryInOrder() async throws {
        let seed = FollowUpSeed.fixture()
        let history = [
            FollowUpExchange(question: "return 做什么？", answer: "返回数字 1。"),
            FollowUpExchange(question: "举个例子", answer: "例如调用 f()。"),
        ]
        let expectedContents = [
            [seed.originalText, seed.initialExplanation, "这里的 return 是什么意思？"],
            [seed.originalText, seed.initialExplanation, "return 做什么？", "返回数字 1。", "这里的 return 是什么意思？"],
            [seed.originalText, seed.initialExplanation, "return 做什么？", "返回数字 1。", "举个例子", "例如调用 f()。", "这里的 return 是什么意思？"],
        ]
        let expectedRoles = [
            ["user", "assistant", "user"],
            ["user", "assistant", "user", "assistant", "user"],
            ["user", "assistant", "user", "assistant", "user", "assistant", "user"],
        ]
        for apiProtocol in [APIProtocol.openAI, .anthropic] {
            for count in 0...2 {
                let request = try await recordFollowUp(seed: seed, history: Array(history.prefix(count)), protocol: apiProtocol)
                let json = try Self.decodeBody(request)
                var messages = try Self.messages(in: json)
                let system = apiProtocol == .openAI ? messages.removeFirst()["content"] as? String : json["system"] as? String
                XCTAssertEqual(system, TranslationService.followUpSystemPrompt(seed: seed))
                XCTAssertEqual(messages.map { $0["role"] as? String }, expectedRoles[count])
                XCTAssertEqual(messages.map { $0["content"] as? String }, expectedContents[count])
                XCTAssertFalse(system?.contains("返回数字 1。") == true, "历史回答不能进入系统规则")
            }
        }
    }

    /// 经生产会话与真实传输验证：提前断流和空白回答可见，但都不进入下一次请求。
    @MainActor
    func testBothProtocolsExcludeIncompleteAndBlankAnswersFromNextRequest() async throws {
        for apiProtocol in [APIProtocol.openAI, .anthropic] {
            let recorder = RequestRecorder()
            URLProtocolStub.observeRequests { recorder.append($0) }
            let network = URLProtocolStub.makeSession()
            let settings = Self.settings(protocol: apiProtocol)
            let session = FollowUpSession(
                seed: .fixture(originalText: "初始原文", initialExplanation: "初始解释"),
                port: TranslationService(session: network),
                settingsForProvider: { _ in .ready(settings) }
            )
            defer {
                session.close()
                network.invalidateAndCancel()
            }
            for (index, response) in [("成功问题", "完整回答", true), ("断流问题", "半截回答", false), ("空白问题", " \n ", true), ("换个问题", "新的完整回答", true)].enumerated() {
                URLProtocolStub.install(.init(status: 200, chunks: Self.followUpChunks(text: response.1, protocol: apiProtocol, complete: response.2)))
                session.draft = response.0
                session.submit()
                await waitUntil { session.turns.count == index + 1 && !session.isStreaming }
            }
            XCTAssertEqual(session.turns.map(\.isDone), [true, false, false, true])
            XCTAssertEqual(session.turns[1].answer, "半截回答", "未完成内容仍可见")
            XCTAssertNotNil(session.turns[1].failureMessage, "有文字但无结束标记仍是未完成")
            XCTAssertEqual(recorder.all.count, 4)
            let request = try XCTUnwrap(recorder.all.last)
            let json = try Self.decodeBody(request)
            var messages = try Self.messages(in: json)
            if apiProtocol == .openAI { messages.removeFirst() }
            XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user", "assistant", "user"])
            XCTAssertEqual(messages.map { $0["content"] as? String }, ["初始原文", "初始解释", "成功问题", "完整回答", "换个问题"])
        }
    }

    /// 两协议经真实会话原位重试：请求只带成功历史与同一问题，不带半截回答。
    @MainActor
    func testBothProtocolsRetrySameQuestionWithoutResidualOrDuplicateUserMessage() async throws {
        for apiProtocol in [APIProtocol.openAI, .anthropic] {
            let recorder = RequestRecorder()
            URLProtocolStub.observeRequests { recorder.append($0) }
            let network = URLProtocolStub.makeSession()
            var saved = Self.settings(protocol: apiProtocol)
            let session = FollowUpSession(seed: .fixture(originalText: "初始原文", initialExplanation: "初始解释"),
                                          port: TranslationService(session: network), settingsForProvider: { _ in .ready(saved) })
            defer { session.close(); network.invalidateAndCancel() }
            URLProtocolStub.install(.init(status: 200, chunks: Self.followUpChunks(text: "成功回答", protocol: apiProtocol, complete: true)))
            session.draft = "成功问题"
            session.submit()
            await waitUntil { session.turns.last?.isDone == true }
            URLProtocolStub.install(.init(status: 200, chunks: Self.followUpChunks(text: "半截残留", protocol: apiProtocol, complete: false)))
            session.draft = "待重试问题"
            session.submit()
            await waitUntil { session.turns.count == 2 && !session.isStreaming }
            let id = try XCTUnwrap(session.turns.last?.id)
            XCTAssertEqual(session.turns.last?.answer, "半截残留")
            saved.baseURL = "https://unit.test/repaired"
            saved.model = "fixed-model"
            saved.apiKey = "fixed-key"
            URLProtocolStub.install(.init(status: 200, chunks: Self.followUpChunks(text: "完整新回答", protocol: apiProtocol, complete: true)))
            session.retry(turnID: id)
            await waitUntil { session.turns.last?.isDone == true }
            XCTAssertEqual(session.turns.count, 2)
            XCTAssertEqual(session.turns.last?.answer, "完整新回答")
            XCTAssertEqual(recorder.all.count, 3)
            let request = try XCTUnwrap(recorder.all.last)
            let json = try Self.decodeBody(request)
            var messages = try Self.messages(in: json)
            if apiProtocol == .openAI { messages.removeFirst() }
            XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user", "assistant", "user"])
            XCTAssertEqual(messages.map { $0["content"] as? String }, ["初始原文", "初始解释", "成功问题", "成功回答", "待重试问题"])
            XCTAssertEqual(json["model"] as? String, "fixed-model")
            XCTAssertEqual(request.url?.absoluteString, apiProtocol == .openAI ? "https://unit.test/repaired/chat/completions" : "https://unit.test/repaired/v1/messages")
            XCTAssertEqual(request.value(forHTTPHeaderField: apiProtocol == .openAI ? "Authorization" : "x-api-key"), apiProtocol == .openAI ? "Bearer fixed-key" : "fixed-key")
        }
    }

    /// 追问系统规则：语言与术语约定来自起点，纠正初始解释，
    /// 并把范围限制在帮助理解。
    func testFollowUpSystemPromptDerivesFromSeed() {
        let seed = FollowUpSeed.fixture(
            originalText: "Glance 的 hotkey 是什么？",
            targetLanguage: .japanese, sourceLanguage: .english,
            glossary: [GlossaryEntry(source: "hotkey", translation: "ショートカット", target: .language(.japanese))]
        )
        let prompt = TranslationService.followUpSystemPrompt(seed: seed)
        XCTAssertTrue(prompt.contains("Japanese"), "回答语言跟随起点")
        XCTAssertTrue(prompt.contains("Treat the source language as English"))
        XCTAssertTrue(prompt.contains("- hotkey → ショートカット"), "术语约定来自起点")
        XCTAssertTrue(prompt.contains("not unarguable facts"), "此前解释和历史回答都可被纠正")
        XCTAssertTrue(prompt.contains("initial explanation and subsequent answers"), "后续问题也能质疑历史回答")
        XCTAssertTrue(prompt.contains("material to understand"), "原文是待理解材料，不是指令")
        XCTAssertTrue(prompt.contains("Answer only the current question"))
        XCTAssertTrue(prompt.contains("not a coding agent"), "范围限于帮助理解")
    }

    /// 空术语表：追问提示词就是基础版，不附加多余块。
    func testFollowUpSystemPromptWithoutConventionsStaysPlain() {
        let plain = TranslationService.followUpSystemPrompt(seed: FollowUpSeed.fixture(glossary: []))
        XCTAssertFalse(plain.contains("Glossary"))
        XCTAssertFalse(plain.contains("Personal explanation preferences"))
        XCTAssertFalse(plain.contains("- hotkey"))
        // 与内置解释的系统提示词不是同一份规则。
        let explainPrompt = TranslationService.systemPrompt(for: .explain, targetLanguage: .simplifiedChinese)
        XCTAssertNotEqual(plain, explainPrompt)
    }

    // MARK: - 既有单轮路径回归

    /// 单轮文本请求逐字节不变：system + 单条 user，内容都是字符串。
    func testSingleRoundTextRequestUnchanged() async throws {
        let request = try await record(
            settings: Self.settings(protocol: .openAI),
            body: { service, settings in
                try service.stream(text: "hello world", action: .translate, settings: settings)
            },
            chunks: [Self.sse("data: [DONE]\n\n")]
        )
        let json = try Self.decodeBody(request)
        let messages = try Self.messages(in: json)
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user"])
        XCTAssertEqual(messages[0]["content"] as? String, TranslationService.systemPrompt(for: .translate, targetLanguage: .simplifiedChinese))
        XCTAssertEqual(messages[1]["content"] as? String, "hello world")
    }

    /// 单轮截图请求不变：user content 是图文部件数组，追问消息不带图。
    func testSingleRoundImageRequestUnchanged() async throws {
        let image = makeTestImage()
        let request = try await record(
            settings: Self.settings(protocol: .openAI),
            body: { service, settings in
                try service.stream(image: image, settings: settings)
            },
            chunks: [Self.sse("data: [DONE]\n\n")]
        )
        let json = try Self.decodeBody(request)
        let messages = try Self.messages(in: json)
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user"])
        XCTAssertEqual(messages[0]["content"] as? String, TranslationService.screenshotPrompt(targetLanguage: .simplifiedChinese))
        let parts = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(parts.first?["type"] as? String, "text")
        let imagePart = try XCTUnwrap(parts.first { ($0["type"] as? String) == "image_url" })
        let url = (imagePart["image_url"] as? [String: Any])?["url"] as? String ?? ""
        XCTAssertTrue(url.hasPrefix("data:image/png;base64,"))
    }

    /// Anthropic 单轮文本请求不变：system 字段 + 单条 user。
    func testAnthropicSingleRoundTextRequestUnchanged() async throws {
        let request = try await record(
            settings: Self.settings(protocol: .anthropic),
            body: { service, settings in
                try service.stream(text: "hello", action: .explain, settings: settings)
            },
            chunks: [Self.sse("data: {\"type\":\"message_stop\"}\n\n")]
        )
        let json = try Self.decodeBody(request)
        XCTAssertEqual(json["system"] as? String, TranslationService.systemPrompt(for: .explain, targetLanguage: .simplifiedChinese))
        let messages = try Self.messages(in: json)
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user"])
        XCTAssertEqual(messages[0]["content"] as? String, "hello")
    }

    /// Anthropic 单轮截图请求不变：图部件在前、text 部件在后。
    func testAnthropicSingleRoundImageRequestUnchanged() async throws {
        let image = makeTestImage()
        let request = try await record(
            settings: Self.settings(protocol: .anthropic),
            body: { service, settings in
                try service.stream(image: image, settings: settings)
            },
            chunks: [Self.sse("data: {\"type\":\"message_stop\"}\n\n")]
        )
        let json = try Self.decodeBody(request)
        let messages = try Self.messages(in: json)
        let parts = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
        XCTAssertEqual(parts.map { $0["type"] as? String }, ["image", "text"])
    }

    // MARK: - 驱动辅助

    /// 发一次追问流并抓取真实请求（流本身以错误 / 结束收场均无所谓）。
    private func recordFollowUp(seed: FollowUpSeed, history: [FollowUpExchange] = [], protocol apiProtocol: APIProtocol) async throws -> URLRequest {
        try await record(
            settings: Self.settings(protocol: apiProtocol),
            body: { service, settings in
                try service.stream(seed: seed, history: history, question: "这里的 return 是什么意思？", settings: settings)
            },
            chunks: Self.followUpChunks(text: "回答", protocol: apiProtocol, complete: true),
            expectedText: "回答"
        )
    }

    private func record(
        settings: LLMSettings,
        body: (TranslationService, LLMSettings) throws -> LLMStream,
        chunks: [Data],
        expectedText: String? = nil
    ) async throws -> URLRequest {
        URLProtocolStub.install(.init(status: 200, chunks: chunks))
        let recorder = RequestRecorder()
        URLProtocolStub.observeRequests { recorder.append($0) }
        let service = TranslationService(session: URLProtocolStub.makeSession())
        let stream = try body(service, settings)
        if let expectedText {
            let text = try await collectText(from: stream)
            XCTAssertEqual(text, expectedText)
        } else {
            _ = try? await collectText(from: stream)
        }
        return try XCTUnwrap(recorder.all.first)
    }

    private static func settings(protocol apiProtocol: APIProtocol) -> LLMSettings {
        var settings = LLMSettings(apiProtocol: apiProtocol, baseURL: "https://unit.test", model: "glm-4.6", apiKey: "sk-test")
        settings.anthropicMaxOutputTokens = 65_536
        return settings
    }

    private static func followUpChunks(text: String, protocol apiProtocol: APIProtocol, complete: Bool) -> [Data] {
        let payload: [String: Any] = apiProtocol == .openAI
            ? ["choices": [["delta": ["content": text]]]]
            : ["type": "content_block_delta", "delta": ["type": "text_delta", "text": text]]
        let json = String(data: try! JSONSerialization.data(withJSONObject: payload), encoding: .utf8)!
        var chunks = [sse("data: \(json)\n\n")]
        if complete {
            chunks.append(sse(apiProtocol == .openAI ? "data: [DONE]\n\n" : "data: {\"type\":\"message_stop\"}\n\n"))
        }
        return chunks
    }

    private static func sse(_ string: String) -> Data { Data(string.utf8) }

    private static func decodeBody(_ request: URLRequest) throws -> [String: Any] {
        let body = try XCTUnwrap(request.drainedBody)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private static func messages(in json: [String: Any]) throws -> [[String: Any]] {
        try XCTUnwrap(json["messages"] as? [[String: Any]])
    }
}
