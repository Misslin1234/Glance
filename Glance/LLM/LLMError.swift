import Foundation

struct LLMError: LocalizedError, Equatable {
    enum TruncationReason: Equatable, Sendable {
        case maxTokens
        case contextWindowExceeded
    }

    enum Code: Equatable {
        case missingAPIKey
        case missingModel
        case invalidBaseURL(String)
        case insecureBaseURL(String)
        case outputCapacityUnavailable(detail: String? = nil)
        case invalidOutputCapacity
        case http(status: Int, message: String?)
        case provider(String)
        case network(String)
        case emptyTranslation
        case incompleteTranslation
        case truncated(TruncationReason = .maxTokens)
        case contentFiltered
        case refused(String? = nil)
        case thinkingOnly
        case unsupportedStopReason(String)
        case imageInputUnsupported(model: String, detail: String?)
    }

    let code: Code

    init(_ code: Code) { self.code = code }

    var errorDescription: String? { description(outputNoun: "译文") }

    func description(outputNoun: String) -> String {
        switch code {
        case .missingAPIKey:
            return "请先在「设置 → 翻译服务」填写 API Key"
        case .missingModel:
            return "请先在「设置 → 翻译服务」填写模型名称"
        case .invalidBaseURL(let raw):
            return "服务地址无效：\(raw)"
        case .insecureBaseURL:
            return ProviderBaseURLValidationError.insecureRemoteHTTP.message
        case .outputCapacityUnavailable(let detail):
            let reason = detail.map { "（\($0)）" } ?? ""
            return "无法读取此模型的最大输出容量\(reason)。请在「设置 → 翻译服务」检查服务地址与模型名称；若兼容服务不提供容量信息，请填写模型支持的最大输出 token 数，保存后重试。"
        case .invalidOutputCapacity:
            return "最大输出 token 数须为正整数，请在「设置 → 翻译服务」修正后重试。"
        case .http(let status, let message):
            let prefix = switch status {
            case 401, 403: "鉴权失败（HTTP \(status)），请检查 API Key"
            case 404: "接口不存在（HTTP 404），请检查服务地址与协议是否匹配"
            case 429: "请求过于频繁（HTTP 429），请稍后再试"
            case 500...599: "服务端错误（HTTP \(status)）"
            default: "请求失败（HTTP \(status)）"
            }
            return message.flatMap { $0.isEmpty ? nil : "\(prefix)：\($0)" } ?? prefix
        case .provider(let message):
            return "服务端返回错误：\(message)"
        case .network(let message):
            return message
        case .emptyTranslation:
            return "服务没有返回任何\(outputNoun)"
        case .incompleteTranslation:
            return "连接提前结束，\(outputNoun)可能不完整，请重试"
        case .truncated(.maxTokens):
            return "模型输出已达输出长度上限，未产生完整\(outputNoun)，请重试"
        case .truncated(.contextWindowExceeded):
            return "模型超出上下文窗口限制被截断，未产生完整\(outputNoun)，请重试"
        case .contentFiltered:
            return "模型输出被内容安全策略拦截，未产生完整\(outputNoun)，请重试"
        case .refused(let detail):
            if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return "模型拒绝了本次请求（\(detail)），未产生完整\(outputNoun)，请重试"
            }
            return "模型拒绝了本次请求，未产生完整\(outputNoun)，请重试"
        case .thinkingOnly:
            return "只返回思考内容，未产生\(outputNoun)"
        case .unsupportedStopReason(let reason):
            switch reason.lowercased() {
            case "tool_calls", "function_call", "tool_use", "server_tool_use", "mcp_tool_use":
                return "模型返回了不支持的工具调用（\(reason)），未产生完整\(outputNoun)，请重试"
            case "pause_turn", "pause":
                return "模型暂停了生成（\(reason)），未产生完整\(outputNoun)，请重试"
            default:
                return "模型因不支持的原因停止（\(reason)），未产生完整\(outputNoun)，请重试"
            }
        case .imageInputUnsupported(let model, let detail):
            let suffix = detail.flatMap { $0.isEmpty ? nil : "（\($0)）" } ?? ""
            return "当前模型 \(model) 不支持图片输入\(suffix)。请在「设置 → 翻译服务」更换支持视觉（多模态）的模型后重试"
        }
    }

    static func redactingAPIKey(_ apiKey: String, in message: String) -> String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = apiKey.isEmpty ? message : message.replacingOccurrences(of: apiKey, with: "[已隐藏凭证]")
        if !trimmed.isEmpty, trimmed != apiKey {
            result = result.replacingOccurrences(of: trimmed, with: "[已隐藏凭证]")
        }
        return result
    }

    static func indicatesImageUnsupported(_ message: String) -> Bool {
        let lowered = message.lowercased()
        let disqualifiers = [
            "too large", "maximum size", "max size", "exceed", "size limit",
            "invalid api key", "api key not valid", "incorrect api key", "unauthorized",
            "malformed", "invalid url", "过大", "太大", "超过限制", "密钥无效", "鉴权失败",
        ]
        guard !disqualifiers.contains(where: lowered.contains) else { return false }
        let directMarkers = [
            "image input", "image_url", "input_image", "image content", "vision", "multimodal", "multi-modal",
            "modality", "invalid content type", "不支持图片", "不支持图像", "图片输入", "图像输入", "多模态", "视觉",
        ]
        if directMarkers.contains(where: lowered.contains) { return true }
        let unsupported = ["not support", "unsupported", "不支持"]
        let visual = ["image", "picture", "photo", "media", "content part", "图片", "图像", "识图"]
        return unsupported.contains(where: lowered.contains) && visual.contains(where: lowered.contains)
    }
}

extension URLError {
    var readableMessage: String {
        switch code {
        case .timedOut: "连接超时，请检查网络或稍后重试"
        case .cannotFindHost, .cannotConnectToHost: "无法连接到服务器，请检查服务地址与网络"
        case .notConnectedToInternet: "网络未连接"
        case .dnsLookupFailed: "域名解析失败，请检查服务地址"
        case .networkConnectionLost: "网络连接中断"
        case .cancelled: "已取消"
        default: "网络错误：\(localizedDescription)"
        }
    }
}
