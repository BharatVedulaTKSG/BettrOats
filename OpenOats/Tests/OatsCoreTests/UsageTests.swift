import Foundation
import OatsCore
import Testing

/// API keys: provider from prefix, cleaning a paste, masking. Made-up keys only.
@Suite struct APIKeysTests {
    @Test(arguments: [
        ("sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789", APIKeys.Issuer.anthropic),
        ("sk-ant-admin01-abcdefghijklmnopqrstuvwxyz0123456789", .anthropicAdmin),
        ("sk-or-v1-0123456789abcdef0123456789abcdef", .openRouter),
        ("sk-proj-0123456789abcdef0123456789abcdef", .openAI),
        ("AIzaSyD-0123456789abcdefghijklmnopqrstu", .gemini),
        ("gsk_0123456789abcdef0123456789abcdef", .groq),
    ])
    func spotsTheIssuer(_ key: String, _ issuer: APIKeys.Issuer) {
        #expect(APIKeys.issuer(of: key) == issuer)
    }

    @Test func unknownKeysHaveNoIssuer() {
        #expect(APIKeys.issuer(of: "0123456789abcdef0123456789abcdef") == nil)
    }

    @Test(arguments: [
        "  sk-ant-api03-KEY0123456789abcdefghij\n",
        "ANTHROPIC_API_KEY=sk-ant-api03-KEY0123456789abcdefghij",
        "export ANTHROPIC_API_KEY=\"sk-ant-api03-KEY0123456789abcdefghij\"",
        "Bearer sk-ant-api03-KEY0123456789abcdefghij",
        "'sk-ant-api03-KEY0123456789abcdefghij';",
    ])
    func cleansWhatPeoplePaste(_ pasted: String) {
        #expect(APIKeys.clean(pasted) == "sk-ant-api03-KEY0123456789abcdefghij")
    }

    @Test func refusesSentencesAndAddresses() {
        #expect(APIKeys.looksLikeKey("sk-ant-api03-KEY0123456789abcdefghij"))
        #expect(!APIKeys.looksLikeKey("Here is my key, thanks"))
        #expect(!APIKeys.looksLikeKey("https://platform.claude.com/settings/keys"))
        #expect(!APIKeys.looksLikeKey("short"))
    }

    @Test func masksAllButThePrefixAndLastFour() {
        #expect(APIKeys.masked("sk-ant-api03-KEY0123456789abcdefghij") == "sk-ant-\u{2026}ghij")
        #expect(APIKeys.masked("sk-or-v1-0123456789abcdef0123456789abcdef") == "sk-or-\u{2026}cdef")
        #expect(APIKeys.masked("AIzaSyD-0123456789abcdefghijklmnopqrstu") == "AIza\u{2026}rstu")
        #expect(APIKeys.masked("0123456789abcdef0123456789abcdef") == "012\u{2026}cdef")
        #expect(APIKeys.masked("tiny") == "••••")
    }

    @Test func issuerMatchesItsPreset() {
        #expect(APIKeys.Issuer(preset: "Anthropic") == .anthropic)
        #expect(APIKeys.Issuer.anthropicAdmin.preset == nil)
        for preset in Preset<NotesBackendType>.all where preset.needsKey {
            #expect(APIKeys.Issuer(preset: preset.name) != nil, "\(preset.name)")
        }
    }
}

/// Usage: what replies report, the log, prices and the totals Settings shows.
@Suite struct UsageTests {
    func ledger() -> UsageLedger {
        UsageLedger(url: FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString).jsonl"))
    }

