import XCTest
@testable import Glance

/// 追问会话（工单 #60 / #61）的公开行为入口：从提交、关窗等公开操作驱动，用可控流替身与
/// 可替换的严格设置来源观测请求与状态——打开不发请求、空白拒绝、起点快照、严格服务
/// 读取、窗口独立、流式与失败反馈。测试外部行为，不锁内部字段布局。
@MainActor
final class FollowUpSessionTests: XCTestCase {
    private var port: FollowUpStubPort!
    private var settings: StrictSettingsSource!
    private var session: FollowUpSession!

    override func setUp() async throws {
        try await super.setUp()
        port = FollowUpStubPort()
        settings = StrictSettingsSource()
        session = FollowUpSession(
            seed: FollowUpSeed.fixture(),
            port: port,
            settingsForProvider: { [settings] id in settings.settings(for: id) }
        )
    }

    override func tearDown() async throws {
        session?.close()
        try await super.tearDown()
    }

    // MARK: - 输入与草稿

    /// 打开与编辑草稿都不发请求：追问只在用户显式提交时请求。
    func testOpeningAndDraftingNeverRequest() {
        XCTAssertTrue(port.calls.isEmpty, "打开追问窗口不发请求")
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertFalse(session.isStreaming)
        XCTAssertNil(session.statusMessage)
        XCTAssertFalse(session.canSend, "空白草稿不能发送")

        session.draft = "   \n  "
        XCTAssertFalse(session.canSend, "纯空白不算问题")
        session.submit()
        XCTAssertTrue(port.calls.isEmpty, "编辑草稿不触发请求")
    }

    /// 空白问题拒绝且保留草稿：不产生无意义请求。
    func testBlankQuestionIsRejectedAndDraftKept() {
        session.draft = "  \n "
        session.submit()
        XCTAssertEqual(session.draft, "  \n ", "空白问题保留草稿")
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertTrue(port.calls.isEmpty)
        XCTAssertNil(session.statusMessage, "空白问题不需要解释原因")
    }

    func testDraftEditingClearsOldRefusalButImmediateSubmissionKeepsNewRefusal() {
        session.draft = String(repeating: "问", count: FollowUpBudget.questionCharacters + 1)
        session.submit()
        XCTAssertNotNil(session.statusMessage)
        session.draft = "改短的问题"
        XCTAssertNil(session.statusMessage, "编辑立即清理旧拒绝，不等待视图更新")
        session.draft = String(repeating: "新", count: FollowUpBudget.questionCharacters + 1)
        session.submit()
        XCTAssertTrue(session.statusMessage?.contains("30000") == true, "紧接编辑的新拒绝不能被晚到的草稿通知清掉")
        XCTAssertTrue(port.calls.isEmpty)
    }

    // MARK: - 请求内容

    func testLongSeedAndSuccessfulHistoryRemainCompleteAcrossQuestions() async {
        let seed = FollowUpSeed.fixture(
            originalText: "hotkey\ne\u{301} 👨‍👩‍👧‍👦\n" + String(repeating: "文", count: 30_000),
            initialExplanation: String(repeating: "解释", count: 15_000),
            sourceLanguage: .english
        )
        let longSession = FollowUpSession(seed: seed, port: port, settingsForProvider: { _ in .ready(LLMSettings(apiKey: "k")) })
        defer { longSession.close() }
        let questions = [String(repeating: "问", count: 30_000), "继续问"]
        for (index, question) in questions.enumerated() {
            longSession.draft = question
            longSession.submit()
            await waitUntil { longSession.turns.count == index + 1 && longSession.turns.last?.isDone == true }
            XCTAssertNil(longSession.statusMessage)
            XCTAssertEqual(longSession.draft, "")
            XCTAssertEqual(port.calls.last?.seed, seed)
            XCTAssertEqual(port.calls.last?.question, question)
        }
        XCTAssertEqual(port.calls.count, 2)
        XCTAssertEqual(port.calls.last?.history, [FollowUpExchange(question: questions[0], answer: "回答")])
        XCTAssertEqual(longSession.turns.map(\.question), questions)
    }

