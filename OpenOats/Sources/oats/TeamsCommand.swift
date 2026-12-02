import ApplicationServices
import Foundation
import OatsCapture
import OatsCore

/// `oats teams [--all]`: what the Accessibility API sees of a Microsoft Teams call, to design mute detection and speaker
/// names from a real call. Prints each window's title; for call windows (not Teams' main window, which holds chats) it
/// prints the controls (buttons, toggles, tabs) whose labels mention the mic, muting, speaking or people, never message
/// text. `--all` prints every control's label in call windows. Reads only; asks Teams' web view to expose its
/// accessibility tree, as screen readers do.
func teamsCommand(all: Bool) throws {
    guard TeamsWindows.allowed else {
        TeamsWindows.requestAccess()
        throw CLIError("Allow this terminal under System Settings → Privacy & Security → Accessibility, then run it again.")
    }
    let keywords = ["mute", "unmute", "mic", "speak", "talking", "people", "participant", "attendee", "roster", "leave",
                    "hang up", "camera", "share", "raise", "in this meeting", "in call", "call with"]
    var printed = 0
    for (pid, windows) in TeamsWindows.windowElements() {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        for window in windows {
            let title = TeamsWindows.string(window, kAXTitleAttribute) ?? ""
            print("WINDOW \"\(title)\"")
            // The main window ("Chat | …", "Calendar | …") holds conversations: titles only.
            guard CallTitle.from(teamsWindowTitles: [title]) != nil else {
                print("  (main window: contents not read)")
                continue
            }
            var seen = 0
            TeamsWindows.walk(window, depth: 0, limit: 40) { element, depth in
                seen += 1
                let role = TeamsWindows.string(element, kAXRoleAttribute) ?? "?"
                guard ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuButton", "AXPopUpButton", "AXTab", "AXToggle", "AXImage",
                       "AXListItem"].contains(role) else { return }
                let text = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute]
                    .compactMap { TeamsWindows.string(element, $0) }.filter { !$0.isEmpty }
                guard !text.isEmpty else { return }
                let joined = text.joined(separator: " · ")
                guard all || keywords.contains(where: joined.lowercased().contains) else { return }
                printed += 1
                print(String(repeating: "  ", count: min(depth, 12)) + "\(role) \"\(joined.prefix(160))\"")
            }
            print("  (\(seen) elements)")
        }
    }
    if printed == 0 { print("Nothing call-related found. Run it during a Teams call, with the call window open.") }
    if let roster = TeamsRoster.read() {
        let initials = { (name: String) in name.split(separator: " ").compactMap { $0.first.map(String.init) }.joined().uppercased() }
        print("Roster (\(roster.tiles.count) tiles): " + roster.tiles.map { tile in
            "\(tile.isMe ? "you" : initials(tile.name)) \(tile.muted.map { $0 ? "muted" : "unmuted" } ?? "?")" }.joined(separator: ", "))
    }
    let muted = TeamsMute().read()
    print("Your mic in Teams: \(muted.map { $0 ? "muted" : "unmuted" } ?? "no call window found")")
}