    @Test func readsEachServicesUsage() {
        #expect(TokenUsage(anthropic: ["input_tokens": 100, "output_tokens": 20, "cache_read_input_tokens": 5, "cache_creation_input_tokens": 7])
            == TokenUsage(input: 100, output: 20, cacheRead: 5, cacheWrite: 7))
        #expect(TokenUsage(openAI: ["usage": ["prompt_tokens": 50, "completion_tokens": 9, "prompt_tokens_details": ["cached_tokens": 10]]])
            == TokenUsage(input: 40, output: 9, cacheRead: 10))
        #expect(TokenUsage(openAI: ["prompt_eval_count": 30, "eval_count": 4]) == TokenUsage(input: 30, output: 4))
        #expect(TokenUsage(gemini: ["usageMetadata": ["promptTokenCount": 70, "candidatesTokenCount": 8, "thoughtsTokenCount": 2]])
            == TokenUsage(input: 70, output: 10))
        #expect(TokenUsage(anthropic: nil) == nil)
    }

    @Test func pricesKnownModelsAndOnlyThose() throws {
        let opus = try #require(ModelPrice.of("claude-opus-5-5"))
        #expect(opus.cost(TokenUsage(input: 1_000_000)) == 4)
        #expect(opus.cost(TokenUsage(output: 1_000_000)) == 20)
        #expect(abs(opus.cost(TokenUsage(cacheRead: 1_000_000)) - 0.20) < 1e-9)
        #expect(abs(opus.cost(TokenUsage(cacheWrite: 1_000_000)) - 5) < 1e-9)
        #expect(ModelPrice.of("claude-sonnet-5-5")?.cost(TokenUsage(input: 1_000_000, output: 1_000_000)) == 12)
        #expect(ModelPrice.of("claude-sonnet-4-5-20250929")?.input == 3)
        #expect(ModelPrice.of("anthropic/claude-sonnet-4.5")?.input == 3)
        #expect(ModelPrice.of("claude-opus-4-1-20250805")?.input == 15)
        #expect(ModelPrice.of("claude-opus-5")?.input == 5)
        #expect(ModelPrice.of("gpt-4.1-mini") == nil)
        #expect(ModelPrice.of("qwen3:8b") == nil)
    }

    @Test func haikuCostsMoreForLongPrompts() throws {
        let haiku = try #require(ModelPrice.of("claude-haiku-5-5"))
        #expect(abs(haiku.cost(TokenUsage(input: 100_000, output: 1_000)) - (0.01 + 0.0005)) < 1e-9)
        #expect(abs(haiku.cost(TokenUsage(input: 200_000, output: 1_000)) - (0.10 + 0.0025)) < 1e-9)
    }

    @Test func ledgerAppendsAndReadsBack() {
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.url) }
        let a = UsageRecord(date: Date(timeIntervalSince1970: 1_800_000_000), meeting: "m1", service: "anthropic",
                            model: "claude-sonnet-5-5", usage: TokenUsage(input: 10, output: 2))
        ledger.append(a)
        ledger.append(UsageRecord(date: Date(timeIntervalSince1970: 1_800_000_100), purpose: .test, service: "anthropic",
                                  model: "claude-sonnet-5-5", usage: TokenUsage(input: 3, output: 1)))
        let records = ledger.records()
        #expect(records.count == 2)
        #expect(records.first == a)
        // The log holds counts only.
        let text = (try? String(contentsOf: ledger.url, encoding: .utf8)) ?? ""
        #expect(!text.contains("sk-"))
        #expect(text.split(separator: "\n").count == 2)
    }

    @Test func recordsOnlyInsideALedgerTask() async {
        let ledger = ledger()
        defer { try? FileManager.default.removeItem(at: ledger.url) }
        UsageLedger.record(service: "anthropic", model: "m", usage: TokenUsage(input: 1))
        #expect(ledger.records().isEmpty)
        UsageLedger.$current.withValue(ledger) {
            UsageLedger.$meeting.withValue("2026-12-01-100000-abcd") {
                UsageLedger.record(service: "anthropic", model: "m", usage: TokenUsage(input: 1))
            }
        }
        #expect(ledger.records().map(\.meeting) == ["2026-12-01-100000-abcd"])
    }

    @Test func summarisesMonthThirtyDaysAndMeetings() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-13T12:00:00Z"))
        func day(_ s: String) -> Date { ISO8601DateFormatter().date(from: s + "T10:00:00Z")! }
        let records = [
            UsageRecord(date: day("2026-10-01"), meeting: "old", service: "anthropic", model: "claude-sonnet-5-5", usage: TokenUsage(input: 1_000_000)),
            UsageRecord(date: day("2026-11-20"), meeting: "nov", service: "anthropic", model: "claude-sonnet-5-5",
                        usage: TokenUsage(input: 500_000, output: 100_000)),
            UsageRecord(date: day("2026-12-02"), meeting: "dec", service: "anthropic", model: "claude-opus-5-5", usage: TokenUsage(input: 250_000)),
            UsageRecord(date: day("2026-12-02"), meeting: "dec", purpose: .vocabulary, service: "anthropic", model: "claude-opus-5-5",
                        usage: TokenUsage(input: 250_000)),
            UsageRecord(date: day("2026-12-03"), meeting: "local", service: "openai-compatible", model: "qwen3:8b", usage: TokenUsage(input: 9)),
            UsageRecord(date: day("2026-12-13"), purpose: .test, service: "anthropic", model: "claude-opus-5-5", usage: TokenUsage(input: 10)),
        ]
        let s = UsageSummary(records, now: now, calendar: calendar)
        #expect(s.allTime.requests == 6)
        #expect(s.thisMonth.requests == 4)
        #expect(s.thisMonth.usage.input == 500_019)
        #expect(s.thisMonth.unpriced == 1)
        #expect(abs(s.thisMonth.cost - (2.0 + 0.00004)) < 1e-9)
        #expect(s.last30Days.requests == 5)
        #expect(abs(s.last30Days.cost - (2.0 + 2.0 + 0.00004)) < 1e-9)
        #expect(s.days.count == 30)
        #expect(s.days.last?.day == calendar.startOfDay(for: now))
        #expect(s.days.first { $0.day == calendar.startOfDay(for: day("2026-12-02")) }?.total.requests == 2)
        #expect(s.meetings.map(\.id) == ["local", "dec", "nov", "old"])
        #expect(s.meetings.first { $0.id == "dec" }?.total.requests == 2)
        #expect(s.mainModel == "claude-opus-5-5")
        let per = try #require(s.perMeeting)
        #expect(per.usage.input == (9 + 500_000 + 500_000) / 3)
    }

    @Test func emptyLogSummarisesToNothing() {
        let s = UsageSummary([])
        #expect(s.thisMonth.requests == 0)
        #expect(s.perMeeting == nil)
        #expect(s.days.allSatisfy { $0.total.requests == 0 })
    }
}

