import Foundation

/// A model a Notes service offers, from its own model list.
public struct ModelInfo: Sendable, Equatable, Identifiable, Codable {
    public var id: String
    public var displayName: String?
    public var created: Date?
    /// Context window in tokens, when the service says.
    public var contextTokens: Int?

    public init(id: String, displayName: String? = nil, created: Date? = nil, contextTokens: Int? = nil) {
        self.id = id
        self.displayName = displayName
        self.created = created
        self.contextTokens = contextTokens
    }
}

/// What checking a key found: the models it reaches and, for Anthropic, the organisation it belongs to.
public struct KeyCheck: Sendable, Equatable {
    public var models: [ModelInfo]
    /// Anthropic's `anthropic-organization-id` response header.
    public var organization: String?
    public var checked: Date

    public init(models: [ModelInfo], organization: String? = nil, checked: Date = Date()) {
        self.models = models
        self.organization = organization
        self.checked = checked
    }
}

/// The result of Settings' Test button.
public struct TestReport: Sendable, Equatable {
    /// The model that answered.
    public var model: String
    public var seconds: Double
    public var usage: TokenUsage?

    public init(model: String, seconds: Double, usage: TokenUsage?) {
        self.model = model
        self.seconds = seconds
        self.usage = usage
    }

    /// "claude-sonnet-5-5 answered in 1.2 s · 14 tokens in, 3 out".
    public var summary: String {
        var s = "\(model) answered in \(String(format: "%.1f", seconds)) s"
        if let usage { s += " \u{00B7} \(usage.prompt) tokens in, \(usage.output) out" }
        return s
    }
}

/// Collects the usage of requests made inside it, so one call (the Test button) can say what it used.
public final class UsageTap: @unchecked Sendable {
    private let lock = NSLock()
    private var _records: [UsageRecord] = []
    public var records: [UsageRecord] { lock.withLock { _records } }
    public init() {}
    func add(_ r: UsageRecord) { lock.withLock { _records.append(r) } }
}

extension UsageLedger {
    @TaskLocal public static var tap: UsageTap?
}

extension NotesBackend {
    /// The settings Test button: one tiny request that proves the address, key and model work, timed.
    public func test() async throws -> TestReport {
        let tap = UsageTap(), start = Date()
        _ = try await UsageLedger.$tap.withValue(tap) {
            try await UsageLedger.$purpose.withValue(.test) {
                try await UsageLedger.$meeting.withValue(nil) {
                    try await complete(system: "Reply with the single word OK.", user: "Test")
                }
            }
        }
        let record = tap.records.last
        let model = record?.model ?? name.split(separator: ":", maxSplits: 1).last.map(String.init) ?? name
        return TestReport(model: model, seconds: Date().timeIntervalSince(start), usage: record?.usage)
    }
}

