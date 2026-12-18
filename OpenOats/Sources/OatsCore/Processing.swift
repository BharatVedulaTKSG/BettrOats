import Foundation

/// Output of the Notes step: Notes markdown, an optional title, and the Vocabulary-corrected Transcript if any.
public struct Notes: Codable, Sendable, Equatable {
    public var title: String?
    public var markdown: String
    public var turns: [Turn]?

    public init(title: String?, markdown: String, turns: [Turn]? = nil) {
        self.title = title
        self.markdown = markdown
        self.turns = turns
    }

    /// Parses a model reply whose first line may be `Title: …`.
    public init(reply: String) {
        var lines = reply.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        var title: String?
        if let first = lines.first, first.lowercased().hasPrefix("title:") {
            title = first.dropFirst(6).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"*#")))
            lines.removeFirst()
        }
        self.init(title: title?.isEmpty == false ? title : nil, markdown: lines.joined(separator: "\n"))
    }
}

/// Step 3: Vocabulary correction and Notes from the merged Transcript (`NotesWriter.step`, or a fake in tests).
public typealias NotesStep = @Sendable (_ turns: [Turn], _ backend: any NotesBackend) async throws -> Notes

extension Array where Element == Turn {
    /// `[HH:MM:SS] You: text` lines, the Transcript as plain text for a Notes backend.
    public var plainText: String {
        map { "[\(MeetingFileWriter.timestamp($0.start))] \($0.speaker.map { "\($0): " } ?? "")\($0.text)" }
            .joined(separator: "\n")
    }
}

/// What Processing needs besides the Meeting folder.
public struct ProcessingOptions: Sendable {
    public var transcription: any TranscriptionBackend
    /// nil skips the Notes step.
    public var notes: (any NotesBackend)?
    public var notesStep: NotesStep
    /// Where Meeting files are written (the user's notes folder).
    public var notesFolder: URL
    /// false deletes the tracks once the Meeting file exists; true compresses them to `.m4a`.
    public var keepAudio: Bool
    /// Run the Mic track through `EchoGate` (against the System track) before transcribing it.
    public var removeEcho: Bool
    /// Splits Them into voices and names them (`SpeakerNaming`); nil keeps "Them".
    public var separator: (any SpeakerSeparator)?
    /// Remembered voices to recognise and learn from; nil = don't use or change them.
    public var voiceBookURL: URL?
    /// Terms every transcript spells as written (Settings → Transcription → Vocabulary).
    public var vocabulary = Vocabulary([])
    /// Also each Meeting's own names: its people, remembered voices, its title (`AutoVocabulary`).
    public var autoVocabulary = false
    /// Where the Notes step's requests are counted, per Meeting; nil counts nothing.
    public var usageLedger: UsageLedger?
    /// The Notes step for a Meeting's own template (`MeetingStatus.template`); nil, or nil for the id, uses `notesStep`.
    public var templateStep: (@Sendable (String?) -> NotesStep?)?
    /// `AboutMe.text()`, added to the notes prompt; nil adds nothing.
    public var aboutMe: String?

    public init(transcription: any TranscriptionBackend, notes: (any NotesBackend)? = nil,
                notesStep: @escaping NotesStep = Processing.defaultNotesStep, notesFolder: URL, keepAudio: Bool = true,
                removeEcho: Bool = false, separator: (any SpeakerSeparator)? = nil, voiceBookURL: URL? = nil) {
        self.transcription = transcription
        self.notes = notes
        self.notesStep = notesStep
        self.notesFolder = notesFolder
        self.keepAudio = keepAudio
        self.removeEcho = removeEcho
        self.separator = separator
        self.voiceBookURL = voiceBookURL
    }
}

extension MeetingFolder {
    /// A single mixed-track import rather than a Mic track and System track.
    var isMixed: Bool { !trackFiles(.mixed).isEmpty || FileManager.default.fileExists(atPath: checkpointURL(Track.mixed.rawValue).path) }
}

public enum ProcessingError: LocalizedError {
    case noTracks
    case unreadableAudio(String)

    public var errorDescription: String? {
        switch self {
        case .noTracks: "This Meeting has no audio to transcribe."
        case let .unreadableAudio(name): "Couldn't read the audio file \(name)."
        }
    }
}