    func testQuestionBudgetUsesSwiftCharactersAndKeepsRejectedDraft() async {
        let character = "👨‍👩‍👧‍👦"
        session.draft = String(repeating: character, count: FollowUpBudget.questionCharacters + 1)
        let rejected = session.draft
        session.submit()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(session.draft, rejected)
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertTrue(port.calls.isEmpty)
        XCTAssertTrue(session.statusMessage?.contains("30000") == true)

        session.draft = String(repeating: character, count: 30_000)
        session.submit()
        await waitUntil { session.turns.last?.isDone == true }
        XCTAssertEqual(port.calls.last?.question, String(repeating: character, count: 30_000))
        XCTAssertEqual(session.draft, "")
        XCTAssertNil(session.statusMessage)
    }

    /// 首个请求只带追问起点与当前问题：原文、初始解释、结果身份按值交接，
    /// 第一轮尚无早先成功问答。
    func testFirstSubmissionCarriesSeedAndQuestionOnly() async throws {
        session.draft = "这里的 return 是什么意思？"
        session.submit()
        await waitUntil { session.turns.first?.isDone == true }

        let call = try XCTUnwrap(port.calls.first)
        XCTAssertEqual(call.seed, session.seed, "起点按值交接，不引用译文会话")
        XCTAssertEqual(call.question, "这里的 return 是什么意思？")
        XCTAssertTrue(call.history.isEmpty)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertEqual(session.draft, "", "提交后清空草稿")
        XCTAssertEqual(settings.requestedIDs, [session.seed.providerProfileID])
    }

    /// 第二、第三轮准确带上此前成功问答；起点只交接一份，不并入历史。
    func testSecondAndThirdQuestionsCarrySuccessfulHistory() async throws {
        port.behaviors = [.deltas(["返回数字 1。"]), .deltas(["例如调用 f()。"]), .deltas(["是的。"])]
        for (index, question) in ["return 做什么？", "举个例子", "你刚才说的是 f() 吗？"].enumerated() {
            session.draft = question
            session.submit()
            await waitUntil { session.turns.count == index + 1 && session.turns[index].isDone }
        }

        XCTAssertEqual(port.calls.count, 3)
        XCTAssertEqual(port.calls[0].history, [])
        XCTAssertEqual(port.calls[1].history, [FollowUpExchange(question: "return 做什么？", answer: "返回数字 1。")])
        XCTAssertEqual(port.calls[2].history, [
            FollowUpExchange(question: "return 做什么？", answer: "返回数字 1。"),
            FollowUpExchange(question: "举个例子", answer: "例如调用 f()。"),
        ])
        XCTAssertEqual(port.calls.map(\.seed), [session.seed, session.seed, session.seed])
        XCTAssertEqual(session.turns.map(\.answer), ["返回数字 1。", "例如调用 f()。", "是的。"])
    }

    /// 增量依序进入回答，正常完整才算成功。
    func testDeltasStreamIntoAnswerAndCompleteSetsDone() async throws {
        port.behaviors = [.deltas(["第", "一", "步"])]
        session.draft = "举个例子"
        session.submit()
        await waitUntil { session.turns.first?.isDone == true }

        let turn = try XCTUnwrap(session.turns.first)
        XCTAssertEqual(turn.answer, "第一步")
        XCTAssertEqual(turn.question, "举个例子")
        XCTAssertTrue(turn.isDone)
        XCTAssertNil(turn.failureMessage)
    }

    /// 增量合并窗口：窗口内的增量攒进缓冲，时段内不逐 token 写入可见回答，
    /// 终态冲刷后一次落全（50 毫秒纪律可注入大值观测）。
    func testDeltaMergeWindowBuffersUntilFlush() async {
        port.behaviors = [.deltaThenHold("半")]
        let merged = makeSession(deltaFlushInterval: 3600)
        defer { merged.close() }
        merged.draft = "说简单点"
        merged.submit()
        await waitUntil { port.deliveredFirstDelta }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(merged.turns.first?.answer, "", "合并窗口内不逐增量写入可见回答")

        port.release()
        await waitUntil { merged.turns.first?.isDone == true }
        XCTAssertEqual(merged.turns.first?.answer, "半", "终态冲刷缓存")
    }

