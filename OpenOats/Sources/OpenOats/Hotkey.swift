import AppKit
import Carbon.HIToolbox

/// A global hotkey; Carbon key code and modifiers, saved per `Role` (JSON; `null` = off). One toggles recording
/// (⌃⌥⌘R), the other a Self-recording of your microphone alone (⌃⌥⌘M).
struct Hotkey: Codable, Equatable {
    enum Role: UInt32, CaseIterable {
        case record = 1, selfRecording = 2

        var defaultsKey: String { self == .record ? "v2.hotkey" : "v2.selfHotkey" }
        var standard: Hotkey {
            Hotkey(keyCode: UInt32(self == .record ? kVK_ANSI_R : kVK_ANSI_M), modifiers: UInt32(controlKey | optionKey | cmdKey))
        }
    }

    static let defaultsKey = Role.record.defaultsKey
    static let standard = Role.record.standard

    var keyCode: UInt32
    var modifiers: UInt32

    @MainActor static var saved: Hotkey? {
        get { saved(.record) }
        set { save(newValue, for: .record) }
    }

    @MainActor static func saved(_ role: Role) -> Hotkey? {
        guard let data = AppModel.shared.settings.defaults.data(forKey: role.defaultsKey) else { return role.standard }
        return try? JSONDecoder().decode(Hotkey?.self, from: data) ?? nil
    }

    @MainActor static func save(_ hotkey: Hotkey?, for role: Role) {
        AppModel.shared.settings.defaults.set(try? JSONEncoder().encode(hotkey), forKey: role.defaultsKey)
        HotkeyMonitor.register(hotkey, for: role)
    }

    /// A key-down with at least one of ⌃⌥⌘ (shift alone would swallow typing), or nil.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        let pairs: [(NSEvent.ModifierFlags, Int)] = [(.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
        modifiers = UInt32(pairs.filter { flags.contains($0.0) }.reduce(0) { $0 | $1.1 })
        keyCode = UInt32(event.keyCode)
        guard !flags.intersection([.control, .option, .command]).isEmpty, Self.keyNames[Int(keyCode)] != nil else { return nil }
    }

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// e.g. "⌃⌥⌘R".
    var label: String {
        let symbols = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        let key = Self.keyNames[Int(keyCode)] ?? "?"
        return symbols.filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + key
    }

    private static let keyNames: [Int: String] = Dictionary(uniqueKeysWithValues: zip(
        [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J,
         kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T,
         kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z],
        "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
    ))
}

@MainActor
enum HotkeyMonitor {
    private static var refs: [Hotkey.Role: EventHotKeyRef] = [:]
    private static var installed = false

    /// Both saved hotkeys, at launch.
    static func registerSaved() {
        for role in Hotkey.Role.allCases { register(Hotkey.saved(role), for: role) }
    }

    /// Replaces the registered hotkey for `role` (Settings calls this after saving one); nil turns it off.
    static func register(_ hotkey: Hotkey?, for role: Hotkey.Role = .record) {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &id)
                MainActor.assumeIsolated {
                    if Hotkey.Role(rawValue: id.id) == .selfRecording { AppModel.shared.toggleSelfRecording() }
                    else { AppModel.shared.toggleRecording() }
                }
                return noErr
            }, 1, &spec, nil, nil)
        }
        if let ref = refs[role] { UnregisterEventHotKey(ref) }
        refs[role] = nil
        guard let hotkey else { return }
        var ref: EventHotKeyRef?
        RegisterEventHotKey(hotkey.keyCode, hotkey.modifiers, EventHotKeyID(signature: 0x4F_41_54_53, id: role.rawValue),
                            GetApplicationEventTarget(), 0, &ref)
        refs[role] = ref
    }
}
