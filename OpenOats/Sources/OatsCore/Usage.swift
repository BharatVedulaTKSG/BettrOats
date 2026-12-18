import Foundation

/// Tokens one request used, as the service reported them.
public struct TokenUsage: Codable, Sendable, Equatable {
    /// Input tokens read at the full price (Anthropic's `input_tokens`: the part not read from or written to the cache).
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    public var total: Int { input + output + cacheRead + cacheWrite }
    /// The whole prompt, cached or not.
    public var prompt: Int { input + cacheRead + cacheWrite }

    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output, cacheRead: a.cacheRead + b.cacheRead,
                   cacheWrite: a.cacheWrite + b.cacheWrite)
    }

    /// Anthropic's `usage` object.
    public init?(anthropic json: Any?) {
        guard let u = json as? [String: Any], u["input_tokens"] != nil || u["output_tokens"] != nil else { return nil }
        self.init(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0,
                  cacheRead: u["cache_read_input_tokens"] as? Int ?? 0, cacheWrite: u["cache_creation_input_tokens"] as? Int ?? 0)
    }

    /// An OpenAI-style `usage` object (`prompt_tokens` includes cached ones) or Ollama's `prompt_eval_count`.
    public init?(openAI json: [String: Any]?) {
        if let u = json?["usage"] as? [String: Any], let prompt = u["prompt_tokens"] as? Int {
            let cached = (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
            self.init(input: max(0, prompt - cached), output: u["completion_tokens"] as? Int ?? 0, cacheRead: cached)
        } else if let prompt = json?["prompt_eval_count"] as? Int {
            self.init(input: prompt, output: json?["eval_count"] as? Int ?? 0)
        } else { return nil }
    }

    /// Gemini's `usageMetadata` (`promptTokenCount` includes cached ones).
    public init?(gemini json: [String: Any]?) {
        guard let u = json?["usageMetadata"] as? [String: Any], let prompt = u["promptTokenCount"] as? Int else { return nil }
        let cached = u["cachedContentTokenCount"] as? Int ?? 0
        let output = (u["candidatesTokenCount"] as? Int ?? 0) + (u["thoughtsTokenCount"] as? Int ?? 0)
        self.init(input: max(0, prompt - cached), output: output, cacheRead: cached)
    }
}

/// One request BettrOats made to a Notes service: when, for which Meeting, which model, how many tokens.
public struct UsageRecord: Codable, Sendable, Equatable {
    public enum Purpose: String, Codable, Sendable { case notes, vocabulary, ask, test }

    public var date: Date
    /// The Meeting folder id; nil for a Settings test.
    public var meeting: String?
    public var purpose: Purpose
    /// `anthropic`, `openai-compatible`, `gemini`.
    public var service: String
    /// The model that answered (the reply's own `model` when it says).
    public var model: String
    public var usage: TokenUsage
    /// Seconds from sending to the whole reply.
    public var seconds: Double?

    public init(date: Date = Date(), meeting: String? = nil, purpose: Purpose = .notes, service: String, model: String,
                usage: TokenUsage, seconds: Double? = nil) {
        self.date = date
        self.meeting = meeting
        self.purpose = purpose
        self.service = service
        self.model = model
        self.usage = usage
        self.seconds = seconds
    }

    /// Estimated US dollars at the model's list price; nil when the price isn't known (a local model, another service).
    public var estimatedCost: Double? { ModelPrice.of(model)?.cost(usage) }
}

/// The append-only usage log, `Usage.jsonl` beside the Meetings folder: one JSON line per request. The app and the
/// `oats` Processing child both append to it; neither ever rewrites it. It holds token counts only: never a key, a
/// prompt or a transcript.
public struct UsageLedger: Sendable {
    public let url: URL

    public init(url: URL = UsageLedger.defaultURL) { self.url = url }

    /// `~/Library/Application Support/OpenOats/Usage.jsonl`; beside a stand-in Meetings root (`OATS_MEETINGS_DIR`:
    /// demos, snapshots, UI tests) so demo runs never mix with real usage.
    public static var defaultURL: URL {
        if let path = ProcessInfo.processInfo.environment["OATS_USAGE_LEDGER"] { return URL(fileURLWithPath: path) }
        if let root = ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"] {
            return URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("Usage.jsonl")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenOats/Usage.jsonl")
    }

