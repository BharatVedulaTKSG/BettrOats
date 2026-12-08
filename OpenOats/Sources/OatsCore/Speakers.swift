import Foundation

// MARK: Separation

/// Who spoke when on the System track: voices found by an on-device diarizer, as anonymous ids ("S1", "S2"…), with a
/// voice signature (embedding) for each, used to recognise the voice in later Meetings.
public struct SpeakerSeparation: Codable, Sendable, Equatable {
    public struct Span: Codable, Sendable, Equatable {
        public var speaker: String
        public var start: TimeInterval
        public var end: TimeInterval
        public init(speaker: String, start: TimeInterval, end: TimeInterval) {
            self.speaker = speaker
            self.start = start
            self.end = end
        }
    }

    public var spans: [Span]
    public var voices: [String: [Float]]

    public init(spans: [Span], voices: [String: [Float]] = [:]) {
        self.spans = spans
        self.voices = voices
    }

    /// Voice ids in order of first appearance.
    public var speakers: [String] {
        spans.sorted { $0.start < $1.start }.reduce(into: [String]()) { if !$0.contains($1.speaker) { $0.append($1.speaker) } }
    }

    /// Seconds each voice spoke.
    public var talkTime: [String: TimeInterval] {
        spans.reduce(into: [:]) { $0[$1.speaker, default: 0] += $1.end - $1.start }
    }

    /// The voice that overlaps a stretch the most; nil when none does.
    public func speaker(from start: TimeInterval, to end: TimeInterval) -> String? {
        var overlap: [String: TimeInterval] = [:]
        for span in spans where span.end > start && span.start < end {
            overlap[span.speaker, default: 0] += min(end, span.end) - max(start, span.start)
        }
        return overlap.max { $0.value < $1.value }?.key
    }
}

/// Splits a track into voices (the On-device implementation lives with the speech models).
public protocol SpeakerSeparator: Sendable {
    func separate(_ audio: URL) async throws -> SpeakerSeparation
    func unload() async
}

// MARK: Teams signals

/// One second of what Teams showed during a recorded call: each participant's name, whether they were muted, and how
/// much of their tile's border was the speaking ring's blue (nil without the Screen Recording permission). Logged to
/// `teams-signals.jsonl` in the Meeting folder, one per line.
public struct TeamsSnapshot: Codable, Sendable, Equatable {
    public struct Person: Codable, Sendable, Equatable {
        public var name: String
        public var muted: Bool?
        public var ring: Double?
        public init(name: String, muted: Bool?, ring: Double? = nil) {
            self.name = name
            self.muted = muted
            self.ring = ring
        }
    }

    /// Seconds into the Meeting.
    public var t: TimeInterval
    public var people: [Person]
    /// Your own name (your tile), so you are never a candidate for a voice on the System track.
    public var me: String?

    public init(t: TimeInterval, people: [Person], me: String? = nil) {
        self.t = t
        self.people = people
        self.me = me
    }
}

extension TeamsSnapshot {
    /// Teams lists notices among the people in a call ("Ana Silva left the meeting", "Has control of production
    /// tools"); they are not people and never name a voice.
    public static func isNotice(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["left the meeting", "joined the meeting", "has left", "has joined", "control of", "is presenting",
                "stopped presenting", "raised their hand", "raised a hand", "lobby", "was admitted", "was removed",
                "is recording", "started recording", "stopped recording", "transcription", "content shared by",
                "is sharing", "shared content", "screen sharing"].contains { n.contains($0) }
            || ["on hold", "unknown", "guest"].contains(n.trimmingCharacters(in: .whitespaces))
    }

