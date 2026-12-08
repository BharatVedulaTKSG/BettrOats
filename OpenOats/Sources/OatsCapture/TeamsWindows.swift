import AppKit
import ApplicationServices
import OatsCore

/// The titles of Microsoft Teams' open windows, read with the Accessibility API (window titles only, never their
/// contents). Needs the Accessibility permission; without it, or without Teams running, it returns nothing.
public enum TeamsWindows {
    static let bundleIDs = ["com.microsoft.teams2", "com.microsoft.teams"]

    public static var allowed: Bool { AXIsProcessTrusted() }

    /// Shows macOS's "OpenOats would like to control this computer using accessibility features" prompt (once a launch).
    public static func requestAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) // kAXTrustedCheckOptionPrompt
    }

    public static var privacySettings: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    }

    /// Window titles, frontmost window first.
    public static func titles() -> [String] {
        windowElements().flatMap { $0.windows }.compactMap { string($0, kAXTitleAttribute).flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// Teams' processes and their windows.
    public static func windowElements() -> [(pid: pid_t, windows: [AXUIElement])] {
        guard allowed else { return [] }
        return NSWorkspace.shared.runningApplications
            .filter { bundleIDs.contains($0.bundleIdentifier ?? "") }
            .map { app in
                let element = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(element, 0.5) // a busy Teams must never stall the app
                var windows: AnyObject?
                AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &windows)
                return (app.processIdentifier, windows as? [AXUIElement] ?? [])
            }
    }

    public static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// Depth-first over `element`'s children, at most `limit` levels and 20 000 elements.
    public static func walk(_ element: AXUIElement, depth: Int, limit: Int, _ visit: (AXUIElement, Int) -> Void) {
        var budget = 20_000
        func go(_ e: AXUIElement, _ d: Int) {
            guard budget > 0 else { return }
            budget -= 1
            visit(e, d)
            guard d < limit else { return }
            var children: AnyObject?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &children) == .success,
                  let list = children as? [AXUIElement] else { return }
            for child in list { go(child, d + 1) }
        }
        go(element, depth)
    }
}

/// Whether you are muted in a Teams call, from the call window's mic button ("Mute mic" while you can be heard,
/// "Unmute mic" while muted). Finds the button once and then only re-reads its label, so polling it is cheap.
/// Not thread-safe: the app reads it from the main thread.
public final class TeamsMute: @unchecked Sendable {
    private var button: AXUIElement?
    private var exposed: Set<pid_t> = []

    public init() {}

    /// true = muted, false = unmuted, nil = no Teams call window (or no permission).
    public func read() -> Bool? {
        if let button, let state = Self.state(of: button) { return state }
        button = find()
        return button.flatMap(Self.state)
    }

    public func reset() { button = nil }

    /// Presses the call window's mic button, as clicking it would (mute ↔ unmute). false when there's no button.
    @discardableResult public func press() -> Bool {
        guard let button = button ?? find() else { return false }
        self.button = button
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    static func state(of button: AXUIElement) -> Bool? {
        let label = [kAXDescriptionAttribute, kAXTitleAttribute].compactMap { TeamsWindows.string(button, $0) }.first { !$0.isEmpty }
        guard let label = label?.lowercased() else { return nil }
        if label.hasPrefix("unmute") { return true }
        if label.hasPrefix("mute") { return false }
        return nil
    }

    private func find() -> AXUIElement? {
        for (pid, windows) in TeamsWindows.windowElements() {
            if !exposed.contains(pid) {
                // Teams draws its call controls in a web view, which exposes them only when asked (as for screen readers).
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
                exposed.insert(pid)
            }
            for window in windows {
                guard let title = TeamsWindows.string(window, kAXTitleAttribute), CallTitleCheck.isCallWindow(title) else { continue }
                var found: AXUIElement?
                TeamsWindows.walk(window, depth: 0, limit: 40) { element, _ in
                    guard found == nil, TeamsWindows.string(element, kAXRoleAttribute) == "AXButton", Self.state(of: element) != nil,
                          let label = TeamsWindows.string(element, kAXDescriptionAttribute) ?? TeamsWindows.string(element, kAXTitleAttribute),
                          label.lowercased().contains("mic") || label.lowercased().hasPrefix("mute") || label.lowercased().hasPrefix("unmute")
                    else { return }
                    found = element
                }
                if let found { return found }
            }
        }
        return nil
    }
}

/// Call windows are the ones `CallTitle` names; Teams' main window ("Chat | …") never is.
enum CallTitleCheck {
    static func isCallWindow(_ title: String) -> Bool { CallTitle.from(teamsWindowTitles: [title]) != nil }
}

/// The people in a Teams call, from the participant tiles of its call window ("Jane Doe, …, muted, …"; your own tile
/// starts "Myself video, <your name>"), with each tile's frame on screen (top-left origin), for the speaking-ring check.
public enum TeamsRoster {
    public struct Tile: Sendable, Equatable {
        public var name: String
        /// true "muted", false "Unmuted", nil when the tile says neither.
        public var muted: Bool?
        public var isMe: Bool
        public var frame: CGRect
    }

    /// The call window's title and its tiles; nil without a call window (or the permission).
    public static func read() -> (window: String, frame: CGRect, tiles: [Tile])? {
        for (_, windows) in TeamsWindows.windowElements() {
            for window in windows {
                guard let title = TeamsWindows.string(window, kAXTitleAttribute), CallTitleCheck.isCallWindow(title) else { continue }
                var tiles: [Tile] = []
                TeamsWindows.walk(window, depth: 0, limit: 40) { element, _ in
                    guard TeamsWindows.string(element, kAXRoleAttribute) == "AXMenuItem",
                          let label = TeamsWindows.string(element, kAXDescriptionAttribute) ?? TeamsWindows.string(element, kAXTitleAttribute),
                          let tile = parse(label, frame: frame(of: element) ?? .zero) else { return }
                    tiles.append(tile)
                }
                if !tiles.isEmpty { return (title, frame(of: window) ?? .zero, tiles) }
            }
        }
        return nil
    }

    static func parse(_ label: String, frame: CGRect) -> Tile? {
        let parts = label.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first, !first.isEmpty else { return nil }
        let me = first.lowercased().hasPrefix("myself")
        let name = me ? (parts.count > 1 ? parts[1] : "") : first
        guard !name.isEmpty, !TeamsSnapshot.isNotice(label) else { return nil }
        let words = Set(parts.dropFirst().map { $0.lowercased() })
        // Teams says "muted" on a muted tile and nothing on an unmuted one (only your own tile says "Unmuted").
        let muted: Bool? = words.contains("muted") ? true : false
        return Tile(name: name, muted: muted, isMe: me, frame: frame)
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        var position: AnyObject?, size: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGRect(origin: point, size: extent)
    }
}
