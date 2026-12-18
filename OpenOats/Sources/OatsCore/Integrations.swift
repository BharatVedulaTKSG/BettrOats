import Foundation

/// Where a Meeting's Notes can be sent, only when the user clicks Send to…: a webhook of their own, a Notion page, or
/// Linear/Jira issues for chosen action items. Only text leaves the Mac (title, date, people, Notes, action items, and
/// the Transcript only for a webhook that opted in). Sending runs in an `oats send` child; secrets stay in the Keychain.
public enum Integration: String, Codable, CaseIterable, Sendable, Identifiable {
    case webhook, notion, linear, jira

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .webhook: "Webhook"
        case .notion: "Notion"
        case .linear: "Linear"
        case .jira: "Jira"
        }
    }

    /// The Keychain account of its secret (webhook secret, Notion token, Linear API key, Jira API token).
    public var secretAccount: String { "v2.integration.\(rawValue)" }

    /// Linear and Jira make one issue per chosen action item; the others send the whole Notes.
    public var sendsActionItems: Bool { self == .linear || self == .jira }
}

/// What each integration needs besides its secret. Empty fields = not set up, and then it isn't offered anywhere.
public struct IntegrationSettings: Codable, Sendable, Equatable {
    public var webhookURL = ""
    /// Also send the Transcript to the webhook. Off by default.
    public var webhookTranscript = false
    /// A Notion database or page id (or its link).
    public var notionParent = ""
    public var notionParentIsPage = false
    /// A Linear team key ("ENG") or id.
    public var linearTeam = ""
    /// `example.atlassian.net`.
    public var jiraSite = ""
    public var jiraEmail = ""
    public var jiraProject = ""

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        webhookURL = try c.decodeIfPresent(String.self, forKey: .webhookURL) ?? ""
        webhookTranscript = try c.decodeIfPresent(Bool.self, forKey: .webhookTranscript) ?? false
        notionParent = try c.decodeIfPresent(String.self, forKey: .notionParent) ?? ""
        notionParentIsPage = try c.decodeIfPresent(Bool.self, forKey: .notionParentIsPage) ?? false
        linearTeam = try c.decodeIfPresent(String.self, forKey: .linearTeam) ?? ""
        jiraSite = try c.decodeIfPresent(String.self, forKey: .jiraSite) ?? ""
        jiraEmail = try c.decodeIfPresent(String.self, forKey: .jiraEmail) ?? ""
        jiraProject = try c.decodeIfPresent(String.self, forKey: .jiraProject) ?? ""
    }

    public func isConfigured(_ integration: Integration, secret: String?) -> Bool {
        let has = { (s: String?) in !(s ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        switch integration {
        case .webhook: return IntegrationRequests.httpURL(webhookURL) != nil
        case .notion: return has(secret) && IntegrationRequests.notionID(notionParent) != nil
        case .linear: return has(secret) && has(linearTeam)
        case .jira: return has(secret) && IntegrationRequests.jiraBase(jiraSite) != nil && has(jiraEmail) && has(jiraProject)
        }
    }

    /// The integrations filled in enough to send, in menu order.
    public func configured(secrets: any SecretStore) -> [Integration] {
        Integration.allCases.filter { isConfigured($0, secret: secrets.secret($0.secretAccount)) }
    }
}

/// The text that leaves the Mac. Built from the Meeting file; never audio.
public struct IntegrationPayload: Codable, Sendable, Equatable {
    public var title: String
    public var date: Date?
    public var participants: [String]
    public var notes: String
    public var actionItems: [String]
    public var folders: [String]
    /// Only for a webhook that opted in.
    public var transcript: String?

    public init(title: String, date: Date?, participants: [String], notes: String, actionItems: [String], folders: [String],
                transcript: String? = nil) {
        self.title = title
        self.date = date
        self.participants = participants
        self.notes = notes
        self.actionItems = actionItems
        self.folders = folders
        self.transcript = transcript
    }

    public init(_ text: MeetingText, folders: [String], transcript: Bool = false) {
        self.init(title: text.title, date: text.date, participants: text.participants, notes: text.notes,
                  actionItems: text.actionItems, folders: folders, transcript: transcript ? text.transcriptText : nil)
    }

    /// What Settings › Integrations › Send Test sends.
    public static let test = IntegrationPayload(
        title: "Test from BettrOats", date: Date(timeIntervalSince1970: 1_763_276_520), participants: ["Jane Cooper"],
        notes: "## Summary\n\nThis is a test. Your Meetings' Notes will arrive like this.\n\n- [ ] Nothing to do", actionItems: ["Nothing to do"],
        folders: [])

    /// "From “Weekly Sync” on 2025-11-16 with Jane Cooper and Marcus Lee." for an issue's description.
    var origin: String {
        var s = "From the Meeting “\(title)”"
        if let date { s += " on \(date.formatted(.iso8601.year().month().day()))" }
        if !participants.isEmpty { s += " with \(MeetingText.list(participants))" }
        return s + "."
    }
}

/// The requests each integration sends, built without touching the network (so they can be checked in tests).
public enum IntegrationRequests {
    public static let notionVersion = "2022-06-28"

    static func json(_ object: Any) -> Data { (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data() }

    static func post(_ url: URL, _ body: Data, _ headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        return request
    }

    /// An http(s) address with a host, or nil.
    public static func httpURL(_ string: String) -> URL? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              !(url.host ?? "").isEmpty else { return nil }
        return url
    }

    // MARK: Webhook

    /// POST the payload as JSON; the optional secret goes in the `X-BettrOats-Secret` header, never the body or URL.
    public static func webhook(_ payload: IntegrationPayload, url: String, secret: String?) -> URLRequest? {
        guard let url = httpURL(url) else { return nil }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var headers: [String: String] = [:]
        if let secret, !secret.isEmpty { headers["X-BettrOats-Secret"] = secret }
        return post(url, (try? encoder.encode(payload)) ?? Data(), headers)
    }

    // MARK: Notion

    /// The 32-hex id in a Notion id or link, dashed; nil if there is none.
    public static func notionID(_ string: String) -> String? {
        let path = string.trimmingCharacters(in: .whitespaces).components(separatedBy: "?").first ?? ""
        let hex = path.replacingOccurrences(of: "-", with: "")
        guard let range = hex.range(of: "[0-9a-fA-F]{32}$", options: .regularExpression) else { return nil }
        let id = hex[range].lowercased()
        let cut = [8, 4, 4, 4, 12].reduce(into: (parts: [String](), rest: Substring(id))) { acc, n in
            acc.parts.append(String(acc.rest.prefix(n)))
            acc.rest = acc.rest.dropFirst(n)
        }
        return cut.parts.joined(separator: "-")
    }

    static func notionHeaders(_ token: String) -> [String: String] {
        ["Authorization": "Bearer \(token)", "Notion-Version": notionVersion]
    }

    static func richText(_ text: String) -> [[String: Any]] {
        // Notion caps one text object at 2000 characters.
        stride(from: 0, to: max(text.count, 1), by: 2000).map { start in
            let piece = String(text.dropFirst(start).prefix(2000))
            return ["type": "text", "text": ["content": piece]]
        }
    }

    /// The Notes' Markdown as Notion blocks: headings, to-dos, bullets, numbered items and paragraphs.
    public static func notionBlocks(_ markdown: String) -> [[String: Any]] {
        markdown.components(separatedBy: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line != "---" else { return nil }
            func block(_ type: String, _ text: String, _ extra: [String: Any] = [:]) -> [String: Any] {
                ["object": "block", "type": type, type: extra.merging(["rich_text": richText(MeetingText.plainInline(text))]) { $1 }]
            }
            for (mark, type) in [("### ", "heading_3"), ("## ", "heading_2"), ("# ", "heading_1")] where line.hasPrefix(mark) {
                return block(type, String(line.dropFirst(mark.count)))
            }
            for box in ["- [ ] ", "* [ ] ", "+ [ ] "] where line.hasPrefix(box) { return block("to_do", String(line.dropFirst(6)), ["checked": false]) }
            for box in ["- [x] ", "- [X] ", "* [x] ", "* [X] "] where line.hasPrefix(box) { return block("to_do", String(line.dropFirst(6)), ["checked": true]) }
            for mark in ["- ", "* ", "+ "] where line.hasPrefix(mark) { return block("bulleted_list_item", String(line.dropFirst(2))) }
            if let r = line.range(of: #"^\d+[.)] "#, options: .regularExpression) { return block("numbered_list_item", String(line[r.upperBound...])) }
            if line.hasPrefix("> ") { return block("quote", String(line.dropFirst(2))) }
            return block("paragraph", line)
        }
    }

    /// Notion takes at most 100 blocks per request: the page with the first 100, then `notionAppend` for the rest.
    public static func notionBlockChunks(_ payload: IntegrationPayload) -> [[[String: Any]]] {
        var meta: [String] = []
        if let date = payload.date { meta.append(date.formatted(.iso8601.year().month().day())) }
        if !payload.participants.isEmpty { meta.append("With " + MeetingText.list(payload.participants)) }
        let blocks = (meta.isEmpty ? [] : [["object": "block", "type": "paragraph", "paragraph": ["rich_text": richText(meta.joined(separator: " · "))]]])
            + notionBlocks(payload.notes)
        return stride(from: 0, to: blocks.count, by: 100).map { Array(blocks[$0..<min($0 + 100, blocks.count)]) }
    }

    /// Creates a page titled after the Meeting under a database or a page. The title property's id is `title` in both.
    public static func notionPage(_ payload: IntegrationPayload, parent: String, isPage: Bool, token: String,
                                  base: URL = URL(string: "https://api.notion.com")!) -> URLRequest? {
        guard let id = notionID(parent) else { return nil }
        let body: [String: Any] = [
            "parent": [isPage ? "page_id" : "database_id": id],
            "properties": ["title": ["title": richText(payload.title)]],
            "children": notionBlockChunks(payload).first ?? [],
        ]
        return post(base.appendingPathComponent("v1/pages"), json(body), notionHeaders(token))
    }

    public static func notionAppend(page: String, blocks: [[String: Any]], token: String,
                                    base: URL = URL(string: "https://api.notion.com")!) -> URLRequest {
        var request = post(base.appendingPathComponent("v1/blocks/\(page)/children"), json(["children": blocks]), notionHeaders(token))
        request.httpMethod = "PATCH"
        return request
    }

    // MARK: Linear

    public static let linearCreate = "mutation($input: IssueCreateInput!) { issueCreate(input: $input) { success issue { identifier url } } }"
    public static let linearTeams = "query($key: String!) { teams(filter: { key: { eq: $key } }) { nodes { id } } }"

    static func isUUID(_ s: String) -> Bool { UUID(uuidString: s) != nil }

    static func linear(_ query: String, _ variables: [String: Any], key: String, base: URL) -> URLRequest {
        // A personal API key goes in Authorization as it is (no "Bearer").
        post(base.appendingPathComponent("graphql"), json(["query": query, "variables": variables]), ["Authorization": key])
    }

    /// Looks up a team id by its key ("ENG"); not needed when the setting is already an id.
    public static func linearTeamLookup(key teamKey: String, apiKey: String, base: URL = URL(string: "https://api.linear.app")!) -> URLRequest {
        linear(linearTeams, ["key": teamKey.trimmingCharacters(in: .whitespaces).uppercased()], key: apiKey, base: base)
    }

    /// One issue per chosen action item.
    public static func linearIssues(_ payload: IntegrationPayload, items: [Int], teamID: String, apiKey: String,
                                    base: URL = URL(string: "https://api.linear.app")!) -> [URLRequest] {
        chosen(payload, items).map { item in
            linear(linearCreate, ["input": ["teamId": teamID, "title": String(item.prefix(255)), "description": payload.origin]], key: apiKey, base: base)
        }
    }

    // MARK: Jira

    /// `https://example.atlassian.net` from `example.atlassian.net`, a link into it, or the full address.
    public static func jiraBase(_ site: String) -> URL? {
        var s = site.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let url = httpURL(s), let host = url.host else { return nil }
        return URL(string: "\(url.scheme ?? "https")://\(host)\(url.port.map { ":\($0)" } ?? "")")
    }

    /// One Task per chosen action item, with Basic auth (email:token).
    public static func jiraIssues(_ payload: IntegrationPayload, items: [Int], site: String, email: String, project: String,
                                  token: String) -> [URLRequest] {
        guard let base = jiraBase(site) else { return [] }
        let auth = "Basic " + Data("\(email.trimmingCharacters(in: .whitespaces)):\(token)".utf8).base64EncodedString()
        return chosen(payload, items).map { item in
            let fields: [String: Any] = [
                "project": ["key": project.trimmingCharacters(in: .whitespaces).uppercased()],
                "summary": String(item.prefix(255)),
                "issuetype": ["name": "Task"],
                "description": ["type": "doc", "version": 1, "content": [
                    ["type": "paragraph", "content": [["type": "text", "text": payload.origin]]],
                ]],
            ]
            return post(base.appendingPathComponent("rest/api/3/issue"), json(["fields": fields]),
                        ["Authorization": auth, "Accept": "application/json"])
        }
    }

    /// The action items at 1-based `items`, in order; out-of-range numbers are skipped.
    static func chosen(_ payload: IntegrationPayload, _ items: [Int]) -> [String] {
        items.compactMap { payload.actionItems.indices.contains($0 - 1) ? payload.actionItems[$0 - 1] : nil }
    }
}

/// What a send did: links to what was made, which action items went (1-based), and one plain sentence if it failed.
public struct IntegrationResult: Codable, Sendable, Equatable {
    public var links: [String] = []
    public var sent: [Int] = []
    public var error: String?

    public init(links: [String] = [], sent: [Int] = [], error: String? = nil) {
        self.links = links
        self.sent = sent
        self.error = error
    }

    public var json: String { (try? String(decoding: JSONEncoder().encode(self), as: UTF8.self)) ?? #"{"error":"Couldn't send it."}"# }

    public init?(json: String) {
        guard let value = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else { return nil }
        self = value
    }
}

/// Why a send failed, as one plain sentence.
public enum IntegrationError: LocalizedError, Equatable {
    case notConfigured(Integration)
    case status(Integration, Int, String?)
    case offline(Integration)
    case refused(Integration, String)
    case unreadable(Integration)
    case noTeam(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let i): "\(i.name) isn't set up. Fill it in under Settings › Integrations."
        case .status(let i, 401, _), .status(let i, 403, _):
            "\(i.name) didn't accept the \(i == .webhook ? "request" : i == .linear ? "API key" : "token"). Check it in Settings › Integrations."
        case .status(let i, 404, _):
            switch i {
            case .webhook: "Nothing answered at the webhook address. Check it in Settings › Integrations."
            case .notion: "Notion couldn't find that database or page. Check the id, and share the page with your Notion integration."
            case .linear: "Linear couldn't find that team. Check it in Settings › Integrations."
            case .jira: "Jira couldn't find that site or project. Check them in Settings › Integrations."
            }
        case .status(let i, let code, let message): "\(i.name) refused it (HTTP \(code))" + (message.map { ": \($0)" } ?? ".")
        case .offline(let i): "Couldn't reach \(i.name). Check your internet connection and try again."
        case .refused(let i, let message): "\(i.name) refused it: \(message)"
        case .unreadable(let i): "\(i.name) sent back an answer BettrOats couldn't read."
        case .noTeam(let key): "Linear has no team with the key \(key). Check it in Settings › Integrations."
        }
    }
}

/// Sends a payload to one integration. One attempt per request (the user has Retry), so an issue is never made twice.
public struct IntegrationSender: Sendable {
    public var settings: IntegrationSettings
    public var secret: String?
    public var session: URLSession
    /// Overrides for tests (a `StubHTTP` host); nil = the real service.
    public var base: URL?

    public init(settings: IntegrationSettings, secret: String?, session: URLSession = URLSession(configuration: .ephemeral), base: URL? = nil) {
        self.settings = settings
        self.secret = secret
        self.session = session
        self.base = base
    }

    /// Sends, never throws: what went, and the error sentence if something didn't. `items` are 1-based action items.
    public func send(_ integration: Integration, _ payload: IntegrationPayload, items: [Int] = []) async -> IntegrationResult {
        var result = IntegrationResult()
        do {
            guard settings.isConfigured(integration, secret: secret) else { throw IntegrationError.notConfigured(integration) }
            let secret = secret ?? ""
            switch integration {
            case .webhook:
                var payload = payload
                if !settings.webhookTranscript { payload.transcript = nil }
                guard let request = IntegrationRequests.webhook(payload, url: settings.webhookURL, secret: secret) else {
                    throw IntegrationError.notConfigured(integration)
                }
                _ = try await fetch(request, integration)
            case .notion:
                let base = base ?? URL(string: "https://api.notion.com")!
                guard let request = IntegrationRequests.notionPage(payload, parent: settings.notionParent, isPage: settings.notionParentIsPage,
                                                                   token: secret, base: base) else { throw IntegrationError.notConfigured(integration) }
                let page = try object(try await fetch(request, integration), integration)
                guard let id = page["id"] as? String else { throw IntegrationError.unreadable(integration) }
                if let url = page["url"] as? String { result.links.append(url) }
                for blocks in IntegrationRequests.notionBlockChunks(payload).dropFirst() {
                    _ = try await fetch(IntegrationRequests.notionAppend(page: id, blocks: blocks, token: secret, base: base), integration)
                }
            case .linear:
                let base = base ?? URL(string: "https://api.linear.app")!
                var team = settings.linearTeam.trimmingCharacters(in: .whitespaces)
                if !IntegrationRequests.isUUID(team) {
                    let found = try linearData(try await fetch(IntegrationRequests.linearTeamLookup(key: team, apiKey: secret, base: base), integration))
                    guard let id = ((found["teams"] as? [String: Any])?["nodes"] as? [[String: Any]])?.first?["id"] as? String else {
                        throw IntegrationError.noTeam(team.uppercased())
                    }
                    team = id
                }
                for (item, request) in zip(items, IntegrationRequests.linearIssues(payload, items: items, teamID: team, apiKey: secret, base: base)) {
                    let data = try linearData(try await fetch(request, integration))
                    let created = data["issueCreate"] as? [String: Any]
                    guard created?["success"] as? Bool == true else { throw IntegrationError.unreadable(integration) }
                    if let url = (created?["issue"] as? [String: Any])?["url"] as? String { result.links.append(url) }
                    result.sent.append(item)
                }
            case .jira:
                let s = settings
                let site = base?.absoluteString ?? s.jiraSite
                let requests = IntegrationRequests.jiraIssues(payload, items: items, site: site, email: s.jiraEmail, project: s.jiraProject, token: secret)
                for (item, request) in zip(items, requests) {
                    let issue = try object(try await fetch(request, integration), integration)
                    if let key = issue["key"] as? String, let base = IntegrationRequests.jiraBase(site) {
                        result.links.append(base.appendingPathComponent("browse/\(key)").absoluteString)
                    }
                    result.sent.append(item)
                }
            }
        } catch {
            result.error = Self.sentence(error, integration)
        }
        return result
    }

    /// Any error as the one sentence the app shows.
    public static func sentence(_ error: Error, _ integration: Integration) -> String {
        if let error = error as? IntegrationError { return error.localizedDescription }
        if error is URLError { return IntegrationError.offline(integration).localizedDescription }
        return "Couldn't send to \(integration.name): \(error.localizedDescription)"
    }

    private func fetch(_ request: URLRequest, _ integration: Integration) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if integration == .linear, status == 400 { _ = try linearData(data) }
            throw IntegrationError.status(integration, status, CloudClient.message(in: data) ?? Self.jiraMessage(in: data))
        }
        return data
    }

    private func object(_ data: Data, _ integration: Integration) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw IntegrationError.unreadable(integration) }
        return object
    }

    /// Linear answers GraphQL errors with HTTP 200 (or 400) and an `errors` list.
    private func linearData(_ data: Data) throws -> [String: Any] {
        let object = try object(data, .linear)
        if let first = (object["errors"] as? [[String: Any]])?.first {
            let message = first["message"] as? String ?? "unknown error"
            if message.localizedCaseInsensitiveContains("authenticat") { throw IntegrationError.status(.linear, 401, nil) }
            throw IntegrationError.refused(.linear, String(message.prefix(200)))
        }
        guard let data = object["data"] as? [String: Any] else { throw IntegrationError.unreadable(.linear) }
        return data
    }

    /// Jira's `errorMessages` / `errors`, which describe the request.
    static func jiraMessage(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let text = (json["errorMessages"] as? [String])?.first ?? (json["errors"] as? [String: String])?.values.sorted().first
        return text.map { String($0.prefix(200)) }
    }
}
