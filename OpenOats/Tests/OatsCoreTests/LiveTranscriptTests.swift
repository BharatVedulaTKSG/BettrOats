import Foundation
@testable import OatsCore
import Testing

/// ADR 0007: the pieces of the live preview that don't need a speech model.
@Suite struct LiveTranscriptTests {
    func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).pcm")
    }

    func append(_ samples: [Int16], to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try samples.withUnsafeBufferPointer { try handle.write(contentsOf: Data(buffer: $0)) }
        try handle.close()
    }

    @Test func tailReadsOnlyWhatWasAppended() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        var tail = TrackTail(url: url)
        #expect(tail.readNew().isEmpty) // not created yet

        try append([0, 16384, -32768], to: url)
        #expect(tail.readNew() == [0, 0.5, -1])
        #expect(tail.readNew().isEmpty)

        try append([8192], to: url)
        #expect(tail.readNew() == [0.25])
        #expect(tail.offset == 8)
    }

    @Test func tailWaitsForTheSecondByteOfASample() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        FileManager.default.createFile(atPath: url.path, contents: Data([0x00, 0x40, 0x00]))
        var tail = TrackTail(url: url)
        #expect(tail.readNew() == [0.5])

        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0x20])) // completes 0x2000 = 8192
        try handle.close()
        #expect(tail.readNew() == [0.25])
    }

    @Test func linesRoundTripAsOneJSONLineEach() throws {
        let line = LiveLine(kind: .final, track: .system, start: 1.5, end: 3.25, text: "Let's go through the workflow.")
        let data = line.encodedLine()
        #expect(data.last == 0x0A)
        #expect(data.dropLast().contains(0x0A) == false)
        #expect(LiveLine.decode(data.dropLast()) == line)
        #expect(line.speaker == "Them")
        #expect(LiveLine(kind: .partial, track: .mic, start: 0, end: 1, text: "hi").speaker == "You")
    }

    @Test func folderReadsBackItsFinals() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try MeetingStore(root: root).create(language: "en")
        #expect(folder.readLiveLines().isEmpty)
        let lines = [LiveLine(kind: .final, track: .system, start: 0, end: 2, text: "Morning."),
                     LiveLine(kind: .final, track: .mic, start: 2.5, end: 4, text: "Morning, all.")]
        try lines.reduce(Data()) { $0 + $1.encodedLine() }.write(to: folder.liveLinesURL)
        #expect(folder.readLiveLines() == lines)
    }

    @Test func micLineThatRepeatsThemIsAnEcho() {
        let them = [LiveLine(kind: .final, track: .system, start: 10, end: 14, text: "Design wants the final review by Friday")]
        let echo = LiveLine(kind: .final, track: .mic, start: 10.2, end: 14.1, text: "design wants the final review by Friday")
        let mine = LiveLine(kind: .final, track: .mic, start: 15, end: 18, text: "I'll finish the onboarding screens tomorrow")
        #expect(LiveEcho.isEcho(echo, of: them))
        #expect(!LiveEcho.isEcho(mine, of: them))
    }

    @Test func liveTranscriptIsOnByDefaultAndForOldSettings() throws {
        #expect(Settings().liveTranscript)
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"askToRecordCalls": false}"#.utf8))
        #expect(old.liveTranscript)
        var off = Settings()
        off.liveTranscript = false
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(off)).liveTranscript == false)
    }
}