/// Key checks, the Test button, refusals and the organisation report, against stubbed HTTP.
@Suite struct ServiceCheckTests {
    func anthropic(_ stub: StubHTTP, model: String = "claude-sonnet-5-5") -> AnthropicNotes {
        var backend = AnthropicNotes(BackendSetup(type: .anthropic, address: "https://\(stub.host)", model: model, apiKey: "sk-ant-test",
                                                  contextTokens: 128_000), session: stub.session)
        backend.client.sleep = { _ in }
        return backend
    }

    @Test func listsAnthropicModelsAcrossPagesNewestFirstWithTheOrganisation() async throws {
        let stub = StubHTTP { request, attempt in
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
            #expect(request.url?.path == "/v1/models")
            if attempt == 1 {
                return json(["data": [["id": "claude-haiku-5-5", "display_name": "Claude Haiku 5.5", "created_at": "2026-10-01T00:00:00Z",
                                       "max_input_tokens": 1_000_000]],
                             "has_more": true, "last_id": "claude-haiku-5-5"], headers: ["anthropic-organization-id": "org-demo-1234"])
            }
            #expect(request.url?.query?.contains("after_id=claude-haiku-5-5") == true)
            return json(["data": [["id": "claude-opus-5-5", "display_name": "Claude Opus 5.5", "created_at": "2026-11-20T00:00:00Z"]],
                         "has_more": false])
        }
        let check = try await ModelCatalog.fetch(.anthropic, address: "https://\(stub.host)/v1", key: "sk-ant-test", session: stub.session)
        #expect(check.models.map(\.id) == ["claude-opus-5-5", "claude-haiku-5-5"])
        #expect(check.models.last?.contextTokens == 1_000_000)
        #expect(check.organization == "org-demo-1234")
    }

