import AppKit
import OatsCore
import SwiftUI

/// Copy & share for a Meeting file: its notes, its transcript, a clean version for a Teams chat, and the file itself
/// through the share sheet. In the Meeting's ⋯ menu and its context menu.
struct ShareMenuItems: View {
    let file: URL?

    var body: some View {
        let text = Self.text(of: file)
        Section {
            Button("Copy Notes") { Self.copy(text?.notesMarkdown) }
                .disabled(text?.notes.isEmpty ?? true)
            Button("Copy Transcript") { Self.copy(text?.transcriptText) }
                .disabled(text?.lines.isEmpty ?? true)
            Button("Copy for Teams") { Self.copy(text?.teamsText) }
                .disabled(text == nil)
                .help("Plain text that pastes cleanly into a Teams chat: the title, who was there and the notes.")
            if let file {
                ShareLink(item: file) { Label("Share Meeting File…", systemImage: "square.and.arrow.up") }
            }
        }
    }

    static func text(of file: URL?) -> MeetingText? {
        file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(MeetingText.init)
    }

    @discardableResult static func copy(_ string: String?) -> Bool {
        guard let string, !string.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(string, forType: .string)
    }
}
