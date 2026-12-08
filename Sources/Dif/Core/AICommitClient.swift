import Foundation

enum AIProvider: String, CaseIterable, Codable, Identifiable {
    case openai
    case anthropic
    case gemini
    case deepseek
    case openrouter
    case ollama
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic (Claude)"
        case .gemini: "Google Gemini"
        case .deepseek: "DeepSeek"
        case .openrouter: "OpenRouter"
        case .ollama: L("Ollama (Local)", "Ollama（本地）")
        case .custom: L("Custom (OpenAI Compatible)", "自定义（OpenAI 兼容）")
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openai: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .deepseek: "https://api.deepseek.com/v1"
        case .openrouter: "https://openrouter.ai/api/v1"
        case .ollama: "http://localhost:11434/v1"
        case .custom: ""
        }
    }

    var defaultModel: String {
        switch self {
        case .openai: "gpt-4o-mini"
        case .anthropic: "claude-sonnet-4-20250514"
        case .gemini: "gemini-2.5-flash"
        case .deepseek: "deepseek-chat"
        case .openrouter: "openai/gpt-4o-mini"
        case .ollama: "qwen2.5-coder:7b"
        case .custom: ""
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .openai: ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "gpt-4.1"]
        case .anthropic: ["claude-sonnet-4-20250514", "claude-3-5-haiku-latest", "claude-3-7-sonnet-latest"]
        case .gemini: ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash"]
        case .deepseek: ["deepseek-chat", "deepseek-reasoner"]
        case .openrouter: ["openai/gpt-4o-mini", "anthropic/claude-sonnet-4", "google/gemini-2.5-flash"]
        case .ollama: ["qwen2.5-coder:7b", "llama3.2", "deepseek-r1:8b"]
        case .custom: []
        }
    }

    var requiresAPIKey: Bool {
        self != .ollama
    }
}

enum AICommitLanguage: String, CaseIterable, Codable, Identifiable {
    case auto, chinese, english

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: L("Auto (follow repo / app)", "自动（跟随仓库/应用）")
        case .chinese: L("Chinese", "中文")
        case .english: "English"
        }
    }
}

enum AICommitStyle: String, CaseIterable, Codable, Identifiable {
    case conventional, simple

    var id: String { rawValue }

    var title: String {
        switch self {
        case .conventional: L("Conventional Commits (feat:, fix:…)", "Conventional Commits（feat:、fix:…）")
        case .simple: L("Concise summary", "简洁描述")
        }
    }
}

struct AICommitConfig: Codable, Equatable {
    var provider: AIProvider = .openai
    var baseURL: String = AIProvider.openai.defaultBaseURL
    var apiKey: String = ""
    var model: String = AIProvider.openai.defaultModel
    var language: AICommitLanguage = .auto
    var style: AICommitStyle = .conventional
    var customPrompt: String = ""

