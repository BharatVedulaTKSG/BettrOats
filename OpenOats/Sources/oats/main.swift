import Foundation
import OatsCapture
import OatsCore
import OatsOnDevice

let usage = """
usage: oats transcribe <audio> [<system-audio>] [--language <code>] [--model <on-device model>] > meeting.md
       oats process <meeting-id> [--notes-folder <dir>]
       oats notes <meeting> [--template <id>]
       oats record [--fake-source] [--seconds <n>] [--notes-folder <dir>]
       oats live <meeting-id> [--from-end]
       oats recover [--notes-folder <dir>]
       oats download
       oats calls
       oats teams [--all]
       oats echo <meeting-id> [--write]
       oats speakers <meeting-id>
       oats name <person> [--write]   (dry run: Meetings where this person's name would flow back)
       oats vocab <meeting-id>        (dry run: the lines the Vocabulary would spell differently)
       oats bench <meeting-id> [--seconds n] [--engine tdt|eou160|eou320|nemotron560|nemotron1120|all]
       oats mcp                       (Model Context Protocol server for Claude, over stdio)
       oats ask                       (a question as JSON on stdin; the answer as JSON lines on stdout)
       oats send <webhook|notion|linear|jira> <meeting-id|test> [--items 1,3]
"""

/// `OATS_APP_CHILD=1`: run as the app's Processing child. API keys come on stdin (JSON account → key, one line), so it never
/// triggers a Keychain prompt, and it exits with the app (the Meeting stays queued and resumes on next launch).
struct PassedSecrets: SecretStore {
    let keys: [String: String]
    func secret(_ account: String) -> String? { keys[account] }
    func setSecret(_ value: String?, _ account: String) {}
}

let appChild = ProcessInfo.processInfo.environment["OATS_APP_CHILD"] == "1"
let parentExit = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .global())
if appChild {
    parentExit.setEventHandler(handler: exitNow)
    parentExit.resume()
    if getppid() == 1 { exit(1) }
}

let settings = SettingsStore(secrets: appChild
    ? PassedSecrets(keys: (try? JSONDecoder().decode([String: String].self, from: Data((readLine() ?? "").utf8))) ?? [:])
    : Keychain(), makers: .withOnDevice { p in
    FileHandle.standardError.write(Data(String(format: "\rDownloading the transcription model… %3.0f%%", p * 100).utf8))
}, usageLedger: UsageLedger())

nonisolated func exitNow() { exit(1) }

/// The on-device model chosen in Settings; nil = Automatic, or a cloud backend is set.
func onDeviceChoice() -> String? {
    let config = settings.load().transcription
    return config.type == .onDevice ? config.model : nil
}

func run(_ folder: MeetingFolder, _ options: ProcessingOptions) async throws -> String {
    let status = try await Processing.run(folder, options: options)
    if let error = status.lastError { throw CLIError(error) }
    return status.meetingFile ?? ""
}

/// Saved settings, with `--notes-folder` applied. `OATS_FAKE_TRANSCRIPTION=<seconds>` (tests) swaps in the fake
/// Transcription backend and skips Notes.
func processingOptions(_ args: inout [String]) -> ProcessingOptions {
    var options = settings.processingOptions()
    if let i = args.firstIndex(of: "--notes-folder"), i + 1 < args.count {
        options.notesFolder = URL(fileURLWithPath: args[i + 1])
        args.removeSubrange(i...(i + 1))
    }
    if let delay = ProcessInfo.processInfo.environment["OATS_FAKE_TRANSCRIPTION"].flatMap(Double.init) {
        options.transcription = FakeTranscription(delay: delay)
        options.notes = nil
    }
    return options
}

