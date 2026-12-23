import Foundation

enum DoubaoClient {
    static let defaultBaseURL = "https://ark.cn-beijing.volces.com/api/v3"
    static let defaultModelId = "doubao-seed-2-1-lite-260915"
    static let recommendedModels: [String] = [
        "doubao-seed-2-1-lite-260915",
        "doubao-seed-2-1-pro-260915",
        "doubao-1-5-lite-32k-250115"
    ]

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    static func endpointURL(baseURL: String = defaultBaseURL) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + "/chat/completions")
    }

    static func buildRequestBody(prompt: String, systemPrompt: String, modelId: String) throws -> Data {
        let model = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: Any] = [
            "model": model,
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": prompt]
            ]
        ]
        // Doubao-Seed 系列默认可能开启深度思考，翻译任务关闭思考可大幅提速
        if model.lowercased().contains("doubao-seed") {
            payload["thinking"] = ["type": "disabled"]
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    static func parseChatResponse(_ data: Data, requestedModel: String) throws -> CodeBuddyResponse {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw AIError.malformedResponse
        }
        let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw AIError.malformedResponse }
        let actualModel = (json["model"] as? String) ?? requestedModel
        return CodeBuddyResponse(text: cleaned, actualModelId: actualModel)
    }

    /// 若模型偶尔返回带首尾 JSON 引号或字面 \n 的文本，自动还原为真实换行与纯文本
    static func unescapeIfJSONQuoted(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2,
           let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded
        }
        if !trimmed.contains("\n") && trimmed.contains("\\n") {
            return trimmed
                .replacingOccurrences(of: "\\r\\n", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t")
        }
        return trimmed
    }

    static func classifyHTTPStatus(_ statusCode: Int, body: String) -> AIError {
        if statusCode == 401 { return .loginRequired }
        if statusCode == 403 || statusCode == 404 || statusCode == 429 { return .modelUnavailable }
        if statusCode == 408 || statusCode == 504 { return .timeout }
        return CodeBuddyClient.classify(body, fallback: .network)
    }

    static func request(
        prompt: String,
        systemPrompt: String,
        apiKey: String,
        modelId: String,
        baseURL: String = defaultBaseURL
    ) async throws -> CodeBuddyResponse {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.loginRequired }
        let model = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw AIError.modelUnavailable }
        guard let url = endpointURL(baseURL: baseURL) else { throw AIError.network }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = try buildRequestBody(prompt: prompt, systemPrompt: systemPrompt, modelId: model)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        } catch let err as URLError where err.code == .timedOut {
            throw AIError.timeout
        } catch {
            throw AIError.network
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            NSLog("[随手译·豆包] HTTP %d: %@", http.statusCode, String(body.prefix(240)))
            throw classifyHTTPStatus(http.statusCode, body: body)
        }

        return try parseChatResponse(data, requestedModel: model)
    }

    /// 设置窗口专用：一键测试豆包 API 连通性与实测翻译延迟
    static func testConnection(apiKey: String, modelId: String, baseURL: String = defaultBaseURL) async -> Result<(translation: String, latencyMs: Int), Error> {
        let start = CFAbsoluteTimeGetCurrent()
        do {
            let resp = try await request(
                prompt: "View Diff",
                systemPrompt: "将输入的英文界面按钮短语直接翻译为最简短自然的简体中文，只输出译文。",
                apiKey: apiKey,
                modelId: modelId,
                baseURL: baseURL
            )
            let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            return .success((resp.text, ms))
        } catch {
            return .failure(error)
        }
    }
}