    func testThinkingSignalBeforeFirstDeltaMarksTurnThinkingAndClearsOnFirstAnswerDelta() async throws {
        port.behaviors = [.thinkingThenHold("正式回答")]
        session.draft = "为什么？"
        session.submit()
        await waitUntil { session.turns.first?.isThinking == true }

        let thinkingTurn = try XCTUnwrap(session.turns.first)
        XCTAssertTrue(thinkingTurn.isStreaming)
        XCTAssertTrue(thinkingTurn.isThinking, "收到思考信号后首字到达前应标记为思考等待态")
        XCTAssertEqual(thinkingTurn.answer, "")

        port.release()
        await waitUntil { session.turns.first?.isDone == true }
        let completedTurn = try XCTUnwrap(session.turns.first)
        XCTAssertFalse(completedTurn.isThinking, "正文到达并完成后应清除思考标记")
        XCTAssertEqual(completedTurn.answer, "正式回答")
    }

    // MARK: - 失败与未完成

    /// 空回答：正常结束但内容为空，标为失败并说明原因。
    func testEmptyAnswerMarksTurnFailed() async {
        port.behaviors = [.empty]
        session.draft = "举个例子"
        session.submit()
        await waitUntil { session.turns.first?.failureMessage != nil }
        XCTAssertEqual(session.turns.first?.failureMessage, "服务没有返回任何回答，请重试")
        XCTAssertFalse(session.isStreaming)
    }

    /// 断流 / 请求错误：保留已生成部分并给出可读原因。
    func testStreamErrorMarksTurnFailedWithReadableMessage() async {
        port.behaviors = [.fail("网络未连接")]
        session.draft = "再讲一步"
        session.submit()
        await waitUntil { session.turns.first?.failureMessage != nil }
        XCTAssertEqual(session.turns.first?.failureMessage, "网络未连接")
        XCTAssertEqual(session.turns.first?.answer, "")
    }

    /// 断流发生在合并窗口内：已收到但尚未显示的文字也必须保留。
    func testStreamErrorRetainsBufferedAnswer() async {
        port.behaviors = [.deltasThenFail(["第一步", "，先检查配置"], "连接中断")]
        let buffered = makeSession(deltaFlushInterval: 3600)
        defer { buffered.close() }
        buffered.draft = "再讲一步"
        buffered.submit()
        await waitUntil { buffered.turns.first?.failureMessage != nil }

        XCTAssertEqual(buffered.turns.first?.answer, "第一步，先检查配置")
        XCTAssertEqual(buffered.turns.first?.failureMessage, "连接中断")
        XCTAssertFalse(buffered.isStreaming)
    }

    /// 停滞看门狗也走保留回答的收尾，不能丢掉仍在合并缓冲里的增量。
    func testStallFailureRetainsBufferedAnswer() async {
        port.behaviors = [.deltaThenHold("已经收到的回答")]
        let stalled = makeSession(deltaFlushInterval: 3600, stallTimeout: 0.3)
        defer {
            port.release()
            stalled.close()
        }
        stalled.draft = "解释一下"
        stalled.submit()
        await waitUntil { stalled.turns.first?.failureMessage != nil }

        XCTAssertEqual(stalled.turns.first?.answer, "已经收到的回答")
        XCTAssertTrue(stalled.turns.first?.failureMessage?.contains("追问服务未响应") == true)
        XCTAssertFalse(stalled.isStreaming)
        port.release()
        port.behaviors = [.deltas(["新的完整回答"])]
        stalled.draft = "换个问题"
        stalled.submit()
        await waitUntil { stalled.turns.last?.isDone == true }
        XCTAssertEqual(port.calls.last?.history, [], "停滞残留不进入下个问题的历史")
    }

    /// 失败不阻塞下一个问题：可直接发送另一个问题。
    func testFailureDoesNotBlockNextQuestion() async {
        port.behaviors = [.fail("网络未连接"), .deltas(["这是回答"])]
        session.draft = "第一个问题"
        session.submit()
        await waitUntil { session.turns.first?.failureMessage != nil }

        session.draft = "第二个问题"
        XCTAssertTrue(session.canSend, "失败后仍可提交新问题")
        session.submit()
        await waitUntil { session.turns.count == 2 && session.turns[1].isDone }
        XCTAssertEqual(port.calls.map(\.question), ["第一个问题", "第二个问题"])
        XCTAssertEqual(session.turns[1].answer, "这是回答")
    }