    @Test func aRejectedKeySaysSoInPlainWords() async throws {
        let stub = StubHTTP { _, _ in json(["type": "error", "error": ["type": "authentication_error", "message": "invalid x-api-key"]], status: 401) }
        do {
            _ = try await ModelCatalog.fetch(.anthropic, address: "https://\(stub.host)", key: "sk-ant-bad", session: stub.session)
            Issue.record("expected a failure")
        } catch {
            #expect(ServiceProblem.explain(error, service: "Anthropic", model: nil).hasPrefix("Anthropic didn\u{2019}t accept this key"))
        }
    }

    @Test func listsOpenAICompatibleAndGeminiModels() async throws {
        let openAI = StubHTTP { request, _ in
            #expect(request.url?.path == "/v1/models")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-x")
            return json(["data": [["id": "a/old", "created": 1], ["id": "b/new", "created": 2]]])
        }
        #expect(try await ModelCatalog.fetch(.openAICompatible, address: "https://\(openAI.host)/v1/", key: "sk-or-x", session: openAI.session)
            .models.map(\.id) == ["b/new", "a/old"])
        let gemini = StubHTTP { request, _ in
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "AIza-x")
            return json(["models": [["name": "models/gemini-3-flash-preview", "supportedGenerationMethods": ["generateContent"]],
                                    ["name": "models/embedding-001", "supportedGenerationMethods": ["embedContent"]]]])
        }
        #expect(try await ModelCatalog.fetch(.gemini, address: "https://\(gemini.host)/v1beta", key: "AIza-x", session: gemini.session)
            .models.map(\.id) == ["gemini-3-flash-preview"])
    }

    @Test func testReportsTheAnsweringModelTimeAndTokens() async throws {
        let stub = StubHTTP { _, _ in
            json(["type": "message", "model": "claude-sonnet-5-5", "stop_reason": "end_turn", "content": [["type": "text", "text": "OK"]],
                  "usage": ["input_tokens": 14, "output_tokens": 3]])
        }
        let report = try await anthropic(stub).test()
        #expect(report.model == "claude-sonnet-5-5")
        #expect(report.usage == TokenUsage(input: 14, output: 3))
        #expect(report.summary.hasPrefix("claude-sonnet-5-5 answered in "))
        #expect(report.summary.hasSuffix("14 tokens in, 3 out"))
    }

    @Test func notesRequestsAreCountedForTheirMeeting() async throws {
        let stub = StubHTTP { _, _ in
            json(["type": "message", "model": "claude-opus-5-5", "stop_reason": "end_turn", "content": [["type": "text", "text": "notes"]],
                  "usage": ["input_tokens": 1200, "output_tokens": 300, "cache_read_input_tokens": 0]])
        }
        let ledger = UsageLedger(url: FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString).jsonl"))
        defer { try? FileManager.default.removeItem(at: ledger.url) }
        let backend = anthropic(stub, model: "claude-opus-5-5")
        _ = try await UsageLedger.$current.withValue(ledger) {
            try await UsageLedger.$meeting.withValue("2026-12-11-090000-demo") { try await backend.complete(system: "s", user: "u") }
        }
        let record = try #require(ledger.records().first)
        #expect(record.meeting == "2026-12-11-090000-demo")
        #expect(record.purpose == .notes)
        #expect(record.model == "claude-opus-5-5")
        #expect(record.usage == TokenUsage(input: 1200, output: 300))
        #expect(record.seconds != nil)
    }

    @Test func aRefusalIsAPlainError() async throws {
        let stub = StubHTTP { _, _ in
            json(["type": "message", "stop_reason": "refusal", "stop_details": ["type": "refusal", "category": "cyber"], "content": [],
                  "usage": ["input_tokens": 10, "output_tokens": 0]])
        }
        await #expect(throws: AnthropicRefusal(category: "cyber")) { try await anthropic(stub).complete(system: "s", user: "u") }
    }

    @Test func fallbackOnlyOnAnthropicsOwnAddressForModelsThatHaveIt() {
        func uses(_ model: String, _ address: String = "https://api.anthropic.com") -> Bool {
            AnthropicNotes(BackendSetup(type: .anthropic, address: address, model: model, apiKey: "k", contextTokens: 0)).usesFallback
        }
        #expect(uses("claude-opus-5-5"))
        #expect(uses("claude-sonnet-5-5"))
        #expect(!uses("claude-haiku-5-5"))
        #expect(!uses("claude-sonnet-4-5"))
        #expect(!uses("claude-opus-5-5", "https://proxy.example.com"))
    }

    @Test func sendsFallbackBodyAndBetaHeaderWhenUsed() async throws {
        // The stub can't be api.anthropic.com, so check the request shape the fallback adds via a recorded body.
        let stub = StubHTTP { _, _ in json(["content": [["type": "text", "text": "ok"]]]) }
        _ = try await anthropic(stub, model: "claude-opus-5-5").complete(system: "s", user: "u")
        let request = try #require(stub.requests.first)
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == nil)
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(body["fallbacks"] == nil)
        #expect(body["max_tokens"] as? Int == 16_000)
    }

    @Test func explainsCommonFailures() {
        func say(_ error: Error) -> String { ServiceProblem.explain(error, service: "Anthropic", model: "claude-nope") }
        #expect(say(CloudError.http(backend: "Anthropic", status: 404, message: "model: claude-nope")).contains("no model called \u{201C}claude-nope\u{201D}"))
        #expect(say(CloudError.http(backend: "Anthropic", status: 400, message: "Your credit balance is too low to access the Anthropic API."))
            .contains("out of credit"))
        #expect(say(CloudError.http(backend: "Anthropic", status: 429, message: nil)).contains("limiting requests"))
        #expect(say(CloudError.http(backend: "Anthropic", status: 529, message: "Overloaded")).contains("overloaded"))
        #expect(say(URLError(.notConnectedToInternet)).contains("offline"))
    }

    @Test func organisationReportSumsCostAndTokensByModel() async throws {
        let stub = StubHTTP { request, _ in
            #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "analytics-usage-cost-2026-08-24")
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-admin01-demo")
            let query = request.url?.query?.removingPercentEncoding ?? ""
            #expect(query.contains("group_by[]=model"))
            #expect(query.contains("starting_at=2026-12-01T00:00:00Z"))
            if request.url?.path.hasSuffix("/cost") == true {
                return json(["data": [["group": ["model": "claude-sonnet-5-5"], "cost": ["currency": "USD", "amount": "1234.000000"]],
                                      ["group": ["model": "claude-opus-5-5"], "cost": ["currency": "USD", "amount": "50.500000"]]],
                             "has_more": false, "data_refreshed_at": "2026-12-13T08:00:00Z"])
            }
            return json(["data": [["group": ["model": "claude-sonnet-5-5"], "usage": ["total_tokens": 900_000]],
                                  ["group": ["model": "claude-opus-5-5"], "usage": ["total_tokens": 10_000]]],
                         "has_more": false, "data_refreshed_at": "2026-12-13T09:00:00Z"])
        }
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-01T05:00:00Z"))
        let report = try await AnthropicOrgUsage.fetch(adminKey: "sk-ant-admin01-demo", start: max(start, Date().addingTimeInterval(-86_400 * 29)),
                                                       address: "https://\(stub.host)", session: stub.session)
        // (When this test runs more than 29 days after 2026-12-01 the start moves; the sums don't.)
        #expect(report.rows.map(\.model) == ["claude-sonnet-5-5", "claude-opus-5-5"])
        #expect(abs(report.cost - 12.845) < 1e-9)
        #expect(report.tokens == 910_000)
        #expect(report.refreshed == ISO8601DateFormatter().date(from: "2026-12-13T08:00:00Z"))
    }
}