    /// Two names that are likely one person: the same once Teams' tags, case and accents are set aside; one is a
    /// shorter form of the other with the same first name ("Ana" and "Ana Silva M"); or a one-letter slip in a long name.
    public static func samePerson(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> [String] {
            personName(s).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)
        }
        let x = words(a), y = words(b)
        guard a != b, !x.isEmpty, !y.isEmpty else { return false }
        if x == y { return true }
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        if short.count < long.count, short.first == long.first, Set(short).isSubset(of: Set(long)) { return true }
        let p = x.joined(separator: " "), q = y.joined(separator: " ")
        return min(p.count, q.count) >= 8 && Vocabulary.distance(p, q) <= 1
    }

    /// Teams tags a person's tile ("Ana Silva External", "Ana Silva (Guest)", "Ana Silva, Unverified"): the name alone.
    public static func personName(_ name: String) -> String {
        let tags: Set<String> = ["external", "guest", "unverified", "familiar", "organizer", "organiser", "presenter", "attendee"]
        var words = name.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
            .split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        while words.count > 1, let last = words.last, tags.contains(last.lowercased()) { words.removeLast() }
        return words.joined(separator: " ")
    }
}

extension MeetingFolder {
    public static let teamsSignalsName = "teams-signals.jsonl"
    public var teamsSignalsURL: URL { url.appendingPathComponent(Self.teamsSignalsName) }

    public func readTeamsSignals() -> [TeamsSnapshot] {
        guard let data = try? Data(contentsOf: teamsSignalsURL) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { line in
            guard var snapshot = try? decoder.decode(TeamsSnapshot.self, from: Data(line)) else { return nil }
            snapshot.people.removeAll { TeamsSnapshot.isNotice($0.name) }
            for i in snapshot.people.indices { snapshot.people[i].name = TeamsSnapshot.personName(snapshot.people[i].name) }
            return snapshot
        }
    }

    public func appendTeamsSignal(_ snapshot: TeamsSnapshot) {
        guard var line = try? JSONEncoder().encode(snapshot) else { return }
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: teamsSignalsURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            try? handle.close()
        } else {
            try? line.write(to: teamsSignalsURL)
        }
    }

    /// Everyone Teams showed in the call, most-seen first, without you.
    public func teamsParticipants() -> [String] {
        let signals = readTeamsSignals()
        let me = signals.compactMap(\.me).last
        var seen: [String: Int] = [:]
        for snapshot in signals { for person in snapshot.people where person.name != me { seen[person.name, default: 0] += 1 } }
        return seen.sorted { $0.value > $1.value || $0.value == $1.value && $0.key < $1.key }.map(\.key)
    }
}

// MARK: Voices remembered across Meetings

/// Named voice signatures, on this Mac only (`~/Library/Application Support/OpenOats/Voices.json`): learned when you
/// name a speaker, or when OpenOats names one confidently, and matched against voices in later Meetings.
public struct VoiceBook: Codable, Sendable, Equatable {
    public struct Voice: Codable, Sendable, Equatable {
        public var embedding: [Float]
        public var samples: Int
    }

    public var voices: [String: Voice] = [:]

    public init() {}

    /// `OATS_VOICEBOOK` points elsewhere (demo pictures, tests).
    public static var defaultURL: URL {
        if let path = ProcessInfo.processInfo.environment["OATS_VOICEBOOK"] { return URL(fileURLWithPath: path) }
        // A stand-in Meetings root (`OATS_MEETINGS_DIR`: demos, snapshots, UI tests) gets its own voices beside it, so
        // the real remembered names never show there.
        if let root = ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"] {
            return URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("Voices.json")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenOats/Voices.json")
    }

    public static func load(_ url: URL = defaultURL) -> VoiceBook {
        (try? JSONDecoder().decode(VoiceBook.self, from: Data(contentsOf: url))) ?? VoiceBook()
    }