    /// 错误、空白和断流残留仍可见，但换一个问题只使用成功问答。
    func testNewQuestionSkipsUnsuccessfulExchangesButKeepsSuccessfulOnes() async {
        for failure in [FollowUpStubPort.Behavior.fail("网络未连接"), .empty, .deltas([" \n "]), .deltasThenFail(["半截回答"], "连接中断")] {
            let localPort = FollowUpStubPort()
            localPort.behaviors = [.deltas(["完整回答一"]), failure, .deltas(["完整回答二"]), .deltas(["完整回答三"])]
            let localSession = FollowUpSession(seed: .fixture(), port: localPort, settingsForProvider: { _ in .ready(LLMSettings(apiKey: "k")) })
            defer { localSession.close() }
            for (index, question) in ["成功问题一", "失败问题", "换一个问题", "继续追问"].enumerated() {
                localSession.draft = question
                localSession.submit()
                await waitUntil { localSession.turns.count == index + 1 && !localSession.isStreaming }
            }
            let successful = [FollowUpExchange(question: "成功问题一", answer: "完整回答一")]
            XCTAssertEqual(localPort.calls[2].history, successful)
            XCTAssertEqual(localPort.calls[3].history, successful + [FollowUpExchange(question: "换一个问题", answer: "完整回答二")])
            XCTAssertEqual(localSession.turns.count, 4, "失败问答仍留在可见内容中")
            XCTAssertNotNil(localSession.turns[1].failureMessage)
        }
    }

    /// 停滞超时：无增量的流不会永久挂着，标为失败可继续提问。
    func testStallTimeoutMarksTurnFailed() async {
        port.behaviors = [.hang]
        let stalled = makeSession(stallTimeout: 0.3)
        defer { stalled.close() }
        stalled.draft = "还在吗"
        stalled.submit()
        await waitUntil { stalled.turns.first?.failureMessage != nil }
        XCTAssertTrue(stalled.turns.first?.failureMessage?.contains("追问服务未响应") == true)
    }

    /// 关窗取消并作废：迟到增量不再写入当前会话。
    func testCloseCancelsRequestAndLateDeltaIsDropped() async {
        port.behaviors = [.delayed("迟到的回答", .milliseconds(200))]
        session.draft = "关窗前的问题"
        session.submit()
        await waitUntil { port.calls.count == 1 }
        session.close()
        XCTAssertTrue(session.turns.isEmpty, "关窗清除问答与草稿")
        XCTAssertEqual(session.draft, "")

        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(session.turns.isEmpty, "迟到增量比对不上请求身份，全部作废")
        XCTAssertFalse(session.isStreaming)
        XCTAssertTrue(port.hangTerminations == 0)
    }

    /// 生成中不排队：发送禁用、不新增问答，草稿可继续编辑。
    func testSecondSubmissionWhileStreamingDoesNotQueue() async {
        port.behaviors = [.hang]
        session.draft = "第一个问题"
        session.submit()
        await waitUntil { session.isStreaming }
        XCTAssertFalse(session.canSend)

        session.draft = "第二个问题"
        session.submit()
        XCTAssertEqual(session.turns.count, 1, "生成中提交不排队、不新增问答")
        await waitUntil { port.calls.count == 1 }
        XCTAssertEqual(port.calls.count, 1, "只发出一个请求")
    }

