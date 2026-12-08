import Foundation

/// The Meeting onboarding ends on: a made-up call (no real names) with notes, tasks and a transcript, so the window has
/// something to explore before the first recording. It is an ordinary Meeting: rename it, copy from it, delete it.
public enum SampleMeeting {
    /// The id suffix of the sample's Meeting folder.
    public static let suffix = "sample"
    public static let title = "Sample: Weekly Product Sync"

    /// Installs the sample in `store`, with its Meeting file in `notesFolder`, dated `now` minus an hour. Returns the
    /// existing one when it is already there.
    @discardableResult
    public static func install(in store: MeetingStore, notesFolder: URL, now: Date = Date()) throws -> MeetingFolder {
        if let existing = store.list().first(where: { $0.id.hasSuffix("-\(suffix)") }) { return existing }
        let start = now - 3600
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd-HHmmss"
        let folder = MeetingFolder(url: store.root.appendingPathComponent("\(stamp.string(from: start))-\(suffix)"))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let turns = [
            Turn(start: 4, speaker: "You", text: "Morning both. Shall we start with the release?"),
            Turn(start: 9, speaker: "Jane Cooper", text: "Sure. The Keycloak upgrade is done and the login flow passed QA yesterday."),
            Turn(start: 17, speaker: "Marcus Lee", text: "One thing left on my side: the export still times out for big workspaces."),
            Turn(start: 24, speaker: "Marcus Lee", text: "I'll move it to a background job, that should do it."),
            Turn(start: 31, speaker: "You", text: "Great. Can we still ship on Thursday?"),
            Turn(start: 35, speaker: "Jane Cooper", text: "If the export fix lands by Wednesday, yes."),
            Turn(start: 40, speaker: "You", text: "Let's do that. Marcus, ping me when it's up for review."),
            Turn(start: 44, speaker: "Marcus Lee", text: "Will do."),
        ]
        let notes = """
        This is a sample Meeting, made up to show around. Move it to the Trash whenever you like.

        ## Release
        - The Keycloak upgrade passed QA.
        - The export still times out for big workspaces.

        ## Next steps
        - [ ] Marcus: move the export to a background job
        - [ ] Jane: confirm Thursday's release window
        """
        let markdown = MeetingFileWriter.markdown(.init(
            meetingID: folder.id, title: title, startedAt: start, duration: 32 * 60, language: "en", engine: nil,
            interrupted: false, notes: notes, turns: turns, defaultSpeaker: "You"))
        try FileManager.default.createDirectory(at: notesFolder, withIntermediateDirectories: true)
        let file = MeetingFileWriter.freeURL(base: MeetingFileWriter.baseName(title: "sample weekly product sync", startedAt: start), in: notesFolder)
        let data = Data(markdown.utf8)
        try data.write(to: file, options: .atomic)
        var status = MeetingStatus(state: .done, startedAt: start, language: "en")
        status.endedAt = start + 32 * 60
        status.duration = 32 * 60
        status.completedSteps = [.transcribe, .speakers, .merge, .notes]
        status.title = title
        status.meetingFile = file.path
        status.meetingFileHash = MeetingFileWriter.hash(data)
        try folder.writeStatus(status)
        try folder.writeCheckpoint("transcript", turns)
        return folder
    }
}
