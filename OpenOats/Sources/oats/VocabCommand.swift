import Foundation
import OatsCore

/// `oats vocab <meeting-id>`: a dry run of the Vocabulary over a Meeting's transcribed tracks. Prints every line the
/// current Vocabulary (Settings plus the Meeting's automatic terms) would spell differently, and writes nothing.
func vocabCommand(_ id: String) throws {
    guard let folder = meetingStore.folder(id: id) else { throw CLIError("No Meeting \(id).") }
    let s = settings.load()
    let vocabulary = s.autoVocabulary
        ? Vocabulary(s.vocabulary).adding(AutoVocabulary.terms(for: folder, voices: VoiceBook.load()))
        : Vocabulary(s.vocabulary)
    var changed = 0, total = 0
    for track in Track.allCases {
        for segment in folder.readCheckpoint(track.rawValue, as: [TimedSegment].self) ?? [] {
            total += 1
            let fixed = vocabulary.apply(segment.text)
            guard fixed != segment.text else { continue }
            changed += 1
            print("[\(track.rawValue) \(Int(segment.start))s]\n  - \(segment.text)\n  + \(fixed)")
        }
    }
    print("\(changed) of \(total) lines would change.")
}
