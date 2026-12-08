import Foundation
import OatsCore

/// `oats name <person> [--write]`: which finished Meetings would get `person`'s name on a voice that went unnamed
/// (as when you name them in the app), and why. Changes nothing unless `--write`.
func nameCommand(_ person: String, write: Bool) {
    let folders = meetingStore.list()
    let plan = Processing.nameFlowPlan(person, in: folders, voiceBookURL: VoiceBook.defaultURL)
    for step in plan {
        print("\(step.folder.id): \(step.label) → \(person) (\(Int(step.pick.confidence * 100))%, \(step.pick.because.joined(separator: "+")))")
    }
    if write {
        let changed = Processing.flowName(person, in: folders, voiceBookURL: VoiceBook.defaultURL)
        print("Named \(person) in \(changed.count) more Meeting\(changed.count == 1 ? "" : "s").")
    } else {
        print("\(plan.count) Meeting\(plan.count == 1 ? "" : "s") would change (dry run; --write to apply).")
    }
}