/// Lists the models a Notes service offers with a key: proof the key works, and the Model menu.
/// `GET /v1/models` (Anthropic), `GET …/models` (OpenAI-compatible, Bearer), `GET …/models` (Gemini, x-goog-api-key).
public enum ModelCatalog {
    public static func fetch(_ type: NotesBackendType, address: String, key: String?,
                             session: URLSession = URLSession(configuration: .ephemeral)) async throws -> KeyCheck {
        var client = CloudClient(backend: serviceName(type, address: address), session: session)
        client.attempts = 2
        switch type {
        case .anthropic:
            guard let key, !key.isEmpty else { throw CloudError.invalidKey(backend: client.backend) }
            var models: [ModelInfo] = [], after: String?, organization: String?
            repeat {
                guard var parts = URLComponents(string: AnthropicNotes.base(address) + "/v1/models") else { throw CloudError.badAddress(address) }
                parts.queryItems = [URLQueryItem(name: "limit", value: "1000")] + (after.map { [URLQueryItem(name: "after_id", value: $0)] } ?? [])
                guard let url = parts.url, url.host() != nil else { throw CloudError.badAddress(address) }
                var request = URLRequest(url: url, timeoutInterval: 20)
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                let (data, response) = try await client.sendWithResponse(request)
                organization = organization ?? response?.value(forHTTPHeaderField: "anthropic-organization-id")
                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                guard let rows = json?["data"] as? [[String: Any]] else { throw CloudError.badResponse(backend: client.backend) }
                models += rows.compactMap { row in
                    (row["id"] as? String).map {
                        ModelInfo(id: $0, displayName: row["display_name"] as? String,
                                  created: (row["created_at"] as? String).flatMap(parseDate),
                                  contextTokens: row["max_input_tokens"] as? Int)
                    }
                }
                after = json?["has_more"] as? Bool == true ? json?["last_id"] as? String : nil
            } while after != nil && models.count < 5_000
            return KeyCheck(models: models.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }, organization: organization)
        case .openAICompatible:
            var s = address.trimmingCharacters(in: .whitespaces)
            while s.hasSuffix("/") { s.removeLast() }
            for suffix in ["/chat/completions"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
            if !s.hasSuffix("/v1") { s += "/v1" }
            guard let url = URL(string: s + "/models"), url.scheme?.hasPrefix("http") == true, url.host() != nil else {
                throw CloudError.badAddress(address)
            }
            var request = URLRequest(url: url, timeoutInterval: 20)
            if let key, !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            let json = try? JSONSerialization.jsonObject(with: try await client.send(request)) as? [String: Any]
            guard let rows = json?["data"] as? [[String: Any]] else { throw CloudError.badResponse(backend: client.backend) }
            let models = rows.compactMap { row in
                (row["id"] as? String).map {
                    ModelInfo(id: $0, displayName: row["name"] as? String,
                              created: (row["created"] as? Double).map { Date(timeIntervalSince1970: $0) },
                              contextTokens: row["context_length"] as? Int)
                }
            }
            return KeyCheck(models: models.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) })
        case .gemini:
            guard let key, !key.isEmpty else { throw CloudError.invalidKey(backend: client.backend) }
            var s = address.trimmingCharacters(in: .whitespaces)
            while s.hasSuffix("/") { s.removeLast() }
            guard let url = URL(string: s + "/models?pageSize=1000"), url.scheme?.hasPrefix("http") == true, url.host() != nil else {
                throw CloudError.badAddress(address)
            }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            let json = try? JSONSerialization.jsonObject(with: try await client.send(request)) as? [String: Any]
            guard let rows = json?["models"] as? [[String: Any]] else { throw CloudError.badResponse(backend: client.backend) }
            return KeyCheck(models: rows.compactMap { row in
                guard let name = row["name"] as? String,
                      (row["supportedGenerationMethods"] as? [String])?.contains("generateContent") ?? true else { return nil }
                return ModelInfo(id: name.hasPrefix("models/") ? String(name.dropFirst(7)) : name, displayName: row["displayName"] as? String,
                                 contextTokens: row["inputTokenLimit"] as? Int)
            })
        case .none:
            return KeyCheck(models: [])
        }
    }

    static func serviceName(_ type: NotesBackendType, address: String) -> String {
        switch type {
        case .anthropic: "Anthropic"
        case .gemini: "Gemini"
        default: URL(string: address)?.host() ?? "The server"
        }
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
}