var args = Array(CommandLine.arguments.dropFirst())
do {
    switch (args.first, args.count) {
    case ("transcribe", 2...7):
        // A throwaway Meeting: import, process with the saved backends, print the Meeting file, delete everything.
        args.removeFirst()
        var language = settings.load().meetingLanguage
        if let i = args.firstIndex(of: "--language"), i + 1 < args.count {
            language = args[i + 1]
            args.removeSubrange(i...(i + 1))
        }
        var model: String?
        if let i = args.firstIndex(of: "--model"), i + 1 < args.count {
            model = args[i + 1]
            guard OnDeviceModel(rawValue: model!) != nil else {
                throw CLIError("Unknown model \(model!). One of: \(OnDeviceModel.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            args.removeSubrange(i...(i + 1))
        }
        guard (1...2).contains(args.count) else { throw CLIError(usage) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("oats-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let folder = try MeetingStore(root: temp).importAudio(args.map { URL(fileURLWithPath: $0) }, language: language)
        var options = settings.processingOptions()
        options.notesFolder = temp
        options.keepAudio = false
        if let model { options.transcription = OnDeviceTranscription(language: language, choice: model) }
        print(try String(contentsOfFile: try await run(folder, options), encoding: .utf8), terminator: "")
    case ("process", 2...4):
        // Retry an unfinished Meeting, or re-process a done one (needs its kept audio). Prints the Meeting file path.
        // The app runs this as its Processing child, one Meeting at a time.
        args.removeFirst()
        let options = processingOptions(&args)
        guard args.count == 1, let folder = meetingStore.folder(id: args[0]) else { throw CLIError("No Meeting \(args.joined()).") }
        if try folder.readStatus().state == .done { try Processing.prepareReprocess(folder) }
        print(try await run(folder, options))
    case ("download", 1): // onboarding
        try await OnDeviceTranscription(language: settings.load().language, choice: onDeviceChoice()).download()
    case ("notes", 2), ("notes", 4) where args[2] == "--template":
        print(try await notesCommand(args[1], template: args.count == 4 ? args[3] : nil), terminator: "")
    case ("recover", _):
        args.removeFirst()
        try await recoverCommand(options: processingOptions(&args))
    case ("record", _):
        // Mic and system audio, or with --fake-source a deterministic test tone.
        args.removeFirst()
        let options = processingOptions(&args)
        let seconds = args.firstIndex(of: "--seconds").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil }
        let source: any CaptureSource = args.contains("--fake-source") ? ToneSource() : LiveCapture(onProblem: log)
        try await recordCommand(source: source, seconds: seconds, language: settings.load().meetingLanguage, options: options)
    case ("mcp", 1):
        MCPServer(library: MeetingLibrary(store: meetingStore), version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.x",
                  canWrite: { settings.load().mcpWrite }, writeNotes: startNotesChild).serve()
    case ("ask", 1): await askCommand()
    case ("send", 3...5): exit(await sendCommand(Array(args.dropFirst())))
    case ("indic", 2...6): try await indicCommand(Array(args.dropFirst()))
    case ("draft", 2): try await draftCommand(args[1]) // the app's background draft child, during a recording
    case ("bench", 2...6):
        let value = { (flag: String) in args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        if args.contains("--confidence") {
            try await confidenceCommand(args[1], seconds: value("--seconds").flatMap(Double.init) ?? 600)
            break
        }
        let engine = value("--engine") ?? "all"
        try await benchCommand(args[1], seconds: value("--seconds").flatMap(Double.init) ?? 300,
                               engines: engine == "all" ? ["tdt-old", "tdt", "eou320", "nemotron560"] : engine.split(separator: ",").map(String.init))
    case ("calls", 1): callsCommand()
    case ("teams", 1...2): try teamsCommand(all: args.contains("--all"))
    case ("vocab", 2): try vocabCommand(args[1])
    case ("name", 2...3): nameCommand(args[1], write: args.contains("--write"))
    case ("echo", 2...3): try echoCommand(args[1], write: args.contains("--write"))
    case ("speakers", 2...7):
        let value = { (flag: String) in args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        try await speakersCommand(args[1], threshold: value("--threshold").flatMap(Double.init) ?? 0.6,
                                  minSpeakers: value("--min").flatMap(Int.init), explain: args.contains("--explain"))
    case ("live", 2...3): // the app's live preview child
        try await liveCommand(args[1], language: settings.load().meetingLanguage, choice: onDeviceChoice(),
                              fromEnd: args.contains("--from-end"),
                              removeEcho: !args.contains("--keep-echo") && settings.load().echoCancellation)
    default:
        FileHandle.standardError.write(Data("\(usage)\n".utf8))
        exit(2)
    }
} catch {
    FileHandle.standardError.write(Data("oats: \(error.localizedDescription)\n".utf8))
    exit(1)
}
