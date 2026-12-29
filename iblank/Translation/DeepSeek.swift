import Foundation

enum TranslationError: LocalizedError, Equatable {
    case missingKey, invalidKey, network, timeout, http(Int), incomplete, invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingKey: return "请在「设置 → 翻译」中保存当前服务的 API Key。"
        case .invalidKey, .http(401): return "API Key 无效，请在「设置 → 翻译」中重新填写。"
        case .network: return "连接失败，请检查网络后重试。"
        case .timeout, .http(408), .http(504): return "翻译超时，请稍后重试或缩短原文。"
        case .http(402): return "账户余额不足，请检查可用额度。"
        case .http(413), .incomplete: return "文本过长，请分段翻译。"
        case .http(429): return "请求过于频繁，请稍后重试。"
        case .http(let code): return "请求失败（\(code)），请稍后重试。"
        case .invalidResponse: return "未收到完整译文，请重试。"
        }
    }
}

struct DeepSeek {
    // 每次请求只使用选定服务的地址与密钥，拒绝将原文重定向到其他地址。
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private struct Response: Decodable {
        struct Failure: Decodable {
            let code: Int?
            var problem: TranslationError { code.map(TranslationError.http) ?? .invalidResponse }
        }
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message?
            let finishReason: String?
            let error: Failure?
        }
        let choices: [Choice]?
        let error: Failure?
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()
    let key: TranslationKey
    var send: (URLRequest) async throws -> (Data, URLResponse) = { try await session.data(for: $0) }

    func translate(_ text: String, prompt: TranslationPrompt) async throws -> String {
        try Task.checkCancellation()
        let token = try key.load()
        var request = URLRequest(url: key.provider.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        var body: [String: Any] = [
            "model": key.provider.model,
            "stream": false,
            "messages": [
                ["role": "system", "content": prompt.instructions],
                ["role": "user", "content": text]
            ]
        ]
        switch key.provider {
        case .deepSeek: body["thinking"] = ["type": "disabled"]
        case .openRouter: body["reasoning"] = ["effort": "none"]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await send(request)
        } catch {
            try Task.checkCancellation()
            throw (error as? URLError)?.code == .timedOut ? TranslationError.timeout : TranslationError.network
        }
        // 服务端错误正文可能包含原文或鉴权信息，只向界面传递状态码。
        guard let http = response as? HTTPURLResponse else { throw TranslationError.invalidResponse }
        guard http.statusCode == 200 else { throw TranslationError.http(http.statusCode) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let reply = try? decoder.decode(Response.self, from: data) else {
            throw TranslationError.invalidResponse
        }
        // OpenRouter 在生成过程中出错时，HTTP 200 的响应也可能携带错误。
        if let error = reply.error { throw error.problem }
        guard let choice = reply.choices?.first else { throw TranslationError.invalidResponse }
        if let error = choice.error { throw error.problem }
        if choice.finishReason == "length" { throw TranslationError.incomplete }
        guard choice.finishReason == "stop",
              let result = choice.message?.content.trimmingCharacters(in: .whitespacesAndNewlines),
              !result.isEmpty else { throw TranslationError.invalidResponse }
        return result
    }
}
