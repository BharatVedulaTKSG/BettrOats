import Foundation
import OatsCore
import OatsOnDevice

/// `oats speakers <meeting-id>`: separates a Meeting's System track into voices and shows how long each spoke and the
/// names `SpeakerNaming` would give them from the Meeting's Teams log and the voice book. Changes nothing.
func speakersCommand(_ id: String, threshold: Double = 0.6, minSpeakers: Int? = nil, explain: Bool = false) async throws {
    guard let folder = meetingStore.folder(id: id) else { throw CLIError("No Meeting \(id).") }
    guard let audio = folder.trackFiles(.system).first else { throw CLIError("This Meeting has no System track (kept audio).") }
    let started = Date()
    let separation = try await OnDeviceSpeakers(threshold: threshold, minSpeakers: minSpeakers).separate(audio)
    let guesses = SpeakerNaming.guess(separation, signals: folder.readTeamsSignals(), voices: VoiceBook.load())
    print(String(format: "%d voices in %.0f s of audio (took %.0f s)", separation.speakers.count,
                 TrackAudio.duration(of: audio), Date().timeIntervalSince(started)))
    for voice in separation.speakers {
        let talk = separation.talkTime[voice] ?? 0
        let turns = separation.spans.filter { $0.speaker == voice }.count
        let guess = guesses[voice].map { "\($0.name) (\(Int($0.confidence * 100))%, \($0.because.joined(separator: "+")))" } ?? "unnamed"
        print(String(format: "  %@: %4.0f s in %3d turns, first at %@ → %@", voice, talk, turns,
                     Duration.seconds(separation.spans.first { $0.speaker == voice }?.start ?? 0).formatted(.time(pattern: .minuteSecond)), guess))
        if explain {
            // The best three names for this voice and what spoke for each: why it was named, or why not.
            let all = SpeakerNaming.scores(separation, signals: folder.readTeamsSignals(), voices: VoiceBook.load())
            for pick in all.filter({ $0.voice == voice }).sorted(by: { $0.score > $1.score }).prefix(3) {
                print(String(format: "      %3.0f%%  %@  [%@]", pick.score * 100, pick.name, pick.because.joined(separator: "+")))
            }
        }
    }
}
