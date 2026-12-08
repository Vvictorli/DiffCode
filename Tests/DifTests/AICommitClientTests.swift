import XCTest
@testable import DifKit

final class AICommitClientTests: XCTestCase {
    func testEndpointURLNormalization() throws {
        var config = AICommitConfig(provider: .openai, baseURL: "https://api.openai.com/v1/", apiKey: "sk-1", model: "gpt-4o-mini")
        XCTAssertEqual(try AICommitClient.endpointURL(for: config).absoluteString, "https://api.openai.com/v1/chat/completions")

        config.baseURL = "https://proxy.example.com/v1/chat/completions"
        XCTAssertEqual(try AICommitClient.endpointURL(for: config).absoluteString, "https://proxy.example.com/v1/chat/completions")

        config.provider = .anthropic
        config.baseURL = "https://api.anthropic.com"
        XCTAssertEqual(try AICommitClient.endpointURL(for: config).absoluteString, "https://api.anthropic.com/v1/messages")

        config.baseURL = "https://api.anthropic.com/v1/"
        XCTAssertEqual(try AICommitClient.endpointURL(for: config).absoluteString, "https://api.anthropic.com/v1/messages")

        config.baseURL = "https://api.anthropic.com/v1/messages"
        XCTAssertEqual(try AICommitClient.endpointURL(for: config).absoluteString, "https://api.anthropic.com/v1/messages")
    }

    func testProviderSwitchingAndConfigurationValidation() {
        var config = AICommitConfig()
        XCTAssertFalse(config.isConfigured)

        config.apiKey = "sk-test"
        XCTAssertTrue(config.isConfigured)

        config.switchProvider(to: .deepseek)
        XCTAssertEqual(config.baseURL, AIProvider.deepseek.defaultBaseURL)
        XCTAssertEqual(config.model, AIProvider.deepseek.defaultModel)

        config.switchProvider(to: .ollama)
        config.apiKey = ""
        XCTAssertTrue(config.isConfigured)

        config.switchProvider(to: .custom)
        config.baseURL = "http://127.0.0.1:8080/v1"
        config.model = "local-model"
        XCTAssertTrue(config.isConfigured)

        config.baseURL = "https://api.example.com/v1"
        XCTAssertFalse(config.isConfigured)
    }

    func testRequestHeadersAndBodyForOpenAIAndAnthropic() throws {
        let openAI = AICommitConfig(provider: .openai, baseURL: "https://api.openai.com/v1", apiKey: "sk-abc", model: "gpt-4o-mini")
        let req1 = try AICommitClient.makeRequest(config: openAI, systemPrompt: "sys", userPrompt: "usr", maxTokens: 64)
        XCTAssertEqual(req1.value(forHTTPHeaderField: "Authorization"), "Bearer sk-abc")
        let body1 = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(req1.httpBody)) as? [String: Any])
        XCTAssertEqual(body1["model"] as? String, "gpt-4o-mini")
        XCTAssertEqual((body1["messages"] as? [[String: Any]])?.count, 2)

        let claude = AICommitConfig(provider: .anthropic, baseURL: "https://api.anthropic.com/v1", apiKey: "sk-ant", model: "claude-sonnet-4-20250514")
        let req2 = try AICommitClient.makeRequest(config: claude, systemPrompt: "sys", userPrompt: "usr", maxTokens: 64)
        XCTAssertEqual(req2.value(forHTTPHeaderField: "x-api-key"), "sk-ant")
        XCTAssertEqual(req2.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let body2 = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(req2.httpBody)) as? [String: Any])
        XCTAssertEqual(body2["system"] as? String, "sys")
        XCTAssertEqual((body2["messages"] as? [[String: Any]])?.count, 1)
    }

    func testResponseParsingAndReasoningStrip() throws {
        let openAIJSON = Data(#"{"choices":[{"message":{"content":"<think>reasoning</think>\nfeat: add AI commit generator"}}]}"#.utf8)
        XCTAssertEqual(try AICommitClient.parseResponse(data: openAIJSON, provider: .deepseek), "feat: add AI commit generator")

        let anthropicJSON = Data(#"{"content":[{"type":"text","text":"fix: handle empty diff"}]}"#.utf8)
        XCTAssertEqual(try AICommitClient.parseResponse(data: anthropicJSON, provider: .anthropic), "fix: handle empty diff")

        let errorJSON = Data(#"{"error":{"message":"Invalid API key"}}"#.utf8)
        XCTAssertThrowsError(try AICommitClient.parseResponse(data: errorJSON, provider: .openai)) { err in
            XCTAssertTrue(err.localizedDescription.contains("Invalid API key"))
        }
    }

    @MainActor
    func testSettingsPersistenceRoundTrip() {
        let suite = "AICommitClientTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = Settings(defaults: defaults)
        settings.aiCommit = AICommitConfig(
            provider: .deepseek,
            baseURL: "https://api.deepseek.com/v1",
            apiKey: "sk-ds-123",
            model: "deepseek-chat",
            language: .chinese,
            style: .conventional,
            customPrompt: "Keep it brief"
        )
        settings.save()

        let reloaded = Settings(defaults: defaults)
        XCTAssertEqual(reloaded.aiCommit, settings.aiCommit)
    }
}
