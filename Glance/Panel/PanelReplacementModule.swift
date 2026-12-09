import Foundation
import Observation

/// 替换原文的面板事实与反馈，归创建它的面板；同面板重发不重建。
@MainActor
@Observable
final class PanelReplacementState {
    fileprivate let captured: CapturedText?
    fileprivate let access: ClipboardLoanAccess
    fileprivate var isActive = true
    fileprivate(set) var isWorking = false
    fileprivate(set) var isReplaced = false
    fileprivate(set) var isReplacementVerified = true
    fileprivate(set) var showsSuccess = false
    fileprivate(set) var errorMessage: String?
    fileprivate var successTask: Task<Void, Never>?

    init(captured: CapturedText? = nil, access: ClipboardLoanAccess = .shared) {
        self.captured = captured
        self.access = access
    }

    var canReplaceOriginal: Bool { captured?.isReplaceable == true }

    var status: PanelReplacementStatus {
        if isWorking { return .working }
        if isReplaced { return .replaced(showsSuccess: showsSuccess, verified: isReplacementVerified) }
        return .idle
    }

    /// 新面板只看到共享占用，不继承旧面板的成功或失败。
    var busyMessage: String? { access.busyMessage }
}

/// 替换原文 module：准入、异步归属、共享借用占用与反馈收尾在同一处。
/// 执行 seam 的生产 adapter 是 TextReplacer，测试 adapter 可暂停并放行结果。
@MainActor
final class PanelReplacementModule {
    typealias Execute = @MainActor (CapturedText, String) async -> Result<ReplacementOutcome, ReplacementFailure>
    private let access: ClipboardLoanAccess
    private let execute: Execute
    private let successDuration: Duration

    init(
        access: ClipboardLoanAccess = .shared,
        successDuration: Duration = .seconds(1.5),
        execute: @escaping Execute
    ) {
        self.access = access
        self.successDuration = successDuration
        self.execute = execute
    }

    func makeState(entry: PanelEntry) -> PanelReplacementState {
        let captured: CapturedText? = if case .text(let text, action: _) = entry { text } else { nil }
        return PanelReplacementState(captured: captured, access: access)
    }

    /// 同步立起占用，再启动任务：下一次点击或强制取词不能抢进任务启动间隙。
    @discardableResult
    func replace(phase: TranslationSession.Phase, state: PanelReplacementState) -> Bool {
        guard state.isActive, state.access === access,
              !state.isWorking, !state.isReplaced,
              let captured = state.captured,
              PanelPresentation.canReplaceOriginal(phase: phase, canReplaceSource: state.canReplaceOriginal),
              phase.original == captured.text else { return false }
        guard let ticket = access.acquire(.replacement) else { return false }
        state.isWorking = true
        state.showsSuccess = false
        state.errorMessage = nil
        let execute = execute
        let access = access
        let successDuration = successDuration
        Task { [weak state] in
            // 不因面板失效取消执行：TextReplacer 返回时已按借用纪律收尾。
            let result = await execute(captured, phase.translation)
            access.release(ticket)
            guard let state, state.isActive else { return }
            state.isWorking = false
            switch result {
            case .success(let outcome):
                state.isReplaced = true
                state.isReplacementVerified = outcome == .verified
                state.showsSuccess = true
                state.successTask = Task { [weak state] in
                    do { try await Task.sleep(for: successDuration) } catch { return }
                    guard let state, state.isActive else { return }
                    state.showsSuccess = false
                }
            case .failure(let failure):
                state.errorMessage = failure.message
            }
        }
        return true
    }

    func clearError(_ state: PanelReplacementState) {
        guard state.isActive else { return }
        state.errorMessage = nil
    }

    /// 关闭仅撤反馈归属，实际粘贴与借用收尾继续；旧闭包不能再次发起替换。
    func dismiss(_ state: PanelReplacementState) {
        state.isActive = false
        state.successTask?.cancel()
        state.successTask = nil
    }
}