    /// 停止保留已生成内容与草稿；原位重试只替换回答、保留同一问题身份。
    func testStopThenRetryReplacesResidualUsingLatestSettingsAndSuccessfulHistory() async throws {
        port.behaviors = [.deltas(["完整回答"]), .deltaThenHold("半截回答"), .deltas(["重试回答"])]
        let buffered = makeSession()
        defer { port.release(); buffered.close() }
        buffered.draft = "成功问题"
        buffered.submit()
        await waitUntil { buffered.turns.first?.isDone == true }
        buffered.draft = "待重试问题"
        buffered.submit()
        await waitUntil { buffered.turns.last?.answer == "半截回答" }
        buffered.draft = "下一条草稿"
        let turnID = try XCTUnwrap(buffered.turns.last?.id)
        buffered.stop()
        XCTAssertEqual(buffered.turns.last?.answer, "半截回答")
        XCTAssertEqual(buffered.turns.last?.status, .stopped)
        XCTAssertTrue(buffered.turns.last?.canCopyAnswer == true)
        XCTAssertTrue(buffered.canRetry(turnID: turnID))
        XCTAssertEqual(buffered.draft, "下一条草稿")

        let repaired = LLMSettings(apiProtocol: .anthropic, baseURL: "https://unit.test/repaired", model: "repaired", apiKey: "new-key")
        settings.result = .ready(repaired)
        buffered.retry(turnID: turnID)
        buffered.retry(turnID: turnID) // 生成中不重试、不排队。
        await waitUntil { buffered.turns.last?.isDone == true }
        XCTAssertEqual(buffered.turns.count, 2)
        XCTAssertEqual(buffered.turns.last?.id, turnID)
        XCTAssertEqual(buffered.turns.last?.answer, "重试回答")
        XCTAssertEqual(buffered.draft, "下一条草稿")
        XCTAssertEqual(port.calls.count, 3)
        XCTAssertEqual(port.calls.last?.settings, repaired)
        XCTAssertEqual(port.calls.last?.question, "待重试问题")
        XCTAssertEqual(port.calls.last?.history, [FollowUpExchange(question: "成功问题", answer: "完整回答")])
        XCTAssertFalse(buffered.canRetry(turnID: turnID))
    }

    // MARK: - 服务身份（严格读取）

    /// 每次发问按起点固定的服务身份现读最新已保存配置，固定为本次请求快照。
    func testSettingsAreReadForTheSeedServiceOnEverySubmission() async {
        var latest = LLMSettings(apiKey: "first-key")
        latest.model = "model-first"
        latest.baseURL = "https://unit.test/first"
        settings.result = .ready(latest)
        session.draft = "第一个问题"
        session.submit()
        await waitUntil { session.turns.first?.isDone == true }
        XCTAssertEqual(port.calls.first?.settings.apiKey, "first-key")
        XCTAssertEqual(port.calls.first?.settings.model, "model-first")

        var updated = LLMSettings(apiKey: "second-key")
        updated.model = "model-second"
        updated.baseURL = "https://unit.test/second"
        settings.result = .ready(updated)
        session.draft = "第二个问题"
        session.submit()
        await waitUntil { session.turns.count == 2 && session.turns[1].isDone }
        XCTAssertEqual(port.calls.last?.settings.apiKey, "second-key", "下一次发问读到改好的配置")
        XCTAssertEqual(port.calls.last?.settings.model, "model-second")
        XCTAssertEqual(settings.requestedIDs, [session.seed.providerProfileID, session.seed.providerProfileID])
    }

    /// 服务已删除：说明原因、不发请求、不回退默认服务。
    func testDeletedServiceRefusesWithReasonAndNoFallback() async {
        settings.result = .serviceUnavailable
        session.draft = "举个例子"
        session.submit()
        XCTAssertTrue(port.calls.isEmpty, "服务删除不发请求")
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertEqual(session.draft, "举个例子", "草稿保留")
        XCTAssertEqual(
            session.statusMessage,
            "原服务「\(session.seed.providerProfileName)」已删除，请重新生成初始解释后继续问。"
        )
        session.dismissStatusMessage()
        XCTAssertNil(session.statusMessage, "继续编辑草稿后旧提示不残留")
    }

    /// 连接不完整：说明原因、不发请求、不悄悄切换服务。
    func testIncompleteConnectionRefusesWithReasonAndNoFallback() async {
        settings.result = .connectionIncomplete
        session.draft = "举个例子"
        session.submit()
        XCTAssertTrue(port.calls.isEmpty)
        XCTAssertEqual(
            session.statusMessage,
            "服务「\(session.seed.providerProfileName)」连接不完整，请补齐服务地址、模型或 API Key 后重试。"
        )

        // 修好后下一次发问生效，无需重开窗口。
        settings.result = .ready(LLMSettings(apiKey: "k"))
        session.submit()
        await waitUntil { session.turns.first?.isDone == true }
        XCTAssertEqual(port.calls.count, 1)
        XCTAssertNil(session.statusMessage, "成功后清除服务不可用提示")
    }