    /// Where requests made in this task are counted; nil (the default) counts nothing, so tests and tools that don't
    /// ask for it never touch the real log.
    @TaskLocal public static var current: UsageLedger?
    /// The Meeting a request in this task is for.
    @TaskLocal public static var meeting: String?
    @TaskLocal public static var purpose: UsageRecord.Purpose = .notes

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Appends one line with a single `O_APPEND` write, so two processes appending at once don't interleave.
    public func append(_ record: UsageRecord) {
        guard var line = try? Self.encoder.encode(record) else { return }
        line.append(0x0A)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    /// Every record, oldest first; a damaged line is skipped.
    public func records() -> [UsageRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? Self.decoder.decode(UsageRecord.self, from: Data($0)) }
    }

    /// Counts one request in the task's ledger, for the task's Meeting. Backends call this after each reply.
    public static func record(service: String, model: String, usage: TokenUsage?, seconds: Double? = nil) {
        guard let usage else { return }
        let record = UsageRecord(meeting: meeting, purpose: purpose, service: service, model: model, usage: usage, seconds: seconds)
        tap?.add(record)
        current?.append(record)
    }
}

/// A model's list price in US dollars per million tokens (Anthropic's published API prices, December 2026).
/// Used only for estimates, which the app always labels as such.
public struct ModelPrice: Sendable, Equatable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    /// A 5-minute cache write (BettrOats never asks for 1-hour caching).
    public var cacheWrite: Double
    /// Claude Haiku 5.5 costs more for prompts over 100K tokens.
    public var longPrompt: (threshold: Int, input: Double, output: Double)?

    public static func == (a: ModelPrice, b: ModelPrice) -> Bool {
        a.input == b.input && a.output == b.output && a.cacheRead == b.cacheRead && a.cacheWrite == b.cacheWrite
            && a.longPrompt?.threshold == b.longPrompt?.threshold
    }

    init(_ input: Double, _ output: Double, cacheRead: Double? = nil, longPrompt: (Int, Double, Double)? = nil) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead ?? input * 0.1
        cacheWrite = input * 1.25
        self.longPrompt = longPrompt.map { (threshold: $0.0, input: $0.1, output: $0.2) }
    }

    /// Longest id prefix first, so `claude-opus-4-1` isn't priced as `claude-opus-4`.
    static let table: [(String, ModelPrice)] = [
        ("claude-fable-5-2", ModelPrice(8, 40, cacheRead: 0.20)),
        ("claude-mythos-5-2", ModelPrice(8, 40, cacheRead: 0.20)),
        ("claude-fable-5-1", ModelPrice(10, 50, cacheRead: 0.25)),
        ("claude-mythos-5-1", ModelPrice(10, 50, cacheRead: 0.25)),
        ("claude-fable-5", ModelPrice(10, 50, cacheRead: 1)),
        ("claude-mythos-5", ModelPrice(10, 50, cacheRead: 1)),
        ("claude-opus-5-5", ModelPrice(4, 20, cacheRead: 0.20)),
        ("claude-opus-5", ModelPrice(5, 25)),
        ("claude-opus-4-8", ModelPrice(5, 25)),
        ("claude-opus-4-7", ModelPrice(5, 25)),
        ("claude-opus-4-6", ModelPrice(5, 25)),
        ("claude-opus-4-5", ModelPrice(5, 25)),
        ("claude-opus-4-1", ModelPrice(15, 75)),
        ("claude-opus-4", ModelPrice(15, 75)),
        ("claude-sonnet-5-5", ModelPrice(2, 10, cacheRead: 0.10)),
        ("claude-sonnet-5", ModelPrice(2, 10)),
        ("claude-sonnet-4", ModelPrice(3, 15)),
        ("claude-haiku-5-5", ModelPrice(0.10, 0.50, longPrompt: (100_000, 0.50, 2.50))),
        ("claude-haiku-4-5", ModelPrice(1, 5)),
        ("claude-3-5-haiku", ModelPrice(0.80, 4)),
        ("claude-3-haiku", ModelPrice(0.25, 1.25)),
    ]

    /// The price of a model id (dated ids and `anthropic/…` router names included); nil if unknown.
    public static func of(_ model: String) -> ModelPrice? {
        var id = model.lowercased()
        if let slash = id.lastIndex(of: "/") { id = String(id[id.index(after: slash)...]) }
        id = id.replacingOccurrences(of: ".", with: "-")
        return table.first { id == $0.0 || id.hasPrefix($0.0 + "-") || id.hasPrefix($0.0 + "@") }?.1
    }

    /// US dollars for one request.
    public func cost(_ u: TokenUsage) -> Double {
        var inPrice = input, outPrice = output
        if let long = longPrompt, u.prompt > long.threshold { inPrice = long.input; outPrice = long.output }
        let scale = inPrice / input
        return (Double(u.input) * inPrice + Double(u.output) * outPrice + Double(u.cacheRead) * cacheRead * scale
                + Double(u.cacheWrite) * cacheWrite * scale) / 1_000_000
    }
}