/// The Claude models BettrOats suggests first, with what each is for. Prices come from `ModelPrice`.
public enum ClaudeModels {
    public struct Suggestion: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var note: String
    }

    public static let `default` = "claude-opus-5-5"

    public static let suggested: [Suggestion] = [
        Suggestion(id: "claude-opus-5-5", name: "Claude Opus 5.5", note: "Best notes"),
        Suggestion(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", note: "Fast and thorough"),
        Suggestion(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", note: "Cheapest"),
    ]

    /// "$2 / $10 per million tokens in / out".
    public static func priceLine(_ model: String) -> String? {
        guard let p = ModelPrice.of(model) else { return nil }
        func d(_ v: Double) -> String { v < 1 ? String(format: "$%.2f", v) : (v == v.rounded() ? String(format: "$%.0f", v) : String(format: "$%.2f", v)) }
        return "\(d(p.input)) in \u{00B7} \(d(p.output)) out per million tokens"
    }
}

/// Plain-words explanations of what went wrong talking to a Notes service.
public enum ServiceProblem {
    public static func explain(_ error: Error, service: String, model: String?) -> String {
        if let cloud = error as? CloudError {
            switch cloud {
            case .invalidKey:
                return "\(service) didn\u{2019}t accept this key. It may have been revoked, belong to another service, or be missing a few characters. Paste it again."
            case .http(_, let status, let message):
                let m = (message ?? "").lowercased()
                if m.contains("credit balance") || m.contains("billing") || m.contains("insufficient_quota") || m.contains("quota") {
                    return "Your \(service) account is out of credit. Add credit in its console, then test again."
                }
                if status == 404 || m.contains("model") && (m.contains("not found") || m.contains("does not exist")) {
                    return "\(service) has no model called \u{201C}\(model ?? "?")\u{201D} for this key. Choose one from the Model menu."
                }
                if status == 429 { return "\(service) is limiting requests from this key right now. Wait a minute and try again." }
                if status == 529 || status >= 500 { return "\(service) is overloaded or having trouble (HTTP \(status)). Try again in a moment." }
                if status == 413 { return "The request was too large for \(service)." }
                return "\(service) refused the request (HTTP \(status))" + (message.map { ": \($0)" } ?? ".")
            case .badResponse:
                return "\(service) answered with something BettrOats couldn\u{2019}t read. Check the address."
            case .badAddress(let address):
                return "\u{201C}\(address)\u{201D} isn\u{2019}t a web address. It should start with https://"
            case .failed:
                return cloud.localizedDescription
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "This Mac is offline. Connect to the internet and try again."
            case .timedOut: return "\(service) didn\u{2019}t answer in time. Try again, or check the address."
            case .cannotFindHost, .dnsLookupFailed: return "Can't find \(url.failingURL?.host() ?? "the server"). Check the address."
            case .cannotConnectToHost: return "Nothing is answering at \(url.failingURL?.host() ?? "that address"). Is the server running?"
            case .secureConnectionFailed, .serverCertificateUntrusted: return "The secure connection to \(service) failed."
            default: break
            }
        }
        return error.localizedDescription
    }
}

/// The organisation's own usage and cost from Anthropic's Usage and Cost Analytics API (beta). Needs an Admin key
/// (`sk-ant-admin…`); the ordinary key notes use can't read it.
public enum AnthropicOrgUsage {
    public struct Row: Sendable, Equatable, Identifiable {
        public var model: String
        /// US dollars after discounts, before credits.
        public var cost: Double
        public var tokens: Int
        public var id: String { model }
        public init(model: String, cost: Double, tokens: Int) {
            self.model = model
            self.cost = cost
            self.tokens = tokens
        }
    }

    public struct Report: Sendable, Equatable {
        public var start: Date
        public var rows: [Row]
        /// Where complete data ends (Anthropic's data lands within about 4 hours, up to 24).
        public var refreshed: Date?
        public init(start: Date, rows: [Row], refreshed: Date?) {
            self.start = start
            self.rows = rows
            self.refreshed = refreshed
        }
        public var cost: Double { rows.reduce(0) { $0 + $1.cost } }
        public var tokens: Int { rows.reduce(0) { $0 + $1.tokens } }
    }

    static let beta = "analytics-usage-cost-2026-08-24"

    /// Cost and tokens by model from `start` (rounded down to UTC midnight; at most 31 days ago) until now.
    public static func fetch(adminKey: String, start: Date, address: String = "https://api.anthropic.com",
                             session: URLSession = URLSession(configuration: .ephemeral)) async throws -> Report {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let from = utc.startOfDay(for: max(start, Date().addingTimeInterval(-30 * 86_400)))
        let stamp = ISO8601DateFormatter().string(from: from)
        var client = CloudClient(backend: "Anthropic", session: session)
        client.attempts = 2
        var costs: [String: Double] = [:], tokens: [String: Int] = [:], refreshed: Date?
        for endpoint in ["cost", "usage"] {
            var page: String?
            repeat {
                guard var parts = URLComponents(string: AnthropicNotes.base(address) + "/v1/organizations/analytics/\(endpoint)") else {
                    throw CloudError.badAddress(address)
                }
                parts.queryItems = [URLQueryItem(name: "starting_at", value: stamp), URLQueryItem(name: "group_by[]", value: "model"),
                                    URLQueryItem(name: "limit", value: "1000")] + (page.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
                guard let url = parts.url else { throw CloudError.badAddress(address) }
                var request = URLRequest(url: url, timeoutInterval: 30)
                request.setValue(adminKey, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                request.setValue(beta, forHTTPHeaderField: "anthropic-beta")
                let json = try? JSONSerialization.jsonObject(with: try await client.send(request)) as? [String: Any]
                guard let rows = json?["data"] as? [[String: Any]] else { throw CloudError.badResponse(backend: client.backend) }
                for row in rows {
                    let model = (row["group"] as? [String: Any])?["model"] as? String ?? "Other"
                    if let cost = row["cost"] as? [String: Any], let cents = (cost["amount"] as? String).flatMap(Double.init) {
                        costs[model, default: 0] += cents / 100
                    }
                    if let usage = row["usage"] as? [String: Any] {
                        tokens[model, default: 0] += usage["total_tokens"] as? Int ?? 0
                    }
                }
                if let r = (json?["data_refreshed_at"] as? String).flatMap(ModelCatalog.parseDate) { refreshed = min(refreshed ?? r, r) }
                page = json?["has_more"] as? Bool == true ? json?["next_page"] as? String : nil
            } while page != nil
        }
        let rows = Set(costs.keys).union(tokens.keys).map { Row(model: $0, cost: costs[$0] ?? 0, tokens: tokens[$0] ?? 0) }
            .sorted { $0.cost != $1.cost ? $0.cost > $1.cost : $0.tokens > $1.tokens }
        return Report(start: from, rows: rows, refreshed: refreshed)
    }
}
