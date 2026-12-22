import Foundation

/// A redirect must not re-send the analysis, photos, or custom authentication headers.
private final class AINoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum AIHTTPClient {
    private typealias Object = [String: Any]

    static func analyze(_ prompt: String, frames: [AIFrame], provider: AIProvider,
                        config: AIConfiguration, key: String) async throws -> String {
        let request = try makeRequest(prompt, frames: frames, provider: provider, config: config, key: key)
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        settings.urlCache = nil
        settings.timeoutIntervalForResource = 240
        let session = URLSession(configuration: settings)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: AINoRedirect())
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw AIConnectionError("服务未返回 HTTP 响应。") }
        return try parse(data, provider: provider, status: http.statusCode)
    }

    static func makeRequest(_ prompt: String, frames: [AIFrame], provider: AIProvider,
                            config: AIConfiguration, key: String) throws -> URLRequest {
        let config = try config.validated(for: provider)
        let suffix: String
        let headers: [String: String]
        let body: Object
        switch provider {
        case .codex:
            throw AIConnectionError("Codex 需要从本机命令行调用。")
        case .chatGPT:
            suffix = "/responses"
            headers = ["Authorization": "Bearer " + key]
            var parts: [Object] = [["type": "input_text", "text": prompt]]
            for frame in frames {
                parts.append(["type": "input_image", "image_url": "data:\(frame.mime);base64,\(frame.bytes.base64EncodedString())"])
            }
            body = ["model": config.model, "store": false, "input": [["role": "user", "content": parts]]]
        case .claude:
            suffix = "/messages"
            headers = ["x-api-key": key, "anthropic-version": "2023-06-01"]
            var parts: [Object] = frames.map {
                ["type": "image", "source": ["type": "base64", "media_type": $0.mime, "data": $0.bytes.base64EncodedString()]]
            }
            parts.append(["type": "text", "text": prompt])
            body = ["model": config.model, "max_tokens": 4096, "messages": [["role": "user", "content": parts]]]
        case .gemini:
            suffix = "/models/\(config.model):generateContent"
            headers = ["x-goog-api-key": key]
            var parts: [Object] = frames.map {
                ["inlineData": ["mimeType": $0.mime, "data": $0.bytes.base64EncodedString()]]
            }
            parts.append(["text": prompt])
            body = ["contents": [["role": "user", "parts": parts]]]
        }
        guard let url = URL(string: config.baseURL + suffix) else { throw AIConnectionError("接口地址格式有误。") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.allHTTPHeaderFields = headers
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func parse(_ data: Data, provider: AIProvider, status: Int) throws -> String {
        guard (200...299).contains(status) else {
            // Some providers echo partial credentials or sections of the request in error messages.
            let message: LocalizedText
            switch status {
            case 300...399: message = "接口返回重定向，请填写目标服务的 HTTPS 根地址。"
            case 400, 422: message = "请检查模型名称、图像支持和请求格式。"
            case 401, 403: message = "请检查 API 密钥及模型访问权限。"
            case 404: message = "找不到接口或模型，请检查根地址和模型名称。"
            case 413: message = "请求过大，请减少选中的画面。"
            case 429: message = "请求过于频繁或额度不足。"
            case 500...599: message = "服务暂时不可用，请稍后重试。"
            default: message = "服务请求失败。"
            }
            throw AIConnectionError("\(provider.rawValue) 返回 HTTP \(status)。", reason: message)
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? Object else {
            throw AIConnectionError("服务返回格式有误，请检查接口地址。")
        }
        let blocks: [Object]
        let incomplete: Bool
        switch provider {
        case .chatGPT:
            blocks = (json["output"] as? [Object] ?? []).flatMap { $0["content"] as? [Object] ?? [] }
                .filter { $0["type"] as? String == "output_text" }
            incomplete = json["status"] as? String == "incomplete"
        case .claude:
            blocks = (json["content"] as? [Object] ?? []).filter { $0["type"] as? String == "text" }
            incomplete = json["stop_reason"] as? String == "max_tokens"
        case .gemini:
            let result = (json["candidates"] as? [Object])?.first
            let content = result?["content"] as? Object
            blocks = (content?["parts"] as? [Object] ?? []).filter { $0["thought"] as? Bool != true }
            incomplete = result?["finishReason"] as? String == "MAX_TOKENS"
        case .codex:
            throw AIConnectionError("Codex 通过命令行返回分析结果。")
        }
        guard !incomplete else { throw AIConnectionError("模型未完成回答。请缩小分析范围后重试。") }
        let text = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AIConnectionError("\(provider.rawValue) 没有返回可用文本，请检查模型和输入内容。") }
        return text
    }
}