/// Totals of the usage log for Settings: this month, the last 30 days, each day, each Meeting.
public struct UsageSummary: Sendable, Equatable {
    public struct Total: Sendable, Equatable {
        public var usage = TokenUsage()
        public var requests = 0
        /// Estimated dollars for the requests whose price is known.
        public var cost = 0.0
        /// Requests whose price isn't known (their tokens are counted, their cost isn't).
        public var unpriced = 0

        mutating func add(_ r: UsageRecord) {
            usage = usage + r.usage
            requests += 1
            if let c = r.estimatedCost { cost += c } else { unpriced += 1 }
        }
    }

    public struct Day: Sendable, Equatable, Identifiable {
        public var day: Date
        public var total: Total
        public var id: Date { day }
    }

    public struct Meeting: Sendable, Equatable, Identifiable {
        public var id: String
        public var last: Date
        public var total: Total
        public var models: [String]
    }

    public var thisMonth = Total()
    public var last30Days = Total()
    public var allTime = Total()
    /// The last 30 days, oldest first, including days with nothing.
    public var days: [Day] = []
    /// Meetings, most recent first.
    public var meetings: [Meeting] = []
    /// The model used most in the last 30 days.
    public var mainModel: String?

    public init(_ records: [UsageRecord], now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let start30 = calendar.date(byAdding: .day, value: -29, to: today)!
        let month = calendar.dateInterval(of: .month, for: now)?.start ?? today
        var byDay: [Date: Total] = [:]
        var byMeeting: [String: Meeting] = [:]
        var modelCount: [String: Int] = [:]
        for r in records {
            allTime.add(r)
            if r.date >= month { thisMonth.add(r) }
            if r.date >= start30 {
                last30Days.add(r)
                byDay[calendar.startOfDay(for: r.date), default: Total()].add(r)
                modelCount[r.model, default: 0] += 1
            }
            if let id = r.meeting {
                var m = byMeeting[id] ?? Meeting(id: id, last: r.date, total: Total(), models: [])
                m.total.add(r)
                m.last = max(m.last, r.date)
                if !m.models.contains(r.model) { m.models.append(r.model) }
                byMeeting[id] = m
            }
        }
        days = (0..<30).compactMap { calendar.date(byAdding: .day, value: $0, to: start30) }.map { Day(day: $0, total: byDay[$0] ?? Total()) }
        meetings = byMeeting.values.sorted { $0.last > $1.last }
        mainModel = modelCount.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
    }

    /// The average Meeting's notes, from the Meetings in the last 30 days.
    public var perMeeting: Total? {
        let recent = meetings.filter { m in days.first.map { m.last >= $0.day } ?? false }
        guard !recent.isEmpty else { return nil }
        var t = Total()
        for m in recent {
            t.usage = t.usage + m.total.usage
            t.requests += m.total.requests
            t.cost += m.total.cost
            t.unpriced += m.total.unpriced
        }
        let n = recent.count
        return Total(usage: TokenUsage(input: t.usage.input / n, output: t.usage.output / n, cacheRead: t.usage.cacheRead / n,
                                       cacheWrite: t.usage.cacheWrite / n),
                     requests: t.requests / n, cost: t.cost / Double(n), unpriced: t.unpriced)
    }
}