    var trimmedBaseURL: String { baseURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedAPIKey: String { apiKey.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedModel: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedCustomPrompt: String { customPrompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isLocalEndpoint: Bool {
        guard let host = URL(string: trimmedBaseURL)?.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    var isConfigured: Bool {
        guard !trimmedBaseURL.isEmpty, !trimmedModel.isEmpty else { return false }
        if provider.requiresAPIKey && !isLocalEndpoint {
            return !trimmedAPIKey.isEmpty
        }
        return true
    }

    var displayName: String {
        trimmedModel.isEmpty ? provider.title : trimmedModel
    }

    mutating func switchProvider(to next: AIProvider) {
        let previous = provider
        provider = next
        if trimmedBaseURL.isEmpty || trimmedBaseURL == previous.defaultBaseURL {
            baseURL = next.defaultBaseURL
        }
        if trimmedModel.isEmpty || trimmedModel == previous.defaultModel {
            model = next.defaultModel
        }
    }
}

enum AICommitClient {
    struct Failure: LocalizedError {
        let message: String
        var detail: String = ""
        var errorDescription: String? { message }
    }

    struct TestResult: Equatable {
        let reply: String
        let latencyMs: Int
    }

    static func endpointURL(for config: AICommitConfig) throws -> URL {
        let raw = config.trimmedBaseURL
        guard !raw.isEmpty else {
            throw Failure(message: L("API Base URL is empty.", "API 地址不能为空。"))
        }
        let cleaned = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        let target: String
        switch config.provider {
        case .anthropic:
            if cleaned.hasSuffix("/messages") {
                target = cleaned
            } else if cleaned.hasSuffix("/v1") {
                target = cleaned + "/messages"
            } else {
                target = cleaned + "/v1/messages"
            }
        default:
            if cleaned.hasSuffix("/chat/completions") {
                target = cleaned
            } else {
                target = cleaned + "/chat/completions"
            }
        }
        guard let url = URL(string: target), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else {
            throw Failure(message: L("Invalid API URL: \(raw)", "无效的 API 地址：\(raw)"))
        }
        return url
    }

    static func buildPrompt(diff: String, recent: [String], config: AICommitConfig, appChinese: Bool,
                            limit: Int = AICommand.diffLimit) -> String {
        var lines: [String] = []
        if !config.trimmedCustomPrompt.isEmpty {
            lines.append(config.trimmedCustomPrompt)
        } else {
            lines.append("Write a git commit message for the changes below.")
            lines.append("Reply with the commit message only: no introduction, no explanation, no markdown code fences.")
            switch config.style {
            case .conventional:
                lines.append("Follow Conventional Commits format: <type>(optional scope): <summary> (types: feat, fix, refactor, docs, style, test, chore, perf, build, ci).")
                lines.append("Keep the summary line concise (at most 72 characters). Add a blank line and brief bullet points only if the change is substantial.")
            case .simple:
                lines.append("Start with a concise summary line of at most 72 characters. If needed, add a blank line and a short body.")
            }
        }

        switch config.language {
        case .chinese:
            lines.append("Write the commit message in Simplified Chinese.")
        case .english:
            lines.append("Write the commit message in English.")
        case .auto:
            let subjects = recent.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if subjects.isEmpty {
                lines.append("Write it in \(appChinese ? "Simplified Chinese" : "English").")
            } else {
                lines.append("Match the language and style of the repository's recent commits:")
                lines += subjects.prefix(8).map { "- " + $0 }
            }
        }

        return lines.joined(separator: "\n") + "\n\nThe changes:\n\n" + AICommand.truncated(diff, limit: limit)
    }

    static func makeRequest(config: AICommitConfig, systemPrompt: String, userPrompt: String,
                            maxTokens: Int, timeout: TimeInterval = 60) throws -> URLRequest {
        guard !config.trimmedModel.isEmpty else {
            throw Failure(message: L("Model name is empty.", "模型名称不能为空。"))
        }
        if config.provider.requiresAPIKey && !config.isLocalEndpoint && config.trimmedAPIKey.isEmpty {
            throw Failure(message: L("API Key is required for \(config.provider.title).", "\(config.provider.title) 需要填写 API Key。"))
        }

        let url = try endpointURL(for: config)
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let payload: [String: Any]
        switch config.provider {
        case .anthropic:
            request.setValue(config.trimmedAPIKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            payload = [
                "model": config.trimmedModel,
                "max_tokens": maxTokens,
                "system": systemPrompt,
                "messages": [["role": "user", "content": userPrompt]],
            ]
        default:
            if !config.trimmedAPIKey.isEmpty {
                request.setValue("Bearer \(config.trimmedAPIKey)", forHTTPHeaderField: "Authorization")
            }
            if config.provider == .openrouter {
                request.setValue("DiffCode", forHTTPHeaderField: "X-Title")
            }
            payload = [
                "model": config.trimmedModel,
                "temperature": 0.2,
                "max_tokens": maxTokens,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userPrompt],
                ],
            ]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return request
    }

    static func parseResponse(data: Data, provider: AIProvider) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let preview = String(decoding: data.prefix(400), as: UTF8.self)
            throw Failure(message: L("The server returned invalid JSON.", "服务器返回了无效的 JSON。"), detail: preview)
        }
        if let err = extractError(from: json) {
            throw Failure(message: err)
        }

        let raw: String?
        switch provider {
        case .anthropic:
            let blocks = json["content"] as? [[String: Any]] ?? []
            let texts = blocks.compactMap { ($0["type"] as? String) == "text" ? ($0["text"] as? String) : nil }
            raw = texts.isEmpty ? nil : texts.joined(separator: "\n")
        default:
            let choices = json["choices"] as? [[String: Any]]
            let message = choices?.first?["message"] as? [String: Any]
            if let text = message?["content"] as? String {
                raw = text
            } else if let parts = message?["content"] as? [[String: Any]] {
                let texts = parts.compactMap { $0["text"] as? String }
                raw = texts.isEmpty ? nil : texts.joined(separator: "\n")
            } else {
                raw = nil
            }
        }

        guard let raw else {
            let preview = String(decoding: data.prefix(600), as: UTF8.self)
            throw Failure(message: L("The model returned no text content.", "模型没有返回文本内容。"), detail: preview)
        }
        return stripReasoningTags(raw)
    }

    static func stripReasoningTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extractError(from json: [String: Any]) -> String? {
        if let errObj = json["error"] as? [String: Any] {
            if let msg = errObj["message"] as? String, !msg.isEmpty { return msg }
            if let type = errObj["type"] as? String, !type.isEmpty { return type }
        }
        if let msg = json["error"] as? String, !msg.isEmpty { return msg }
        if let msg = json["message"] as? String, json["choices"] == nil && json["content"] == nil && !msg.isEmpty {
            return msg
        }
        return nil
    }

    static func generateCommitMessage(diff: String, recent: [String], config: AICommitConfig,
                                      appChinese: Bool, limit: Int = AICommand.diffLimit,
                                      session: URLSession = .shared) async throws -> String {
        let prompt = buildPrompt(diff: diff, recent: recent, config: config, appChinese: appChinese, limit: limit)
        let request = try makeRequest(
            config: config,
            systemPrompt: "You are a concise git commit message generator.",
            userPrompt: prompt,
            maxTokens: 512,
            timeout: 60
        )
        let raw = try await send(request, provider: config.provider, session: session)
        guard let cleaned = AICommand.message(from: raw) else {
            throw Failure(message: L("The model returned an empty commit message.", "模型返回了空的提交说明。"))
        }
        return cleaned
    }

    static func testConnection(config: AICommitConfig, session: URLSession = .shared) async throws -> TestResult {
        let request = try makeRequest(
            config: config,
            systemPrompt: "Reply briefly.",
            userPrompt: "Reply with OK.",
            maxTokens: 16,
            timeout: 20
        )
        let started = Date()
        let raw = try await send(request, provider: config.provider, session: session)
        let ms = max(1, Int(Date().timeIntervalSince(started) * 1000))
        return TestResult(reply: raw.trimmingCharacters(in: .whitespacesAndNewlines), latencyMs: ms)
    }

    private static func send(_ request: URLRequest, provider: AIProvider, session: URLSession) async throws -> String {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        } catch {
            throw Failure(message: error.localizedDescription)
        }
        try Task.checkCancellation()

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(decoding: data.prefix(1500), as: UTF8.self)
            let serverMsg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap(extractError(from:))
            let summary = serverMsg ?? L("HTTP \(http.statusCode)", "HTTP 错误 \(http.statusCode)")
            throw Failure(message: "HTTP \(http.statusCode): \(summary)", detail: body)
        }
        return try parseResponse(data: data, provider: provider)
    }
}