    public func save(_ url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    /// Adds a sighting of `name`'s voice (a running average, so one odd meeting doesn't take over).
    public mutating func learn(_ name: String, _ embedding: [Float]) {
        guard !embedding.isEmpty else { return }
        if var voice = voices[name], voice.embedding.count == embedding.count {
            let n = Float(min(voice.samples, 9))
            voice.embedding = zip(voice.embedding, embedding).map { ($0 * n + $1) / (n + 1) }
            voice.samples += 1
            voices[name] = voice
        } else {
            voices[name] = Voice(embedding: embedding, samples: 1)
        }
    }

    public mutating func forget(_ name: String) { voices[name] = nil }

    /// `old` is now called `new`; when `new` is already known the two signatures merge, weighted by sightings.
    public mutating func rename(_ old: String, to new: String) {
        guard old != new, let voice = voices.removeValue(forKey: old) else { return }
        guard let other = voices[new], other.embedding.count == voice.embedding.count else { voices[new] = voice; return }
        let a = Float(voice.samples), b = Float(other.samples)
        voices[new] = Voice(embedding: zip(voice.embedding, other.embedding).map { ($0 * a + $1 * b) / max(1, a + b) },
                            samples: voice.samples + other.samples)
    }

    /// Voices saved under a Teams notice ("On Hold", a share tile) are forgotten; a tagged name ("Ana Silva External")
    /// becomes the name alone. True when anything changed.
    public mutating func tidy() -> Bool {
        let before = self
        for name in voices.keys {
            if TeamsSnapshot.isNotice(name) { forget(name) } else { rename(name, to: TeamsSnapshot.personName(name)) }
        }
        return self != before
    }

    /// Similarity (cosine, −1…1) of `embedding` to each known voice.
    public func similarity(_ embedding: [Float]) -> [String: Double] {
        voices.compactMapValues { voice in
            guard voice.embedding.count == embedding.count else { return nil }
            return Self.cosine(voice.embedding, embedding)
        }
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        var dot: Double = 0, na: Double = 0, nb: Double = 0
        for (x, y) in zip(a, b) {
            dot += Double(x * y)
            na += Double(x * x)
            nb += Double(y * y)
        }
        return na > 0 && nb > 0 ? dot / (na * nb).squareRoot() : 0
    }
}

// MARK: Naming

/// Puts names on the voices of the System track, from three kinds of evidence, each used only where it exists:
/// - **voice**: a remembered voice that sounds the same (strongest);
/// - **ring**: Teams' speaking ring around that person's tile while the voice spoke;
/// - **unmuted**: the person was unmuted while the voice spoke (someone muted can't be the voice; with most people
///   muted, as in most meetings, this alone often decides).
/// Each name goes to at most one voice; a voice gets a name only with a clear lead, else it stays "Speaker N".
public enum SpeakerNaming {
    public struct Guess: Codable, Sendable, Equatable {
        public var name: String
        public var confidence: Double
        /// Which evidence decided it ("voice", "ring", "unmuted").
        public var because: [String]
    }

    /// Minimum score to name a voice, and minimum lead over the next name for it.
    static let threshold = 0.5
    static let lead = 0.12

