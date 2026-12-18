import AppKit
import OatsCore
import SwiftUI

extension AppModel {
    /// Writes the Notes again with `template` (kept as the Meeting's) in the Processing queue's `oats` child.
    func regenerateNotes(_ entry: MeetingEntry, template: String) throws {
        guard let folder = entry.folder, !entry.isBusy else { return }
        try Processing.prepareRegenerate(folder, template: template)
        enqueue(folder)
    }
}

/// "Regenerate Notes ▸" in a Meeting's actions: one row per template, a tick beside the Meeting's own.
/// Hidden while no Notes backend is set.
struct RegenerateNotesMenu: View {
    let entry: MeetingEntry
    let regenerate: (String) -> Void

    var body: some View {
        if AppModel.shared.settings.load().notes.type != .none {
            Menu("Regenerate Notes") { RegenerateNotesItems(current: (try? entry.folder?.readStatus())?.template, regenerate: regenerate) }
                .disabled(entry.folder == nil || entry.state != .done)
        }
    }
}

struct RegenerateNotesItems: View {
    let current: String?
    let regenerate: (String) -> Void

    var body: some View {
        ForEach(NoteTemplate.all()) { template in
            Toggle(template.name, isOn: Binding { template.id == current } set: { _ in regenerate(template.id) })
        }
    }
}

/// "New notes are ready · Use them / Keep mine": regenerated Notes waiting beside the ones you edited.
struct NewNotesBar: View {
    let folder: MeetingFolder?
    /// Changes with the Meeting and its Notes, to look again.
    let version: String
    let changed: () -> Void
    @State private var ready = false

    var body: some View {
        // A VStack, not a Group: modifiers on an empty Group reach no view, so its `.task` would never run.
        VStack(alignment: .leading, spacing: 0) {
            if ready, let folder {
                NewNotesRow {
                    act { try Processing.useNewNotes(folder) }
                } keep: {
                    act { try Processing.keepEditedNotes(folder) }
                }
                .padding(.top, Theme.s2)
                .transition(.opacity)
            }
        }
        .task(id: version) { ready = folder.map(Processing.hasNewNotes) ?? false }
    }

    private func act(_ action: () throws -> Void) {
        do { try action() } catch { Notifier.post("Couldn't change the notes", error.localizedDescription) }
        withAnimation(Theme.gentle) { ready = false }
        changed()
    }
}

struct NewNotesRow: View {
    let use: () -> Void
    let keep: () -> Void

    var body: some View {
        HStack(spacing: Theme.s3) {
            Label {
                Text("New notes are ready")
            } icon: {
                OatLeaves().fill(Theme.accent).frame(width: 12, height: 12).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.ink2)
            Button("Use Them", action: use).foregroundStyle(Theme.accent).fontWeight(.medium)
                .help("Replace your edited notes with the new ones")
            Button("Keep Mine", action: keep).foregroundStyle(Theme.ink3)
        }
        .font(Theme.meta)
        .buttonStyle(.plain)
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .contain)
    }
}

/// Settings › Notes › Templates: the default template, Duplicate for a built-in, Show in Finder for your own.
struct TemplatesSection: View {
    @ObservedObject var model: SettingsModel
    @State private var templates = NoteTemplate.all()

    var body: some View {
        Section {
            Picker("Default", selection: $model.settings.defaultTemplate) {
                Text("The prompt above").tag(String?.none)
                ForEach(templates) { Text($0.name).tag(Optional($0.id)) }
            }
            ForEach(templates) { template in
                LabeledContent(template.name) {
                    if template.builtIn {
                        Button("Duplicate") { duplicate(template) }
                    } else {
                        Button("Show in Finder") { reveal(NoteTemplate.folderURL.appendingPathComponent("\(template.id).md")) }
                    }
                }
            }
        } header: { Text("Templates") } footer: {
            Text("Your templates are Markdown files: `name` and `sections` at the top, the prompt below.")
                .foregroundStyle(.secondary)
        }
        .onAppear { templates = NoteTemplate.all() }
    }

    private func duplicate(_ template: NoteTemplate) {
        guard let url = try? template.duplicate() else { return }
        templates = NoteTemplate.all()
        reveal(url)
    }

    private func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}

/// Settings › Notes › Recipes: what "/" in an Ask field runs. Duplicate for a built-in, Show in Finder for your own.
struct RecipesSection: View {
    @State private var recipes = Recipe.all()

    var body: some View {
        Section {
            ForEach(recipes) { recipe in
                LabeledContent(recipe.name) {
                    if recipe.builtIn {
                        Button("Duplicate") { duplicate(recipe) }
                    } else {
                        Button("Show in Finder") { reveal(Recipe.folderURL.appendingPathComponent("\(recipe.id).md")) }
                    }
                }
            }
        } header: { Text("Recipes") } footer: {
            Text("Type / in Ask to run one. Your recipes are Markdown files: `name` and `output` (chat, clipboard or email) at the top, the prompt below.")
                .foregroundStyle(.secondary)
        }
        .onAppear { recipes = Recipe.all() }
    }

    private func duplicate(_ recipe: Recipe) {
        guard let url = try? recipe.duplicate() else { return }
        recipes = Recipe.all()
        reveal(url)
    }

    private func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}