    /// 回答语言与术语约定按起点固定：设置里的全局倾向改变也不覆盖起点。
    func testConventionsComeFromSeedNotCurrentSettings() async {
        var snapshot = LLMSettings(apiKey: "k")
        snapshot.targetLanguage = .english
        snapshot.glossary = []
        settings.result = .ready(snapshot)
        session.draft = "这个例子看不懂"
        session.submit()
        await waitUntil { session.turns.first?.isDone == true }

        XCTAssertEqual(session.seed.targetLanguage, .simplifiedChinese, "回答语言跟随起点")
        XCTAssertEqual(session.seed.glossary.map(\.source), ["hotkey"])
        XCTAssertEqual(port.calls.first?.seed.targetLanguage, .simplifiedChinese, "交接给端口的是起点快照")
        XCTAssertEqual(port.calls.first?.seed.glossary.map(\.source), ["hotkey"])
    }

    /// 两个追问会话各自独立：同时生成互不取消，关掉一个不影响另一个。
    func testTwoSessionsAreIndependent() async {
        port.behaviors = [.hang, .hang]
        let other = makeSession(seed: .fixture(originalText: "另一段原文", initialExplanation: "另一段解释"))
        defer { other.close() }
        session.draft = "第一个会话的问题"
        session.submit()
        other.draft = "第二个会话的问题"
        other.submit()
        await waitUntil { port.calls.count == 2 }
        XCTAssertTrue(session.isStreaming)
        XCTAssertTrue(other.isStreaming)
        XCTAssertEqual(session.seed.originalText, "def f():\n    return 1")
        XCTAssertEqual(other.seed.originalText, "另一段原文")

        session.close()
        await waitUntil { other.isStreaming }
        XCTAssertTrue(other.turns.first?.isStreaming == true, "关掉一个会话不影响另一个")
        other.close()
    }

    /// 交错生成时只携带各自历史；另一窗口完成和关闭都不取消当前窗口的回答。
    func testInterleavedSessionsKeepTheirOwnSuccessfulHistory() async {
        port.behaviors = [.deltas(["甲回答一"]), .deltas(["乙回答一"]), .deltaThenHold("甲回答二"), .deltas(["乙回答二"]), .deltas(["甲回答三"])]
        let other = makeSession(seed: .fixture(originalText: "乙原文", initialExplanation: "乙解释"))
        defer { other.close() }
        session.draft = "甲问题一"
        session.submit()
        await waitUntil { session.turns.first?.isDone == true }
        other.draft = "乙问题一"
        other.submit()
        await waitUntil { other.turns.first?.isDone == true }

        session.draft = "甲问题二"
        session.submit()
        await waitUntil { port.deliveredFirstDelta }
        other.draft = "乙问题二"
        other.submit()
        await waitUntil { other.turns.last?.isDone == true }
        XCTAssertEqual(port.calls[2].history, [FollowUpExchange(question: "甲问题一", answer: "甲回答一")])
        XCTAssertEqual(port.calls[3].history, [FollowUpExchange(question: "乙问题一", answer: "乙回答一")])
        XCTAssertEqual(port.calls[2].seed.originalText, "def f():\n    return 1")
        XCTAssertEqual(port.calls[3].seed.originalText, "乙原文")

        other.close()
        XCTAssertTrue(session.isStreaming)
        XCTAssertEqual(session.turns.first?.answer, "甲回答一")
        port.release()
        await waitUntil { session.turns.last?.isDone == true }
        session.draft = "甲问题三"
        session.submit()
        await waitUntil { session.turns.count == 3 && session.turns.last?.isDone == true }
        XCTAssertEqual(port.calls[4].history, [
            FollowUpExchange(question: "甲问题一", answer: "甲回答一"),
            FollowUpExchange(question: "甲问题二", answer: "甲回答二"),
        ])
        XCTAssertTrue(other.turns.isEmpty)
    }

