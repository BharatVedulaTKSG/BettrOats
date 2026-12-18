import OatsCore
import SwiftUI

/// "Add to Folder ▸" in a Meeting's actions: a tick beside each folder it is in, and New Folder… at the end.
struct FolderMenu: View {
    let entry: MeetingEntry
    /// Every folder in use.
    let all: [Folders.Folder]
    let set: ([String]) -> Void
    let new: () -> Void

    var body: some View {
        Menu("Add to Folder") {
            ForEach(all) { folder in
                let inside = entry.folders.contains(folder.name)
                Toggle(folder.name, isOn: Binding { inside } set: { on in
                    set(on ? entry.folders + [folder.name] : entry.folders.filter { $0 != folder.name })
                })
            }
            if !all.isEmpty { Divider() }
            Button("New Folder…", action: new)
        }
        .disabled(entry.folder == nil || entry.isBusy)
    }
}

/// "Customers ✕" under the header while the list is filtered to one folder.
struct FolderFilterChip: View {
    let name: String
    let clear: () -> Void

    var body: some View {
        HStack(spacing: Theme.s1 + 2) {
            FolderSwatch(name: name)
            Text(name).font(Theme.meta.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
            Button(action: clear) { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3) }
                .buttonStyle(.plain)
                .help("Show all Meetings")
                .accessibilityLabel("Show all Meetings")
        }
        .padding(.leading, Theme.s2).padding(.trailing, Theme.s2).frame(height: 26)
        .background(Capsule().fill(Theme.accent.opacity(0.14)))
        .accessibilityElement(children: .contain)
    }
}
