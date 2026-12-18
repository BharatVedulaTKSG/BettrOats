import Foundation

/// Folders: names you file Meetings under. A Meeting can be in several. They live in `meeting.json` and, as `tags`,
/// in the Meeting file, so Obsidian and other tools see them too.
public enum Folders {
    public struct Folder: Sendable, Equatable, Identifiable {
        public var id: String { name }
        public var name: String
        public var count: Int
    }

    /// A name that is safe in the frontmatter's inline list: no `, [ ] " # :` and no surrounding spaces.
    public static func clean(_ name: String) -> String {
        name.filter { !",[]\"#:\n".contains($0) }.trimmingCharacters(in: .whitespaces)
    }

    /// Cleaned names, without blanks or repeats (case ignored), in the order given.
    public static func clean(_ names: [String]) -> [String] {
        names.map(clean).reduce(into: [String]()) { out, name in
            if !name.isEmpty, !out.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { out.append(name) }
        }
    }

    /// Every folder in use with how many Meetings it holds, by name.
    public static func all(_ lists: [[String]]) -> [Folder] {
        var counts: [String: Int] = [:]
        for name in lists.flatMap({ $0 }) {
            counts[counts.keys.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name, default: 0] += 1
        }
        return counts.map { Folder(name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

extension MeetingStore {
    /// Every folder in use.
    public func folders() -> [Folders.Folder] {
        Folders.all(list().map { (try? $0.readStatus().folders) ?? [] })
    }

    /// Puts the Meeting in exactly these folders. The Meeting file's `tags` follow, keeping `self-recording` and any
    /// tag you added by hand; an unedited file stays recognised as unedited. Throws `MeetingError.busy` while the
    /// Meeting is being recorded or processed.
    public func setFolders(_ names: [String], for folder: MeetingFolder) throws {
        let lock = try folder.lock()
        defer { withExtendedLifetime(lock) {} }
        let names = Folders.clean(names)
        let old = try folder.readStatus().folders ?? []
        try Processing.editMeetingFile(folder) { lines in
            guard let fields = Frontmatter.fieldLines(lines) else { return }
            let at = fields.first { lines[$0].hasPrefix("tags:") }
            // ponytail: a block list (`tags:` then `- a` lines, written by hand) is left alone; only `meeting.json` changes.
            if let at, lines[at].dropFirst(5).trimmingCharacters(in: .whitespaces).isEmpty { return }
            let kept = MeetingFileHeader.tags(at.map { String(lines[$0].dropFirst(5)) }).filter { !old.contains($0) && !names.contains($0) }
            let tags = kept + names
            switch (at, tags.isEmpty) {
            case let (at?, true): lines.remove(at: at)
            case let (at?, false): lines[at] = MeetingFileWriter.tagsLine(tags)
            case (nil, false): lines.insert(MeetingFileWriter.tagsLine(tags), at: fields.first { lines[$0].hasPrefix("x_openoats_meeting:") } ?? fields.upperBound)
            case (nil, true): break
            }
        }
        try folder.updateStatus { $0.folders = names.isEmpty ? nil : names }
    }
}
