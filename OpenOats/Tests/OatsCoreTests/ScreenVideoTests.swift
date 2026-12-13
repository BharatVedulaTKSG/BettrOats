import Foundation
@testable import OatsCore
import Testing

@Suite struct ScreenVideoTests {
    private func folder() throws -> MeetingFolder {
        let store = MeetingStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("oats-video-\(UUID().uuidString)"))
        return try store.create(startedAt: Date(), language: "en")
    }

    @Test func namesFollowTheSecondTheyStartAt() {
        #expect(ScreenVideoSegment.name(at: 754.9) == "000754.mov")
        #expect(ScreenVideoSegment.start(ofName: "000754.mov") == 754)
        #expect(ScreenVideoSegment.start(ofName: "000754.png") == nil)
        #expect(ScreenVideoSegment.start(ofName: "notes.mov") == nil)
    }

    @Test func segmentsAreListedInOrderAndNeverOverwritten() throws {
        let folder = try folder()
        #expect(folder.videoSegments().isEmpty)
        let late = try folder.newVideoSegmentURL(at: 300)
        try Data().write(to: late)
        let early = try folder.newVideoSegmentURL(at: 12.6)
        try Data().write(to: early)
        let again = try folder.newVideoSegmentURL(at: 12.2)
        #expect(again.lastPathComponent == "000013.mov")
        try Data().write(to: again)
        try Data().write(to: folder.videoFolder.appendingPathComponent("stray.txt"))
        #expect(folder.videoSegments().map(\.start) == [12, 13, 300])
    }

    @Test func oldSettingsReadAsOff() throws {
        let settings = try JSONDecoder().decode(Settings.self, from: Data("{}".utf8))
        #expect(settings.screenVideo == .off)
        var on = Settings()
        on.screenVideo = .wholeScreen
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(on))
        #expect(back.screenVideo == .wholeScreen)
    }

    @Test func deletingAudioDeletesTheVideo() throws {
        let folder = try folder()
        try Data().write(to: folder.newVideoSegmentURL(at: 0))
        try Processing.finishAudio(folder, keep: true)
        #expect(folder.videoSegments().count == 1)
        try Processing.finishAudio(folder, keep: false)
        #expect(!FileManager.default.fileExists(atPath: folder.videoFolder.path))
    }
}