    /// 提交即固定配置、问题与历史：生成中可改草稿和设置，只有下次提交读取新连接。
    func testSubmissionFreezesRequestWhileDraftAndSavedConnectionChange() async throws {
        port.behaviors = [.deltas(["回答一"]), .deltaThenHold("回答二"), .deltas(["回答三"])]
        var originalSeed = FollowUpSeed.fixture(
            originalText: "hotkey 的含义", initialExplanation: "它是快捷键。",
            targetLanguage: .japanese, sourceLanguage: .english,
            glossary: [GlossaryEntry(source: "hotkey", translation: "ショートカット", target: .language(.japanese))]
        )
        let fixedSeed = originalSeed
        let fixed = makeSession(seed: originalSeed)
        defer { fixed.close() }
        fixed.draft = "问题一"
        fixed.submit()
        await waitUntil { fixed.turns.first?.isDone == true }

        let previousSettings = LLMSettings(apiProtocol: .openAI, baseURL: "https://unit.test/old", model: "old-model", apiKey: "old-key")
        settings.result = .ready(previousSettings)
        fixed.draft = "问题二"
        fixed.submit()
        var updated = LLMSettings(apiProtocol: .anthropic, baseURL: "https://unit.test/new", model: "new-model", apiKey: "new-key")
        updated.targetLanguage = .english
        updated.sourceLanguage = .korean
        updated.glossary = []
        settings.result = .ready(updated)
        originalSeed.initialExplanation = "改过的解释"
        originalSeed.targetLanguage = .english
        originalSeed.providerProfileID = UUID()
        fixed.draft = "下一条草稿"
        fixed.submit()
        await waitUntil { port.deliveredFirstDelta }

        let active = try XCTUnwrap(port.calls.last)
        XCTAssertEqual(active.settings, previousSettings, "任务实际开始前的设置修改也不污染已提交请求")
        XCTAssertEqual(active.seed, fixedSeed)
        XCTAssertEqual(active.question, "问题二")
        XCTAssertEqual(active.history, [FollowUpExchange(question: "问题一", answer: "回答一")])
        XCTAssertEqual(port.calls.count, 2, "生成中不新增请求或排队")
        XCTAssertEqual(fixed.draft, "下一条草稿")
        port.release()
        await waitUntil { fixed.turns.last?.isDone == true }
        XCTAssertEqual(port.calls.count, 2, "完成后不自动补发草稿")
        fixed.submit()
        await waitUntil { fixed.turns.count == 3 && fixed.turns.last?.isDone == true }
        let next = try XCTUnwrap(port.calls.last)
        XCTAssertEqual(next.settings, updated)
        XCTAssertEqual(next.seed, fixedSeed, "连接更新不更改会话的语言、术语、源语言纠正与服务身份")
        XCTAssertEqual(next.question, "下一条草稿")
        XCTAssertEqual(next.history, [FollowUpExchange(question: "问题一", answer: "回答一"), FollowUpExchange(question: "问题二", answer: "回答二")])
        XCTAssertEqual(settings.requestedIDs, [fixedSeed.providerProfileID, fixedSeed.providerProfileID, fixedSeed.providerProfileID])
    }

    private func makeSession(
        seed: FollowUpSeed = .fixture(),
        deltaFlushInterval: TimeInterval = 0,
        stallTimeout: TimeInterval = FollowUpSession.standardStallTimeout
    ) -> FollowUpSession {
        FollowUpSession(
            seed: seed,
            port: port,
            settingsForProvider: { [settings] id in settings.settings(for: id) },
            deltaFlushInterval: deltaFlushInterval,
            stallTimeout: stallTimeout
        )
    }
}

// MARK: - 测试替身与夹具

/// 追问会话的端口替身：按调用次序取用预设行为（最后一个重复），记录每次调用的
/// 起点、成功历史、问题与连接快照；支持首个增量后挂起与延时增量以观测合并、迟到与取消。
private final class FollowUpStubPort: FollowUpPort, @unchecked Sendable {
    enum Behavior: Sendable {
        case deltas([String])
        /// 正常结束但零增量（对应空回答）。
        case empty
        case fail(String)
        case deltasThenFail([String], String)
        /// 永不产出增量：只能被取消。
        case hang
        /// 产出首个增量后挂起，等 `release()` 再结束。
        case deltaThenHold(String)
        /// 先发出思考信号并挂起，等 `release()` 再产出回答并结束。
        case thinkingThenHold(String)
        /// 延时产出增量（观测迟到写入与取消）。
        case delayed(String, Duration)
    }

