import Foundation

/// The Anthropic Notes backend: the native Messages API (`POST …/v1/messages`), non-streaming. On Anthropic's own
/// address, models that support it get the server-side refusal fallback, so a transcript that trips a safety filter
/// is written up by the fallback model instead of failing. Each reply's token usage is counted (`UsageLedger`).
public struct AnthropicNotes: NotesBackend {
    public var address: String
    public var model: String
    public var apiKey: String?
    public var contextTokens: Int
    public var client: CloudClient

    public var name: String { "anthropic:\(model)" }

    public init(_ setup: BackendSetup<NotesBackendType>, session: URLSession = URLSession(configuration: .ephemeral)) {
        address = setup.address ?? "https://api.anthropic.com"
        model = setup.model ?? ClaudeModels.default
        apiKey = setup.apiKey?.isEmpty == false ? setup.apiKey : nil
        contextTokens = setup.contextTokens
        client = CloudClient(backend: "Anthropic", session: session)
    }

    /// Accepts `host`, `host/v1` or the full `…/v1/messages`.
    var endpoint: URL? {
        guard let url = URL(string: Self.base(address) + "/v1/messages"), url.scheme?.hasPrefix("http") == true, url.host() != nil else { return nil }
        return url
    }

    /// The address without a trailing `/`, `/v1` or `/v1/messages`.
    static func base(_ address: String) -> String {
        var s = address.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        for suffix in ["/messages", "/v1"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Models that accept `fallbacks: "default"` (beta `server-side-fallback-2026-07-01`).
    static let fallbackModels = ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"]

    public var usesFallback: Bool {
        endpoint?.host() == "api.anthropic.com" && Self.fallbackModels.contains { model == $0 || model.hasPrefix($0 + "-2") }
    }

    /// Room for the notes plus adaptive thinking, which the newest models always do. Non-streaming stays under the
    /// SDKs' 16K guidance so a long reply doesn't hit a timeout.
    static let maxTokens = 16_000

    public func complete(system: String, user: String) async throws -> String {
        guard let url = endpoint else { throw CloudError.badAddress(address) }
        guard let apiKey else { throw CloudError.invalidKey(backend: client.backend) }
        var body: [String: Any] = ["model": model, "max_tokens": Self.maxTokens, "system": system,
                                   "messages": [["role": "user", "content": user]]]
        if usesFallback { body["fallbacks"] = "default" }
        var request = URLRequest(url: url, timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if usesFallback { request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let start = Date()
        let data = try await client.send(request)
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        UsageLedger.record(service: "anthropic", model: json?["model"] as? String ?? model, usage: TokenUsage(anthropic: json?["usage"]),
                           seconds: Date().timeIntervalSince(start))
        if json?["stop_reason"] as? String == "refusal" {
            let category = (json?["stop_details"] as? [String: Any])?["category"] as? String
            throw AnthropicRefusal(category: category)
        }
        guard let content = json?["content"] as? [[String: Any]] else { throw CloudError.badResponse(backend: client.backend) }
        let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw NotesError.empty }
        return text
    }
}

/// Anthropic's safety filter declined the request (`stop_reason: "refusal"`), after any fallback model also declined.
public struct AnthropicRefusal: LocalizedError, Equatable {
    public var category: String?
    public init(category: String?) { self.category = category }
    public var errorDescription: String? {
        "Anthropic's safety filter declined to write notes for this transcript" + (category.map { " (\($0))" } ?? "")
            + ". The transcript is kept; try another model."
    }
}
