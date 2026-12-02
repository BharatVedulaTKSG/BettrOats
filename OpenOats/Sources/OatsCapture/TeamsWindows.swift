import AppKit
import ApplicationServices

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
        guard allowed else { return [] }
        return NSWorkspace.shared.runningApplications
            .filter { bundleIDs.contains($0.bundleIdentifier ?? "") }
            .flatMap { app -> [String] in
                let element = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(element, 0.5) // a busy Teams must never stall the app
                var windows: AnyObject?
                guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &windows) == .success,
                      let list = windows as? [AXUIElement] else { return [] }
                return list.compactMap { window in
                    var title: AnyObject?
                    AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
                    return (title as? String).flatMap { $0.isEmpty ? nil : $0 }
                }
            }
    }
}
