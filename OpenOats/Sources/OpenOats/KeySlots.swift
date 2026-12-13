import AppKit
import OatsCore
import SwiftUI

/// Where a key goes: the Notes service, the Transcription service, or the Anthropic Admin key (usage only).
enum KeySlot: Hashable { case notes, transcription, admin }

enum KeyCheckState: Equatable {
    case checking
    case valid(KeyCheck)
    case failed(String)
}

enum TestState: Equatable {
    case running
    case passed(TestReport)
    case failed(String)
}

enum OrgUsageState: Equatable {
    case loading
    case report(AnthropicOrgUsage.Report)
    case failed(String)
}

/// Something to say after a paste, before (or instead of) saving it.
enum KeyNotice: Equatable {
    case emptyClipboard
    case notAKey
    /// A key for another service: offer to switch to its Preset, or save it here anyway.
    case otherService(key: String, issuer: APIKeys.Issuer)
    /// An Admin key pasted where notes need an ordinary one: offer it to Usage.
    case adminKey(key: String)
    /// An ordinary key pasted where the Admin key goes.
    case notAdmin
    case saved
    case removed
}

extension SettingsModel {
    // MARK: Which key

    func keyAccount(_ slot: KeySlot) -> String {
        switch slot {
        case .notes: SettingsStore.keyAccount(for: settings.notes)
        case .transcription: SettingsStore.keyAccount(for: settings.transcription)
        case .admin: SettingsStore.adminKeyAccount
        }
    }

    /// The issuer this slot's keys come from, when its Preset says (a custom server: nil, anything goes).
    func expectedIssuer(_ slot: KeySlot) -> APIKeys.Issuer? {
        switch slot {
        case .notes: APIKeys.Issuer(preset: settings.notes.preset)
        case .transcription: APIKeys.Issuer(preset: settings.transcription.preset)
        case .admin: .anthropicAdmin
        }
    }

    func keyServiceName(_ slot: KeySlot) -> String {
        switch slot {
        case .notes: settings.notes.preset ?? URL(string: settings.notes.address ?? "")?.host() ?? "the server"
        case .transcription: settings.transcription.preset ?? URL(string: settings.transcription.address ?? "")?.host() ?? "the server"
        case .admin: "Anthropic"
        }
    }

    /// The saved key, read from the Keychain once per account and kept for this session.
    func savedKey(_ slot: KeySlot) -> String? {
        let account = keyAccount(slot)
        if !keyCacheRead.contains(account) {
            keyCacheRead.insert(account)
            let value = store.secrets.secret(account)
            if let value { DispatchQueue.main.async { self.keyCache[account] = value } }
            return value
        }
        return keyCache[account]
    }

    /// Notes Presets with a key saved, so the Backend menu can mark them.
    func presetsWithKeys() -> Set<String> {
        Set(Preset<NotesBackendType>.all.filter { $0.needsKey }.map(\.name).filter { name in
            let account = SettingsStore.keyAccount(for: NotesConfig(type: .openAICompatible, preset: name))
            if keyCacheRead.contains(account) { return keyCache[account] != nil }
            return store.secrets.secret(account) != nil
        })
    }

    // MARK: Paste, type, copy, remove

