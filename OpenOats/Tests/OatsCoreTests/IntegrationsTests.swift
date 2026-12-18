import Foundation
@testable import OatsCore
import Testing

/// Seam 3: Send to… builds each service's request from a Meeting file and maps failures to one sentence. Stubbed HTTP only.
@Suite struct IntegrationsTests {
    static let payload = IntegrationPayload(MeetingText(markdown: MeetingTextTests.file), folders: ["Keycloak"])
    static let secret = "demo-secret-0123456789"

    static func body(_ request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
    }

    static func ok(_ json: String) -> StubHTTP.Respond { { _, _ in (200, [:], Data(json.utf8)) } }

    /// The secret is only ever in a header, never the URL or the body.
    static func expectSecretOnlyInHeaders(_ request: URLRequest) {
        let url = request.url?.absoluteString ?? "", body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(url.range(of: secret) == nil)
        #expect(body.range(of: secret) == nil)
    }

    // MARK: Requests

    @Test func payloadIsTextFromTheMeetingFileWithoutTheTranscript() {
        let p = Self.payload
        #expect(p.title == "Weekly Product Sync")
        #expect(p.participants == ["Jane Cooper", "Marcus Lee"])
        #expect(p.actionItems == ["Marcus: move export to a background job", "Ship on Thursday if the fix lands"])
        #expect(p.notes.contains("Keycloak") && !p.notes.contains("Morning both"))
        #expect(p.transcript == nil)
        #expect(IntegrationPayload(MeetingText(markdown: MeetingTextTests.file), folders: [], transcript: true).transcript?.contains("Morning both") == true)
    }