    private let lock = NSLock()
    private var records: [(seed: FollowUpSeed, history: [FollowUpExchange], question: String, settings: LLMSettings)] = []
    private var hangTerminationCount = 0
    private var firstDeltaDelivered = false
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    var behaviors: [Behavior] = [.deltas(["回答"])]

    var calls: [(seed: FollowUpSeed, history: [FollowUpExchange], question: String, settings: LLMSettings)] {
        lock.lock(); defer { lock.unlock() }
        return records
    }

    var hangTerminations: Int {
        lock.lock(); defer { lock.unlock() }
        return hangTerminationCount
    }

    var deliveredFirstDelta: Bool {
        lock.lock(); defer { lock.unlock() }
        return firstDeltaDelivered
    }

    func release() {
        let continuation = releaseContinuation
        releaseContinuation = nil
        continuation?.resume()
    }

    func stream(seed: FollowUpSeed, history: [FollowUpExchange], question: String, settings: LLMSettings) throws -> LLMStream {
        lock.lock()
        records.append((seed, history, question, settings))
        let behaviors = behaviors
        let behavior = behaviors[min(records.count - 1, behaviors.count - 1)]
        lock.unlock()
        return LLMStream { continuation in
            let task = Task { @MainActor in
                switch behavior {
                case .deltas(let parts):
                    for part in parts { continuation.yield(.text(part)) }
                    continuation.finish()
                case .empty:
                    continuation.finish()
                case .fail(let message):
                    continuation.finish(throwing: LLMError(.network(message)))
                case .deltasThenFail(let parts, let message):
                    for part in parts { continuation.yield(.text(part)) }
                    continuation.finish(throwing: LLMError(.network(message)))
                case .hang:
                    break
                case .deltaThenHold(let text):
                    lock.withLock { firstDeltaDelivered = true }
                    continuation.yield(.text(text))
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        lock.withLock { releaseContinuation = cont }
                    }
                    continuation.finish()
                case .thinkingThenHold(let text):
                    continuation.yield(.thinking)
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        lock.withLock { releaseContinuation = cont }
                    }
                    lock.withLock { firstDeltaDelivered = true }
                    continuation.yield(.text(text))
                    continuation.finish()
                case .delayed(let text, let delay):
                    try? await Task.sleep(for: delay)
                    continuation.yield(.text(text))
                    continuation.finish()
                }
            }
            continuation.onTermination = { [weak self] _ in
                task.cancel()
                if case .hang = behavior { self?.recordHangTermination() }
            }
        }
    }

    private func recordHangTermination() {
        lock.lock(); defer { lock.unlock() }
        hangTerminationCount += 1
    }
}

/// 严格设置来源替身：可整体替换读取结果，并记录每次按哪个服务身份读取。
@MainActor
private final class StrictSettingsSource {
    var result: StrictProviderSettings = .ready(LLMSettings(apiKey: "test-key"))
    private(set) var requestedIDs: [UUID?] = []

    func settings(for profileID: UUID?) -> StrictProviderSettings {
        requestedIDs.append(profileID)
        return result
    }
}

extension FollowUpSeed {
    /// 会话测试的标准起点：原文、初始解释、服务身份与解释约定齐全，不含 API Key。
    static func fixture(
        resultID: UUID = UUID(),
        originalText: String = "def f():\n    return 1",
        initialExplanation: String = "f 是一个函数，调用后返回数字 1。",
        targetLanguage: TargetLanguage = .simplifiedChinese,
        sourceLanguage: SourceLanguage? = nil,
        providerProfileID: UUID? = UUID(),
        providerProfileName: String = "日常解释",
        glossary: [GlossaryEntry] = [GlossaryEntry(source: "hotkey", translation: "快捷键")]
    ) -> FollowUpSeed {
        FollowUpSeed(
            resultID: resultID,
            originalText: originalText,
            initialExplanation: initialExplanation,
            targetLanguage: targetLanguage,
            sourceLanguage: sourceLanguage,
            providerProfileID: providerProfileID,
            providerProfileName: providerProfileName,
            glossary: glossary
        )
    }
}
