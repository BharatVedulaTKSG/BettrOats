import Foundation

/// A Meeting's title from the titles of the Teams windows open during a Call: the meeting's subject for a meeting,
/// "Call with Jane Doe" (or "Call with Jane Doe, Raj Patel and Ana Silva") for a call with people.
///
/// Teams' main window is titled "<section> | <selected item>" ("Chat | Jane Doe"), so a window whose first part is a
/// Teams section is never the call. What a call window is called isn't documented: the rules below cover the
/// shapes seen so far, and every set of titles a recording sees is logged in its folder (`teams-titles.log`) to
/// tune them. Re-read during the recording, so a person added mid-call updates the title.
public enum CallTitle {
    /// First parts of Teams' main-window titles (its sidebar sections), lowercased.
    static let sections: Set<String> = [
        "activity", "chat", "teams", "calendar", "calls", "onedrive", "files", "apps", "copilot", "communities",
        "settings", "notifications", "search", "people", "help", "microsoft teams", "teams and channels", "meet",
        "assignments", "approvals", "planner", "viva", "loop", "store", "",
    ]

    /// Words that make a title a meeting's subject rather than people's names, lowercased.
    static let meetingWords: Set<String> = [
        "sync", "meeting", "meet", "review", "demo", "status", "discussion", "session", "standup", "stand-up", "weekly",
        "daily", "monthly", "call", "huddle", "workshop", "planning", "interview", "kickoff", "kick-off", "retro",
        "retrospective", "update", "onboarding", "enablement", "architecture", "team", "project", "training", "catch-up",
        "catchup", "check-in", "checkin", "checkpoint", "readiness", "reediness", "sprint", "presentation", "webinar",
        "town", "hall", "all-hands", "1:1", "connect", "touchpoint", "office", "hours", "test", "practice", "deep",
        "dive", "brainstorm", "alignment", "walkthrough", "handover", "followup", "follow-up", "prep", "sync-up",
    ]

    /// The title for the Call, or nil when no window looks like one.
    public static func from(teamsWindowTitles titles: [String]) -> String? {
        // Seen in a real call: "Meeting compact view | <subject>" while the meeting shrinks to its compact window.
        let titles = titles.map { raw in
            let parts = raw.components(separatedBy: " | ")
            return parts.count > 1 && parts[0].lowercased().hasSuffix("compact view") ? parts.dropFirst().joined(separator: " | ") : raw
        }
        for raw in titles {
            var parts = raw.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            while let last = parts.last, last.lowercased() == "microsoft teams" || last.isEmpty { parts.removeLast() }
            guard let first = parts.first, !sections.contains(first.lowercased()) else { continue }
            // A meeting subject may itself contain "|" ("Data Team Sync || Acme"): keep it whole.
            let name = raw.replacingOccurrences(of: "| Microsoft Teams", with: "")
                .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "|")))
                .trimmingCharacters(in: .whitespaces)
            return title(for: name)
        }
        return nil
    }

    /// "Jane Doe" → "Call with Jane Doe"; "Jane Doe, Raj Patel" → "Call with Jane Doe and Raj Patel"; a subject as is.
    static func title(for name: String) -> String {
        let lower = name.lowercased()
        if lower.hasPrefix("call with ") || lower.hasPrefix("meeting with ") || lower.hasPrefix("meeting in ") { return name }
        let names = name
            .replacingOccurrences(of: " & ", with: ", ")
            .replacingOccurrences(of: " and ", with: ", ")
            .components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !names.isEmpty, names.allSatisfy(looksLikePerson) else { return name }
        return "Call with " + list(names)
    }

    /// One to five words of letters (and ' - .), none of them a meeting word, each starting with a capital letter
    /// (or a lowercase particle like "de", "van"); a name in capitals ("JANE MARIE COOPER") counts.
    static func looksLikePerson(_ text: String) -> Bool {
        let words = text.split(separator: " ").map(String.init)
        guard (1...5).contains(words.count), words.contains(where: { $0.count > 1 }) else { return false }
        let particles: Set<String> = ["de", "da", "van", "von", "der", "del", "la", "le", "bin", "al"]
        return words.allSatisfy { word in
            let lower = word.lowercased()
            guard !meetingWords.contains(lower), word.allSatisfy({ $0.isLetter || "'-.".contains($0) }) else { return false }
            return particles.contains(word) || word.first?.isUppercase == true
        } && !(words.count == 1 && words[0].count <= 3 && words[0].uppercased() == words[0]) // "GDB", "UX"
    }

    /// "A", "A and B", "A, B and C"; more than four: "A, B, C and 2 others".
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 1: return names[0]
        case 2...4: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        default: return names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) others"
        }
    }
}