    /// Every voice × name pairing with its score (0…1) and the evidence that said yes; `guess` picks from these.
    public static func scores(_ separation: SpeakerSeparation, signals: [TeamsSnapshot], voices: VoiceBook)
        -> [(voice: String, name: String, score: Double, because: [String])] {
        let me = signals.compactMap(\.me).last
        let candidates = Set(signals.flatMap { $0.people.map(\.name) }).subtracting(me.map { [$0] } ?? [])
            .union(voices.voices.keys)
        guard !candidates.isEmpty else { return [] }
        // Per-person ring baseline: some tiles show static blue (an avatar, a border); only blue above it is a ring.
        var ringBase: [String: Double] = [:]
        for name in candidates {
            let rings = signals.compactMap { $0.people.first { $0.name == name }?.ring }.sorted()
            if !rings.isEmpty { ringBase[name] = rings[rings.count / 10] }
        }
        // The ring is evidence only in a call where it was seen at all; then a ring that never lights says "not them".
        let ringWorks = candidates.contains { name in
            signals.contains { s in (s.people.first { $0.name == name }?.ring).map { $0 - (ringBase[name] ?? 0) > 0.05 } ?? false }
        }
        var scores: [(voice: String, name: String, score: Double, because: [String])] = []
        for voice in separation.speakers {
            let spans = separation.spans.filter { $0.speaker == voice }
            let moments = signals.filter { s in spans.contains { $0.start - 0.5 <= s.t && s.t <= $0.end + 0.5 } }
            let similarity = separation.voices[voice].map(voices.similarity) ?? [:]
            for name in candidates {
                var parts: [(String, Double, Double)] = [] // evidence, value 0…1, weight
                if let sim = similarity[name] { parts.append(("voice", max(0, min(1, (sim - 0.4) / 0.4)), 3)) }
                let seen = moments.compactMap { $0.people.first { $0.name == name } }
                let known = seen.filter { $0.muted != nil }
                if !known.isEmpty {
                    let unmuted = Double(known.filter { $0.muted == false }.count) / Double(known.count)
                    // Share of the meeting's people who were unmuted then: alone unmuted is decisive, everyone unmuted says little.
                    let crowd = moments.isEmpty ? 1 : moments.map { m in Double(m.people.filter { $0.muted == false && $0.name != me }.count) }
                        .reduce(0, +) / Double(moments.count)
                    parts.append(("unmuted", unmuted, crowd <= 1.5 ? 2 : crowd <= 3 ? 1 : 0.4))
                }
                if !seen.isEmpty {
                    let rings = seen.compactMap(\.ring)
                    if ringWorks, rings.count >= 3, let base = ringBase[name] {
                        parts.append(("ring", Double(rings.filter { $0 - base > 0.05 }.count) / Double(rings.count), 2.5))
                    }
                }
                guard !parts.isEmpty else { continue }
                // Muted the whole time this voice spoke: it isn't them, whatever else says so.
                if let unmuted = parts.first(where: { $0.0 == "unmuted" }), unmuted.1 < 0.2 { continue }
                let weight = parts.reduce(0) { $0 + $1.2 }
                let score = parts.reduce(0) { $0 + $1.1 * $1.2 } / weight
                scores.append((voice, name, score, parts.filter { $0.1 >= 0.5 }.map(\.0)))
            }
        }
        return scores
    }

    public static func guess(_ separation: SpeakerSeparation, signals: [TeamsSnapshot], voices: VoiceBook) -> [String: Guess] {
        let scores = scores(separation, signals: signals, voices: voices)
        // Greedy, best pairs first; each voice and each name used once; a clear lead over the voice's next option.
        var out: [String: Guess] = [:], taken = Set<String>()
        for pick in scores.sorted(by: { $0.score > $1.score }) where out[pick.voice] == nil && !taken.contains(pick.name) {
            let next = scores.filter { $0.voice == pick.voice && $0.name != pick.name && !taken.contains($0.name) }.map(\.score).max() ?? 0
            guard pick.score >= threshold, pick.score - next >= lead else { continue }
            out[pick.voice] = Guess(name: pick.name, confidence: pick.score, because: pick.because)
            taken.insert(pick.name)
        }
        return out
    }

    /// "Speaker 3": a placeholder, never remembered as a voice.
    public static func isNumbered(_ name: String) -> Bool {
        name.range(of: #"^Speaker( \d+)?$"#, options: .regularExpression) != nil
    }

    /// Transcript labels for the voices: the given names, else "Speaker 1", "Speaker 2"… by first appearance.
    public static func labels(_ separation: SpeakerSeparation, names: [String: String]) -> [String: String] {
        var n = 0
        return separation.speakers.reduce(into: [:]) { labels, voice in
            if let name = names[voice] { labels[voice] = name } else {
                n += 1
                labels[voice] = "Speaker \(n)"
            }
        }
    }
}

// MARK: Names flowing back

/// Which voice of a finished Meeting a newly named person is, if any (`Processing.flowName`).
public enum NameFlow {
    /// Cosine similarity to the person's remembered voice to name a voice on that alone. On the Meetings this was
    /// tuned on, voices of different people never came above 0.48 against each other or a remembered voice, while the
    /// same person in another Meeting was typically 0.66–0.97: 0.70 leaves a wide margin over the first.
    public static let voiceSimilarity = 0.70
    /// Lead of that similarity over the voice's next remembered person, and over the Meeting's next voice for them.
    public static let voiceLead = 0.15
    /// Seconds a voice must speak to be matched by sound: signatures of a few seconds look alike (fragments of 1–6 s
    /// matched one remembered voice at 0.97 or more, whoever they were).
    public static let minTalk: TimeInterval = 30