/// The Processing pipeline: Meeting folder in, Meeting file out. Used by `ProcessingQueue` and the CLI.
public enum Processing {
    /// Runs the steps not yet checkpointed and returns the final status (`done` or `needsAttention`). Holds the
    /// Meeting's lock throughout and changes only the status fields it owns, so a Rename meanwhile is kept.
    /// Throws `MeetingError.busy` if someone else holds the Meeting, or if `meeting.json` can't be read or written
    /// (e.g. the Meeting was deleted).
    @discardableResult
    public static func run(_ folder: MeetingFolder, options: ProcessingOptions) async throws -> MeetingStatus {
        let lock = try folder.lock()
        defer { withExtendedLifetime(lock) {} }
        var status = try folder.updateStatus {
            $0.state = .processing
            $0.lastError = nil
            $0.stepStartedAt = Date()
        }
        var notesError: Error?
        do {
            if !status.completedSteps.contains(.transcribe) {
                let durations = Track.allCases.flatMap(folder.trackFiles).map(TrackAudio.duration)
                guard !durations.isEmpty else { throw ProcessingError.noTracks }
                let vocabulary = options.autoVocabulary
                    ? options.vocabulary.adding(AutoVocabulary.terms(for: folder, voices: options.voiceBookURL.map { VoiceBook.load($0) } ?? VoiceBook()))
                    : options.vocabulary
                do {
                    for track in Track.allCases where folder.readCheckpoint(track.rawValue, as: [TimedSegment].self) == nil {
                        guard var audio = folder.trackFiles(track).first else { continue }
                        // Without headphones the mic hears Them: silence that before it can become You lines.
                        var cleaned: URL?
                        if track == .mic, options.removeEcho, let system = folder.trackFiles(.system).first {
                            cleaned = try EchoGate.clean(mic: audio, system: system, in: folder.url)
                            audio = cleaned ?? audio
                        }
                        defer { if let cleaned { try? FileManager.default.removeItem(at: cleaned.deletingLastPathComponent()) } }
                        let segments = try await transcribeTrack(folder, track, audio: audio, options: options, language: status.language).map {
                            var segment = $0
                            segment.text = vocabulary.apply(segment.text)
                            return segment
                        }
                        try folder.writeCheckpoint(track.rawValue, segments)
                    }
                } catch {
                    await options.transcription.unload()
                    throw error
                }
                await options.transcription.unload()
                status = try folder.updateStatus {
                    $0.duration = durations.max()
                    $0.transcriptionBackend = options.transcription.name
                    $0.completedSteps.append(.transcribe)
                    $0.stepStartedAt = Date()
                }
            }
            if !status.completedSteps.contains(.speakers) {
                if let separator = options.separator, !folder.isMixed, let system = folder.trackFiles(.system).first {
                    status = try await separateSpeakers(folder, audio: system, separator: separator, voiceBookURL: options.voiceBookURL)
                }
                status = try folder.updateStatus { $0.completedSteps.append(.speakers); $0.stepStartedAt = Date() }
            }
            if !status.completedSteps.contains(.merge) {
                let turns = try mergedTurns(folder, transcription: options.transcription)
                try folder.writeCheckpoint("transcript", turns)
                status = try folder.updateStatus { $0.completedSteps.append(.merge); $0.stepStartedAt = Date() }
            }
            let turns = folder.readCheckpoint("transcript", as: [Turn].self) ?? []
            if !status.completedSteps.contains(.notes) {
                var name: String?
                if let backend = options.notes {
                    // Notes typed before the first Meeting file (during the call, prep notes) are the outline to
                    // enhance, kept as written; `edited-notes` from now on means edited after Processing.
                    if status.meetingFile == nil, let typed = folder.readCheckpoint(editedNotes, as: String.self) {
                        if !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try folder.writeCheckpoint(userNotes, typed) }
                        try? FileManager.default.removeItem(at: folder.checkpointURL(editedNotes))
                    }
                    let mine = folder.readCheckpoint(userNotes, as: String.self)
                    let notesStep = options.templateStep?(status.template) ?? options.notesStep
                    do {
                        let notes = try await UsageLedger.$current.withValue(options.usageLedger) {
                            try await UsageLedger.$meeting.withValue(folder.id) {
                                try await NotesWriter.$recordedAt.withValue(status.startedAt) {
                                    try await NotesWriter.$userNotes.withValue(mine) {
                                        try await NotesWriter.$aboutMe.withValue(options.aboutMe) {
                                            try await NotesWriter.$screenText.withValue(folder.screenText()) { try await notesStep(turns, backend) }
                                        }
                                    }
                                }
                            }
                        }
                        try folder.writeCheckpoint("notes", notes)
                        name = backend.name
                    } catch {
                        notesError = error
                    }
                }
                if notesError == nil {
                    status = try folder.updateStatus {
                        if let name { $0.notesBackend = name }
                        $0.completedSteps.append(.notes)
                    }
                }
            }
            try writeMeetingFile(folder, turns: turns, options: options)
            try finishAudio(folder, keep: options.keepAudio)
        } catch {
            return try folder.updateStatus {
                $0.state = .needsAttention
                $0.lastError = error.localizedDescription
                $0.stepStartedAt = nil
            }
        }
        return try folder.updateStatus {
            $0.state = notesError == nil ? .done : .needsAttention
            $0.stepStartedAt = nil
            $0.lastError = notesError.map { "Needs attention: the Notes weren't written. \($0.localizedDescription)" }
        }
    }

    /// Clears all checkpoints so the next run starts over (e.g. with a different backend); the Meeting file is kept.
    /// Voices are separated again, so their names are re-derived (remembered voices bring back the ones you named).
    public static func prepareReprocess(_ folder: MeetingFolder) throws {
        for name in Track.allCases.map(\.rawValue) + Track.allCases.map(DraftTranscript.name) + ["speakers", "transcript", "notes"] {
            try? FileManager.default.removeItem(at: folder.checkpointURL(name))
        }
        try folder.updateStatus {
            $0.completedSteps = []
            $0.speakerNames = nil
            $0.state = .processing
        }
    }

    /// The Transcript's turns from the checkpoints: You, and Them split into named voices when they were separated.
    static func mergedTurns(_ folder: MeetingFolder, transcription: any TranscriptionBackend) throws -> [Turn] {
        let segments = { (track: Track) in folder.readCheckpoint(track.rawValue, as: [TimedSegment].self) ?? [] }
        if folder.isMixed { return TranscriptMerge.mixed(segments(.mixed), separatesSpeakers: transcription.separatesSpeakers) }
        guard let separation = folder.readCheckpoint("speakers", as: SpeakerSeparation.self), !separation.spans.isEmpty else {
            return TranscriptMerge.merge(mic: segments(.mic), system: segments(.system))
        }
        let labels = SpeakerNaming.labels(separation, names: try folder.readStatus().speakerNames ?? [:])
        return TranscriptMerge.merge(mic: segments(.mic), system: segments(.system)) { segment in
            separation.speaker(from: segment.start, to: segment.end).flatMap { labels[$0] } ?? "Them"
        }
    }

    /// Separates the System track into voices and names them. A failure (no model, too little audio) leaves "Them":
    /// the Meeting file must never be lost to it.
    static func separateSpeakers(_ folder: MeetingFolder, audio: URL, separator: any SpeakerSeparator,
                                 voiceBookURL: URL?) async throws -> MeetingStatus {
        defer { Task { await separator.unload() } }
        guard let separation = try? await separator.separate(audio), separation.speakers.count >= 1 else { return try folder.readStatus() }
        try folder.writeCheckpoint("speakers", separation)
        var book = voiceBookURL.map(VoiceBook.load) ?? VoiceBook()
        let guesses = SpeakerNaming.guess(separation, signals: folder.readTeamsSignals(), voices: book)
        // Confident names teach the voice book, so the same people are recognised in later Meetings.
        if let voiceBookURL {
            for (voice, guess) in guesses where guess.confidence >= 0.8 {
                if let embedding = separation.voices[voice] { book.learn(guess.name, embedding) }
            }
            try? book.save(voiceBookURL)
        }
        return try folder.updateStatus { status in
            var names = status.speakerNames ?? [:], confidence = status.speakerConfidence ?? [:]
            for (voice, guess) in guesses where names[voice] == nil {
                names[voice] = guess.name
                confidence[voice] = guess.confidence
            }
            status.speakerNames = names.isEmpty ? nil : names
            status.speakerConfidence = confidence.isEmpty ? nil : confidence
        }
    }

    /// Renames a speaker in a processed Meeting ("Speaker 2" → "Jane Doe", or one name to another): the Meeting
    /// file's lines and participants, the checkpoints, and the voice book (so the voice is recognised next time).
    /// `byYou`: you chose the name (kept from then on); false for repairs and names from other evidence, which leave
    /// whatever was known about who named the voice as it was. `confidence`: how sure that evidence was.
    public static func renameSpeaker(_ folder: MeetingFolder, from old: String, to new: String, voiceBookURL: URL?,
                                     byYou: Bool = true, confidence: Double? = nil) throws {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != old, old != "You" else { return }
        let lock = try folder.lock()
        defer { withExtendedLifetime(lock) {} }
        let separation = folder.readCheckpoint("speakers", as: SpeakerSeparation.self)
        var status = try folder.readStatus()
        let labels = separation.map { currentLabels(folder, $0, names: status.speakerNames ?? [:]) } ?? [:]
        if let voice = labels.first(where: { $0.value == old })?.key {
            var names = status.speakerNames ?? [:]
            names[voice] = new
            status = try folder.updateStatus {
                $0.speakerNames = names
                if byYou {
                    // Back to a placeholder ("Speaker 3") is un-naming it, not a name of yours.
                    var mine = Set($0.speakersNamedByYou ?? [])
                    if SpeakerNaming.isNumbered(new) { mine.remove(voice) } else { mine.insert(voice) }
                    $0.speakersNamedByYou = mine.isEmpty ? nil : mine.sorted()
                    $0.speakerConfidence?[voice] = nil
                } else if let confidence {
                    $0.speakerConfidence = ($0.speakerConfidence ?? [:]).merging([voice: confidence]) { $1 }
                }
            }
            if let voiceBookURL, let embedding = separation?.voices[voice], !SpeakerNaming.isNumbered(new) {
                var book = VoiceBook.load(voiceBookURL)
                book.learn(new, embedding)
                try? book.save(voiceBookURL)
            }
        }
        func relabel(_ turns: [Turn]) -> [Turn] { turns.map { var t = $0; if t.speaker == old { t.speaker = new }; return t } }
        if let turns = folder.readCheckpoint("transcript", as: [Turn].self) { try folder.writeCheckpoint("transcript", relabel(turns)) }
        if var notes = folder.readCheckpoint("notes", as: Notes.self), let turns = notes.turns {
            notes.turns = relabel(turns)
            try folder.writeCheckpoint("notes", notes)
        }
        try editMeetingFile(folder) { lines in
            lines = lines.map { line in
                if line == "  - \(old)" { return "  - \(new)" }
                return line.replacingOccurrences(of: "] **\(old):**", with: "] **\(new):**")
            }
        }
    }

    /// Each voice's label in the Meeting file as it stands: its name, or the "Speaker N" (or "Them") its lines carry.
    /// Numbers come from the transcript, not recounted: once Speaker 1 is named, Speaker 2 stays "Speaker 2".
    static func currentLabels(_ folder: MeetingFolder, _ separation: SpeakerSeparation, names: [String: String]) -> [String: String] {
        var labels = SpeakerNaming.labels(separation, names: names)
        guard let turns = folder.readCheckpoint("transcript", as: [Turn].self) else { return labels }
        // Which voice spoke most in each unnamed line, voted per label.
        var votes: [String: [String: Int]] = [:]
        for (i, turn) in turns.enumerated() {
            guard let label = turn.speaker, SpeakerNaming.isNumbered(label) else { continue }
            let end = turns[(i + 1)...].first { $0.start > turn.start }?.start ?? turn.start + 10
            if let voice = separation.speaker(from: turn.start, to: min(end, turn.start + 10)), names[voice] == nil {
                votes[voice, default: [:]][label, default: 0] += 1
            }
        }
        var used = Set(names.values)
        for (voice, counts) in votes.sorted(by: { $0.value.values.reduce(0, +) > $1.value.values.reduce(0, +) }) {
            guard let label = counts.filter({ !used.contains($0.key) }).max(by: { $0.value < $1.value })?.key else { continue }
            labels[voice] = label
            used.insert(label)
        }
        return labels
    }

    /// Meetings named with Teams' tags ("Ana Silva External"): the lines get the name alone. Safe on every launch.
    public static func repairTaggedNames(_ folder: MeetingFolder) {
        guard let status = try? folder.readStatus(), status.state == .done, let names = status.speakerNames else { return }
        for name in Set(names.values) where !TeamsSnapshot.isNotice(name) {
            let person = TeamsSnapshot.personName(name)
            if !person.isEmpty, person != name { try? renameSpeaker(folder, from: name, to: person, voiceBookURL: nil, byYou: false) }
        }
    }

    /// Renames a remembered person everywhere: in every finished Meeting that names them, and in the voice book.
    public static func renamePerson(_ old: String, to new: String, in folders: [MeetingFolder], voiceBookURL: URL) throws {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != old, old != "You" else { return }
        for folder in folders {
            guard let status = try? folder.readStatus(), status.state == .done,
                  status.speakerNames?.values.contains(old) == true else { continue }
            try renameSpeaker(folder, from: old, to: new, voiceBookURL: nil, byYou: false)
        }
        var book = VoiceBook.load(voiceBookURL)
        book.rename(old, to: new)
        try book.save(voiceBookURL)
    }

    /// A name you just gave someone, carried back to the finished Meetings where they spoke but went unnamed: a voice
    /// that sounds like their remembered voice, or, when Teams listed them in that call, a voice the naming evidence
    /// now clearly gives them. Never touches a name you set; replaces a name from other evidence only when this is
    /// clearly stronger. Doesn't teach the voice book (one wrong match must not spread). Returns the Meetings changed.
    @discardableResult
    public static func flowName(_ name: String, from source: MeetingFolder? = nil, in folders: [MeetingFolder],
                                voiceBookURL: URL) -> [MeetingFolder] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return nameFlowPlan(name, from: source, in: folders, voiceBookURL: voiceBookURL).compactMap { step in
            (try? renameSpeaker(step.folder, from: step.label, to: name, voiceBookURL: nil, byYou: false,
                                confidence: step.pick.confidence)) != nil ? step.folder : nil
        }
    }

    /// What `flowName` would change, changing nothing: per Meeting, the voice, its label now, and why.
    public static func nameFlowPlan(_ name: String, from source: MeetingFolder? = nil, in folders: [MeetingFolder],
                                    voiceBookURL: URL) -> [(folder: MeetingFolder, label: String, pick: NameFlow.Pick)] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != "You", !SpeakerNaming.isNumbered(name), !TeamsSnapshot.isNotice(name) else { return [] }
        let book = VoiceBook.load(voiceBookURL)
        return folders.compactMap { folder in
            guard folder.url.standardizedFileURL != source?.url.standardizedFileURL,
                  let status = try? folder.readStatus(), status.state == .done,
                  let separation = folder.readCheckpoint("speakers", as: SpeakerSeparation.self), !separation.spans.isEmpty,
                  let pick = NameFlow.pick(name, separation: separation, status: status,
                                           roster: folder.teamsParticipants(), signals: folder.readTeamsSignals(), book: book),
                  let label = currentLabels(folder, separation, names: status.speakerNames ?? [:])[pick.voice], label != name
            else { return nil }
            return (folder, label, pick)
        }
    }

    /// Relabels one stretch of the transcript, the line at `time` (`hh:mm:ss`) and the lines straight after it from
    /// the same speaker, for when one voice label covers two people. The rest of `old`'s lines, the voice's name and
    /// the remembered voices stay as they are.
    public static func relabelLines(_ folder: MeetingFolder, at time: String, from old: String, to new: String) throws {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != old else { return }
        let lock = try folder.lock()
        defer { withExtendedLifetime(lock) {} }
        // Checkpoint turns: the one starting at `time`, then its run.
        func relabel(_ turns: [Turn]) -> [Turn] {
            guard let first = turns.firstIndex(where: { $0.speaker == old && clock($0.start) == time }) else { return turns }
            var out = turns, i = first
            while i < out.count, out[i].speaker == old {
                out[i].speaker = new
                i += 1
            }
            return out
        }
        if let turns = folder.readCheckpoint("transcript", as: [Turn].self) { try folder.writeCheckpoint("transcript", relabel(turns)) }
        if var notes = folder.readCheckpoint("notes", as: Notes.self), let turns = notes.turns {
            notes.turns = relabel(turns)
            try folder.writeCheckpoint("notes", notes)
        }
        try editMeetingFile(folder) { lines in
            guard let first = lines.firstIndex(where: { $0.hasPrefix("[\(time)] **\(old):**") }) else { return }
            var i = first
            while i < lines.count {
                let line = lines[i]
                if line.isEmpty { i += 1; continue }
                guard line.hasPrefix("["), line.contains("] **\(old):**") else { break }
                lines[i] = line.replacingOccurrences(of: "] **\(old):**", with: "] **\(new):**")
                i += 1
            }
            // Participants: add the new name; drop the old one if no line of theirs is left.
            let stillThere = lines.contains { $0.contains("] **\(old):**") }
            if let end = lines.dropFirst().firstIndex(of: "---"), let header = lines[..<end].firstIndex(of: "participants:") {
                var names = lines[(header + 1)..<end].prefix { $0.hasPrefix("  - ") }.map { String($0.dropFirst(4)) }
                let count = names.count
                if !stillThere { names.removeAll { $0 == old } }
                if !names.contains(new) { names.append(new) }
                lines.replaceSubrange((header + 1)..<(header + 1 + count), with: names.map { "  - \($0)" })
            }
        }
    }

    /// Meetings named before notices were filtered out ("Ana Silva left the meeting" as a speaker): the voice goes back
    /// to "Speaker N" and the notice is forgotten as a voice. Safe to run on every launch.
    public static func repairNoticeNames(_ folder: MeetingFolder, voiceBookURL: URL?) {
        guard let status = try? folder.readStatus(), status.state == .done,
              let names = status.speakerNames, names.values.contains(where: TeamsSnapshot.isNotice) else { return }
        let separation = folder.readCheckpoint("speakers", as: SpeakerSeparation.self)
        for (voice, name) in names where TeamsSnapshot.isNotice(name) {
            var cleaned = names.filter { $0.key != voice }
            let label = separation.flatMap { SpeakerNaming.labels($0, names: cleaned)[voice] } ?? "Speaker"
            cleaned[voice] = nil
            try? renameSpeaker(folder, from: name, to: label, voiceBookURL: nil, byYou: false)
            _ = try? folder.updateStatus { $0.speakerNames = cleaned }
        }
        if let voiceBookURL {
            var book = VoiceBook.load(voiceBookURL)
            let notices = book.voices.keys.filter(TeamsSnapshot.isNotice)
            if !notices.isEmpty {
                notices.forEach { book.forget($0) }
                try? book.save(voiceBookURL)
            }
        }
    }

    /// Rewrites the Meeting file's lines; an unedited file stays recognised as unedited.
    /// The user's own Notes, typed in the window. Kept beside the checkpoints (re-processing leaves it), so a
    /// re-processed Meeting file keeps them in place of the generated Notes.
    static let editedNotes = "edited-notes"
    /// The notes the user typed before Processing (during the call, prep notes), as they wrote them: the outline the
    /// Notes step enhances. Kept through re-processing and Regenerate.
    public static let userNotes = "user-notes"

    /// Replaces the Notes of the Meeting file (everything between its title and `## Transcript`) with `markdown`.
    public static func saveNotes(_ folder: MeetingFolder, _ markdown: String) throws {
        let lock = try folder.lock()
        defer { withExtendedLifetime(lock) {} }
        let notes = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        try folder.writeCheckpoint(editedNotes, notes)
        try editMeetingFile(folder) { lines in
            guard let title = lines.firstIndex(where: { $0.hasPrefix("# ") }) else { return }
            let end = lines[(title + 1)...].firstIndex(of: "## Transcript") ?? lines.endIndex
            lines.replaceSubrange((title + 1)..<end, with: notes.isEmpty ? [""] : ["", notes, ""])
        }
    }

    /// The Notes of a Meeting file: what lies between its title and `## Transcript`.
    public static func notes(ofMeetingFile markdown: String) -> String {
        let lines = Frontmatter.body(markdown).components(separatedBy: "\n")
        guard let title = lines.firstIndex(where: { $0.hasPrefix("# ") }) else { return "" }
        let end = lines[(title + 1)...].firstIndex(of: "## Transcript") ?? lines.endIndex
        return lines[(title + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func editMeetingFile(_ folder: MeetingFolder, _ change: (inout [String]) -> Void) throws {
        guard let path = try folder.readStatus().meetingFile, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        change(&lines)
        let edited = Data(lines.joined(separator: "\n").utf8)
        guard edited != data else { return }
        try edited.write(to: URL(fileURLWithPath: path), options: .atomic)
        _ = try folder.updateStatus {
            if $0.meetingFileHash == MeetingFileWriter.hash(data) { $0.meetingFileHash = MeetingFileWriter.hash(edited) }
        }
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    /// A track's segments: the draft written during the recording (`oats draft`) plus the rest, transcribed now, when
    /// the draft is by the same engine; otherwise the whole track.
    static func transcribeTrack(_ folder: MeetingFolder, _ track: Track, audio: URL, options: ProcessingOptions,
                                language: String?) async throws -> [TimedSegment] {
        guard let draft = folder.readDraft(track), draft.cursor >= 16_000, draft.engine == options.transcription.name else {
            return try await options.transcription.transcribe(audio, language: language)
        }
        let samples = try TrackAudio.samples(of: audio)
        guard draft.cursor < samples.count else { return draft.segments }
        let tail = folder.url.appendingPathComponent("draft-tail", isDirectory: true)
        try FileManager.default.createDirectory(at: tail, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tail) }
        let url = tail.appendingPathComponent("\(track.rawValue).pcm")
        let rest = samples[draft.cursor...].map { Int16(max(-1, min(1, $0)) * 32767) }
        try rest.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: url)
        let offset = Double(draft.cursor) / TrackAudio.sampleRate
        let more = try await options.transcription.transcribe(url, language: language)
        return draft.segments + more.map { var s = $0; s.start += offset; s.end += offset; return s }
    }

    /// Clears the Notes so the next run writes them again (`oats notes`, or after changing the Notes backend).
    public static func prepareNotes(_ folder: MeetingFolder) throws {
        try? FileManager.default.removeItem(at: folder.checkpointURL("notes"))
        try folder.updateStatus { $0.completedSteps.removeAll { $0 == .notes } }
    }

    public static let defaultNotesStep = NotesWriter.step()

    /// Writes the Meeting file into the notes folder, replacing the previous one only if the user hasn't edited it
    /// since; an edited one gets a `-2` (`-3`, …) sibling next to it instead.
    static func writeMeetingFile(_ folder: MeetingFolder, turns: [Turn], options: ProcessingOptions) throws {
        let status = try folder.readStatus()
        let notes = folder.readCheckpoint("notes", as: Notes.self)
        let title = status.title ?? notes?.title
        let written = folder.readCheckpoint(editedNotes, as: String.self) ?? notes?.markdown ?? folder.readCheckpoint(userNotes, as: String.self)
        let content = MeetingFileWriter.Content(
            meetingID: folder.id, title: title, startedAt: status.startedAt, duration: status.length ?? 60,
            language: status.language, engine: status.transcriptionBackend, interrupted: status.interrupted,
            notes: written, turns: notes?.turns ?? turns, defaultSpeaker: folder.isMixed ? "Speaker" : "You",
            selfRecording: status.selfRecording == true, folders: status.folders ?? []
        )
        let data = Data(MeetingFileWriter.markdown(content).utf8)
        let fm = FileManager.default
        var url: URL
        if let previous = status.meetingFile.map(URL.init(fileURLWithPath:)), let old = try? Data(contentsOf: previous),
           MeetingFileWriter.hash(old) != status.meetingFileHash {
            url = MeetingFileWriter.siblingURL(of: previous)
        } else {
            if let previous = status.meetingFile, fm.fileExists(atPath: previous) { try fm.removeItem(atPath: previous) }
            try fm.createDirectory(at: options.notesFolder, withIntermediateDirectories: true)
            let named = title ?? (status.selfRecording == true ? "Self-recording" : nil)
            url = MeetingFileWriter.freeURL(base: MeetingFileWriter.baseName(title: named, startedAt: status.startedAt), in: options.notesFolder)
        }
        try data.write(to: url, options: .atomic)
        do {
            try folder.updateStatus {
                $0.meetingFile = url.path
                $0.meetingFileHash = MeetingFileWriter.hash(data)
            }
        } catch {
            try? fm.removeItem(at: url) // the Meeting is gone (deleted meanwhile): leave no orphan Meeting file
            throw error
        }
    }

    /// Compresses every track to `<role>.m4a` (or deletes them). Only called once the Meeting file exists.
    /// "Delete audio after transcribing" deletes the screen video with it: what was said and shown goes together.
    static func finishAudio(_ folder: MeetingFolder, keep: Bool) throws {
        if !keep { try? FileManager.default.removeItem(at: folder.videoFolder) }
        for track in Track.allCases {
            for file in folder.trackFiles(track) where !keep || file.pathExtension != "m4a" {
                if keep { try TrackAudio.compress(file, to: folder.url.appendingPathComponent("\(track.rawValue).m4a")) }
                try FileManager.default.removeItem(at: file)
            }
        }
    }
}
