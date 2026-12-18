import Foundation
import OatsCore

/// `oats notes <meeting id or folder> [--template <id>]`: writes the Notes again with the saved Notes backend (and the
/// template, kept as the Meeting's) and prints the Meeting file. Notes the user edited stay; the new ones wait beside them.
func notesCommand(_ meeting: String, template: String?) async throws -> String {
    let folder = meetingStore.folder(id: meeting) ?? MeetingFolder(url: URL(fileURLWithPath: meeting))
    guard settings.load().notes.type != .none else { throw CLIError("No Notes backend is set. Choose one in Settings > AI.") }
    if let template, NoteTemplate.find(template) == nil {
        throw CLIError("No template \(template). One of: \(NoteTemplate.all().map(\.id).joined(separator: ", ")).")
    }
    try Processing.prepareRegenerate(folder, template: template)
    let status = try await Processing.run(folder, options: settings.processingOptions())
    if let error = status.lastError { throw CLIError(error) }
    return try String(contentsOfFile: status.meetingFile ?? "", encoding: .utf8)
}

/// For `generate_notes` in `oats mcp`: `oats notes <id>` in the background, its output kept off the MCP channel.
func startNotesChild(_ folder: MeetingFolder, template: String?) throws {
    guard settings.load().notes.type != .none else { throw CLIError("No Notes backend is set. The user can choose one in BettrOats Settings › Notes.") }
    let child = Process()
    child.executableURL = Bundle.main.executableURL
    child.arguments = ["notes", folder.id] + (template.map { ["--template", $0] } ?? [])
    child.standardInput = FileHandle.nullDevice
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    try child.run()
}

struct CLIError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