    /// Reads the clipboard, tidies what was copied, and saves it unless it's clearly for something else.
    func pasteKey(_ slot: KeySlot) {
        guard let raw = NSPasteboard.general.string(forType: .string), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            keyNotices[slot] = .emptyClipboard
            return
        }
        offerKey(APIKeys.clean(raw), to: slot)
    }

    /// A pasted or typed key: saved, or a notice when it looks like another service's.
    func offerKey(_ key: String, to slot: KeySlot) {
        guard APIKeys.looksLikeKey(key) else { keyNotices[slot] = .notAKey; return }
        let issuer = APIKeys.issuer(of: key), expected = expectedIssuer(slot)
        if slot == .admin {
            guard issuer == .anthropicAdmin else { keyNotices[slot] = .notAdmin; return }
        } else if issuer == .anthropicAdmin {
            keyNotices[slot] = .adminKey(key: key)
            return
        } else if let issuer, let expected, issuer != expected, Self.distinctive(issuer) || Self.distinctive(expected) {
            keyNotices[slot] = .otherService(key: key, issuer: issuer)
            return
        }
        saveKey(key, to: slot)
    }

    /// Prefixes that say for sure whose key it is (an `sk-` key could be OpenAI's or a router's).
    static func distinctive(_ issuer: APIKeys.Issuer) -> Bool { [.anthropic, .anthropicAdmin, .openRouter, .gemini, .groq].contains(issuer) }

    func saveKey(_ key: String?, to slot: KeySlot) {
        let account = keyAccount(slot)
        store.secrets.setSecret(key, account)
        keyCacheRead.insert(account)
        keyCache[account] = key?.isEmpty == false ? key : nil
        keyChecks[account] = nil
        keyNotices[slot] = key == nil ? .removed : .saved
        typingKey = nil
        if slot == .notes { notesTest = nil }
        if slot == .admin { orgUsage = nil }
        checkKey(slot)
    }

    /// The notice's "Switch to OpenRouter": choose that Preset, then save the key there.
    func switchAndSave(_ key: String, issuer: APIKeys.Issuer, slot: KeySlot) {
        switch slot {
        case .notes:
            guard let preset = Preset<NotesBackendType>.all.first(where: { $0.name == issuer.preset }) else { return saveKey(key, to: slot) }
            settings.notes = BackendConfig(type: preset.type, preset: preset.name)
        case .transcription:
            guard let preset = Preset<TranscriptionBackendType>.all.first(where: { $0.name == issuer.preset }) else { return saveKey(key, to: slot) }
            settings.transcription = BackendConfig(type: preset.type, preset: preset.name)
        case .admin: break
        }
        saveKey(key, to: slot)
    }

    /// Copies the key, marked concealed and transient so clipboard managers don't keep it.
    func copyKey(_ slot: KeySlot) {
        guard let key = savedKey(slot) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(key, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.writeObjects([item])
    }

    /// Removes the key from the Keychain after asking.
    func removeKey(_ slot: KeySlot) {
        let service = keyServiceName(slot)
        let alert = NSAlert()
        alert.messageText = slot == .admin ? "Remove the Admin key?" : "Remove your \(service) key?"
        alert.informativeText = slot == .admin
            ? "Usage will show only what BettrOats counted itself. The key stays valid at Anthropic until you revoke it there."
            : "BettrOats won't be able to use \(service) until you add a key again. The key stays valid at \(service) until you revoke it there."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        saveKey(nil, to: slot)
    }

    // MARK: Check

    /// Checks the slot's key once per session (or again after a change).
    func checkKeyIfNeeded(_ slot: KeySlot) {
        guard keyChecks[keyAccount(slot)] == nil else { return }
        checkKey(slot)
    }

    /// Lists the models the key reaches (Notes), or reads the organisation's usage (Admin). Transcription keys are
    /// proved by Test instead.
    func checkKey(_ slot: KeySlot) {
        let account = keyAccount(slot)
        switch slot {
        case .transcription:
            return
        case .admin:
            guard savedKey(.admin) != nil else { return }
            refreshOrgUsage()
        case .notes:
            let config = settings.notes
            guard config.type != .none, let address = store.resolved(config).address else { return }
            let key = savedKey(.notes)
            let needsKey = Preset<NotesBackendType>.all.first { $0.name == config.preset }?.needsKey ?? false
            if needsKey, key == nil { keyChecks[account] = nil; return }
            keyChecks[account] = .checking
            let service = keyServiceName(.notes)
            Task {
                let state: KeyCheckState
                do { state = .valid(try await ModelCatalog.fetch(config.type, address: address, key: key)) } catch {
                    state = .failed(ServiceProblem.explain(error, service: service, model: nil))
                }
                if keyAccount(.notes) == account { keyChecks[account] = state }
            }
        }
    }

    /// The models the Notes key reaches, once checked.
    var notesModels: [ModelInfo] {
        if case .valid(let check) = keyChecks[keyAccount(.notes)] { return check.models }
        return []
    }

    // MARK: Usage

    /// Re-reads the usage log and the Meeting titles it refers to.
    func refreshUsage() {
        guard let ledger = store.usageLedger else { return }
        let records = ledger.records()
        usage = UsageSummary(records)
        let ids = Set(usage.meetings.prefix(8).map(\.id))
        if !ids.isEmpty {
            let entries = AppModel.shared.store.entries(notesFolder: settings.notesFolder)
            meetingTitles = Dictionary(entries.filter { ids.contains($0.id) }.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// The organisation's spend this month, from Anthropic (Admin key only).
    func refreshOrgUsage() {
        guard let key = savedKey(.admin) else { orgUsage = nil; return }
        orgUsage = .loading
        let start = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
        Task {
            do { orgUsage = .report(try await AnthropicOrgUsage.fetch(adminKey: key, start: start)) } catch {
                orgUsage = .failed(ServiceProblem.explain(error, service: "Anthropic", model: nil))
            }
        }
    }
}