    public struct Pick: Equatable, Sendable {
        public var voice: String
        public var confidence: Double
        public var because: [String]
    }

    public static func pick(_ name: String, separation: SpeakerSeparation, status: MeetingStatus, roster: [String],
                            signals: [TeamsSnapshot], book: VoiceBook) -> Pick? {
        let names = status.speakerNames ?? [:]
        // Already there: each person is one voice per Meeting.
        if names.values.contains(where: { $0 == name || TeamsSnapshot.samePerson($0, name) }) { return nil }
        let byYou = Set(status.speakersNamedByYou ?? [])
        let confidence = status.speakerConfidence ?? [:]
        /// What the new evidence must beat for this voice: nothing for an unnamed voice; nil when it can't be renamed.
        func bar(_ voice: String) -> Double? {
            guard let current = names[voice], !SpeakerNaming.isNumbered(current) else { return 0 }
            if byYou.contains(voice) { return nil }
            return confidence[voice].map { $0 + SpeakerNaming.lead }
        }
        var picks: [Pick] = []
        // (a) The voice sounds like them.
        if let mine = book.voices[name] {
            let talk = separation.talkTime
            let matches = separation.speakers.compactMap { voice -> (voice: String, sim: Double)? in
                guard (talk[voice] ?? 0) >= minTalk, let embedding = separation.voices[voice],
                      embedding.count == mine.embedding.count else { return nil }
                return (voice, VoiceBook.cosine(embedding, mine.embedding))
            }.sorted { $0.sim > $1.sim }
            if let best = matches.first, best.sim >= voiceSimilarity,
               best.sim - (matches.dropFirst().first?.sim ?? 0) >= voiceLead,
               let embedding = separation.voices[best.voice] {
                let others = book.similarity(embedding).filter { $0.key != name }.values.max() ?? 0
                if best.sim - others >= voiceLead {
                    picks.append(Pick(voice: best.voice, confidence: min(1, (best.sim - 0.4) / 0.4), because: ["voice"]))
                }
            }
        }
        // (b) Teams listed them in this call, and the naming evidence now gives them a voice with a clear lead.
        if roster.contains(where: { $0 == name || TeamsSnapshot.samePerson($0, name) }) {
            let scores = SpeakerNaming.scores(separation, signals: signals, voices: book)
            // Names other voices already carry are not alternatives for this one.
            let taken = Set(names.values).subtracting([name])
            let theirs = scores.filter { $0.name == name || TeamsSnapshot.samePerson($0.name, name) }.sorted { $0.score > $1.score }
            if let best = theirs.first, best.score >= SpeakerNaming.threshold {
                let nextName = scores.filter { $0.voice == best.voice && $0.name != best.name && !taken.contains($0.name) }.map(\.score).max() ?? 0
                let nextVoice = theirs.dropFirst().first { $0.voice != best.voice }?.score ?? 0
                if best.score - nextName >= SpeakerNaming.lead, best.score - nextVoice >= SpeakerNaming.lead {
                    picks.append(Pick(voice: best.voice, confidence: best.score, because: best.because))
                }
            }
        }
        // Two kinds of evidence pointing at different voices: not clear enough.
        guard let pick = picks.max(by: { $0.confidence < $1.confidence }), Set(picks.map(\.voice)).count == 1,
              let needed = bar(pick.voice), pick.confidence > needed else { return nil }
        return pick
    }
}