    @Test func webhookPostsTheJSONWithTheSecretInAHeader() throws {
        let request = try #require(IntegrationRequests.webhook(Self.payload, url: "https://hooks.example.com/oats", secret: Self.secret))
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://hooks.example.com/oats")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "X-BettrOats-Secret") == Self.secret)
        Self.expectSecretOnlyInHeaders(request)
        let body = Self.body(request)
        #expect(Set(body.keys) == ["title", "date", "participants", "notes", "actionItems", "folders"])
        #expect(body["title"] as? String == "Weekly Product Sync")
        #expect(body["date"] as? String == "2026-11-18T15:00:12Z")
        #expect(body["folders"] as? [String] == ["Keycloak"])
        #expect((body["actionItems"] as? [String])?.count == 2)
        #expect(IntegrationRequests.webhook(Self.payload, url: "https://hooks.example.com/oats", secret: nil)?
            .value(forHTTPHeaderField: "X-BettrOats-Secret") == nil)
        #expect(IntegrationRequests.webhook(Self.payload, url: "hooks.example.com", secret: nil) == nil)
    }

    @Test func notionCreatesAPageWithTheNotesAsBlocks() throws {
        let link = "https://www.notion.so/example/Meetings-0123456789abcdef0123456789abcdef?v=1"
        let request = try #require(IntegrationRequests.notionPage(Self.payload, parent: link, isPage: false, token: Self.secret))
        #expect(request.url?.absoluteString == "https://api.notion.com/v1/pages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.secret)")
        #expect(request.value(forHTTPHeaderField: "Notion-Version") == IntegrationRequests.notionVersion)
        Self.expectSecretOnlyInHeaders(request)
        let body = Self.body(request)
        #expect((body["parent"] as? [String: String]) == ["database_id": "01234567-89ab-cdef-0123-456789abcdef"])
        let title = ((body["properties"] as? [String: Any])?["title"] as? [String: Any])?["title"] as? [[String: Any]]
        #expect((title?.first?["text"] as? [String: String])?["content"] == "Weekly Product Sync")
        let blocks = try #require(body["children"] as? [[String: Any]])
        #expect(blocks.map { $0["type"] as? String } == [
            "paragraph", "heading_2", "bulleted_list_item", "bulleted_list_item", "bulleted_list_item", "to_do", "to_do", "to_do", "paragraph",
        ])
        let first = (blocks[0]["paragraph"] as? [String: Any])?["rich_text"] as? [[String: Any]]
        #expect((first?.first?["text"] as? [String: String])?["content"] == "2026-11-18 · With Jane Cooper and Marcus Lee")
        #expect((blocks[6]["to_do"] as? [String: Any])?["checked"] as? Bool == true)

        let page = try #require(IntegrationRequests.notionPage(Self.payload, parent: "0123456789abcdef0123456789abcdef", isPage: true, token: "t"))
        #expect(Self.body(page)["parent"] as? [String: String] == ["page_id": "01234567-89ab-cdef-0123-456789abcdef"])
        #expect(IntegrationRequests.notionPage(Self.payload, parent: "not an id", isPage: false, token: "t") == nil)
    }

    @Test func notionSendsLongNotesInChunksOf100() async throws {
        var long = Self.payload
        long.notes = (1...150).map { "- point \($0)" }.joined(separator: "\n")
        let stub = StubHTTP { request, _ in
            request.url!.path.hasSuffix("/pages")
                ? (200, [:], Data(#"{"id":"page-1","url":"https://www.notion.so/example/page-1"}"#.utf8)) : (200, [:], Data("{}".utf8))
        }
        var settings = IntegrationSettings()
        settings.notionParent = "0123456789abcdef0123456789abcdef"
        let result = await IntegrationSender(settings: settings, secret: Self.secret, session: stub.session, base: URL(string: "https://\(stub.host)")!)
            .send(.notion, long)
        #expect(result == IntegrationResult(links: ["https://www.notion.so/example/page-1"]))
        #expect(stub.requests.map { $0.httpMethod! } == ["POST", "PATCH"])
        #expect(stub.requests[1].url?.path == "/v1/blocks/page-1/children")
        #expect((Self.body(stub.requests[0])["children"] as? [Any])?.count == 100)
        #expect((Self.body(stub.requests[1])["children"] as? [Any])?.count == 51)
    }

    @Test func linearMakesOneIssuePerChosenItemAfterFindingTheTeam() async throws {
        let stub = StubHTTP { request, _ in
            let query = Self.body(request)["query"] as? String ?? ""
            if query.contains("teams") { return (200, [:], Data(#"{"data":{"teams":{"nodes":[{"id":"team-uuid"}]}}}"#.utf8)) }
            return (200, [:], Data(#"{"data":{"issueCreate":{"success":true,"issue":{"identifier":"ENG-7","url":"https://linear.app/example/issue/ENG-7"}}}}"#.utf8))
        }
        var settings = IntegrationSettings()
        settings.linearTeam = "eng"
        let result = await IntegrationSender(settings: settings, secret: Self.secret, session: stub.session, base: URL(string: "https://\(stub.host)")!)
            .send(.linear, Self.payload, items: [2])
        #expect(result == IntegrationResult(links: ["https://linear.app/example/issue/ENG-7"], sent: [2]))
        #expect(stub.requests.count == 2)
        let lookup = stub.requests[0], create = stub.requests[1]
        #expect(lookup.url?.path == "/graphql" && (Self.body(lookup)["variables"] as? [String: String]) == ["key": "ENG"])
        #expect(create.value(forHTTPHeaderField: "Authorization") == Self.secret)
        Self.expectSecretOnlyInHeaders(create)
        let input = (Self.body(create)["variables"] as? [String: Any])?["input"] as? [String: String]
        #expect(input == ["teamId": "team-uuid", "title": "Ship on Thursday if the fix lands",
                          "description": "From the Meeting “Weekly Product Sync” on 2026-11-18 with Jane Cooper and Marcus Lee."])
        // An id needs no lookup.
        let requests = IntegrationRequests.linearIssues(Self.payload, items: [1, 2, 9], teamID: "t", apiKey: "k")
        #expect(requests.count == 2)
    }

    @Test func jiraMakesOneTaskPerChosenItemWithBasicAuth() throws {
        let requests = IntegrationRequests.jiraIssues(Self.payload, items: [1], site: "https://example.atlassian.net/jira/your-work",
                                                      email: "jane@example.com", project: "key", token: Self.secret)
        let request = try #require(requests.first)
        #expect(requests.count == 1)
        #expect(request.url?.absoluteString == "https://example.atlassian.net/rest/api/3/issue")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("jane@example.com:\(Self.secret)".utf8).base64EncodedString())
        Self.expectSecretOnlyInHeaders(request)
        let fields = try #require(Self.body(request)["fields"] as? [String: Any])
        #expect(fields["summary"] as? String == "Marcus: move export to a background job")
        #expect(fields["project"] as? [String: String] == ["key": "KEY"])
        #expect(fields["issuetype"] as? [String: String] == ["name": "Task"])
        #expect((fields["description"] as? [String: Any])?["type"] as? String == "doc")
        #expect(IntegrationRequests.jiraBase("example.atlassian.net")?.absoluteString == "https://example.atlassian.net")
    }

    @Test func jiraSendsAndLinksToTheIssue() async {
        let stub = StubHTTP(Self.ok(#"{"id":"10001","key":"KEY-12"}"#))
        var settings = IntegrationSettings()
        (settings.jiraSite, settings.jiraEmail, settings.jiraProject) = ("example.atlassian.net", "jane@example.com", "KEY")
        let result = await IntegrationSender(settings: settings, secret: Self.secret, session: stub.session, base: URL(string: "https://\(stub.host)")!)
            .send(.jira, Self.payload, items: [1, 2])
        #expect(result.sent == [1, 2] && result.error == nil)
        #expect(result.links.first == "https://\(stub.host)/browse/KEY-12")
    }

    // MARK: Errors

    func webhookSettings() -> IntegrationSettings {
        var s = IntegrationSettings()
        s.webhookURL = "https://hooks.example.com/oats"
        return s
    }

    @Test func errorsAreOnePlainSentence() async {
        for (status, sentence) in [
            (401, "Webhook didn't accept the request. Check it in Settings › Integrations."),
            (404, "Nothing answered at the webhook address. Check it in Settings › Integrations."),
            (500, "Webhook refused it (HTTP 500): boom"),
        ] {
            let stub = StubHTTP { _, _ in (status, [:], Data(#"{"message":"boom"}"#.utf8)) }
            var s = webhookSettings()
            s.webhookURL = stub.base
            let result = await IntegrationSender(settings: s, secret: nil, session: stub.session).send(.webhook, Self.payload)
            #expect(result.error == sentence)
            #expect(stub.requests.count == 1) // never retried on its own
        }
        let down = StubHTTP { _, _ in throw URLError(.notConnectedToInternet) }
        var s = webhookSettings()
        s.webhookURL = down.base
        #expect(await IntegrationSender(settings: s, secret: nil, session: down.session).send(.webhook, Self.payload).error
            == "Couldn't reach Webhook. Check your internet connection and try again.")
        #expect(IntegrationError.status(.notion, 404, nil).localizedDescription.hasPrefix("Notion couldn't find that database or page."))
        #expect(IntegrationError.status(.linear, 401, nil).localizedDescription == "Linear didn't accept the API key. Check it in Settings › Integrations.")
    }

    @Test func linearReportsGraphQLErrorsAndAMissingTeam() async {
        var settings = IntegrationSettings()
        settings.linearTeam = "ENG"
        let auth = StubHTTP { _, _ in (400, [:], Data(#"{"errors":[{"message":"Authentication required, not authenticated"}]}"#.utf8)) }
        #expect(await IntegrationSender(settings: settings, secret: "k", session: auth.session, base: URL(string: "https://\(auth.host)")!)
            .send(.linear, Self.payload, items: [1]).error == "Linear didn't accept the API key. Check it in Settings › Integrations.")
        let none = StubHTTP(Self.ok(#"{"data":{"teams":{"nodes":[]}}}"#))
        #expect(await IntegrationSender(settings: settings, secret: "k", session: none.session, base: URL(string: "https://\(none.host)")!)
            .send(.linear, Self.payload, items: [1]).error == "Linear has no team with the key ENG. Check it in Settings › Integrations.")
    }

    @Test func aPartFailureSaysWhatWent() async {
        let stub = StubHTTP { _, attempt in attempt == 1 ? (201, [:], Data(#"{"key":"KEY-1"}"#.utf8)) : (500, [:], Data()) }
        var settings = IntegrationSettings()
        (settings.jiraSite, settings.jiraEmail, settings.jiraProject) = ("example.atlassian.net", "jane@example.com", "KEY")
        let result = await IntegrationSender(settings: settings, secret: "t", session: stub.session, base: URL(string: "https://\(stub.host)")!)
            .send(.jira, Self.payload, items: [1, 2])
        #expect(result.sent == [1] && result.error == "Jira refused it (HTTP 500).")
    }

    // MARK: Settings

    @Test func onlyConfiguredIntegrationsAreOffered() {
        let secrets = MemorySecrets()
        var s = IntegrationSettings()
        #expect(s.configured(secrets: secrets).isEmpty)
        s.linearTeam = "ENG" // no key yet
        s.webhookURL = "hooks.example.com" // not an address
        #expect(s.configured(secrets: secrets).isEmpty)
        s.webhookURL = "https://hooks.example.com/oats"
        secrets.setSecret("lin_api_demo", Integration.linear.secretAccount)
        secrets.setSecret("notion-demo", Integration.notion.secretAccount) // but no parent
        #expect(s.configured(secrets: secrets) == [.webhook, .linear])
    }

    @Test func unconfiguredSendsNothing() async {
        let stub = StubHTTP(Self.ok("{}"))
        let result = await IntegrationSender(settings: IntegrationSettings(), secret: nil, session: stub.session).send(.jira, Self.payload, items: [1])
        #expect(result.error == "Jira isn't set up. Fill it in under Settings › Integrations.")
        #expect(stub.requests.isEmpty)
    }

    @Test func oldSettingsStillLoad() throws {
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"mcpWrite":true}"#.utf8))
        #expect(old.integrations == IntegrationSettings() && old.mcpWrite && !old.findByMeaning)
        let partial = try JSONDecoder().decode(Settings.self, from: Data(#"{"integrations":{"webhookURL":"https://hooks.example.com/x"}}"#.utf8))
        #expect(partial.integrations.webhookURL == "https://hooks.example.com/x" && !partial.integrations.webhookTranscript)
        var s = Settings()
        s.integrations.jiraProject = "KEY"
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func thereIsNoSlack() {
        #expect(Integration.allCases == [.webhook, .notion, .linear, .jira])
        #expect(!Integration.allCases.contains { "\($0.rawValue) \($0.name) \($0.secretAccount)".lowercased().contains("slack") })
    }

    @Test func resultRoundTripsAsAJSONLine() {
        let result = IntegrationResult(links: ["https://linear.app/example/issue/ENG-7"], sent: [1], error: nil)
        #expect(IntegrationResult(json: result.json) == result)
        #expect(!result.json.contains("\n"))
    }
}
