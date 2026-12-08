import AppKit
import OatsCore
import SwiftUI

/// At the foot of the sidebar while Meetings are in the Trash: what was deleted lately, each with Restore. Nothing
/// is ever deleted for good from here; emptying the Trash does that.
struct RecentlyDeletedNote: View {
    let store: MeetingStore
    /// Changes when the list changes, to read the log again.
    let version: Int
    let restored: () -> Void
    @State private var deleted: [TrashedMeeting] = []
    @State var open = false
    @State private var problem: String?

    var body: some View {
        if !deleted.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Theme.line.frame(height: 1).padding(.bottom, Theme.s2)
                Button { withAnimation(Theme.gentle) { open.toggle() } } label: {
                    HStack(spacing: Theme.s2) {
                        Image(systemName: "trash").foregroundStyle(Theme.ink3)
                        Text("Recently deleted").foregroundStyle(Theme.ink2)
                        Spacer()
                        Text("\(deleted.count)").monospacedDigit().foregroundStyle(Theme.ink3)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .font(Theme.meta)
                }
                .buttonStyle(QuietButtonStyle())
                .accessibilityLabel("Recently deleted, \(deleted.count)")
                if open {
                    ForEach(deleted) { meeting in
                        HStack(spacing: Theme.s2) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(meeting.title).font(Theme.meta.weight(.medium)).foregroundStyle(Theme.ink2).lineLimit(1)
                                Text("Deleted \(meeting.deletedAt.formatted(.relative(presentation: .named)))")
                                    .font(Theme.caption).foregroundStyle(Theme.ink3)
                            }
                            Spacer(minLength: Theme.s1)
                            Button("Restore") { restore(meeting) }
                                .buttonStyle(.plain).font(Theme.meta.weight(.medium)).foregroundStyle(Theme.accent)
                                .help("Put this Meeting back")
                        }
                        .padding(.horizontal, Theme.s2).padding(.vertical, Theme.s1)
                        .transition(Theme.rise)
                    }
                }
            }
            .padding(.horizontal, Theme.s3).padding(.bottom, Theme.s3)
            .alert(problem ?? "", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {}
            .onChange(of: version) { load() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("meetings.recentlyDeleted")
        } else {
            Color.clear.frame(height: 0).onAppear(perform: load).onChange(of: version) { load() }
        }
    }

    private func load() {
        let fresh = store.recentlyDeleted()
        if fresh != deleted { withAnimation(Theme.gentle) { deleted = fresh } }
    }

    private func restore(_ meeting: TrashedMeeting) {
        do { try store.restore(meeting) } catch { problem = error.localizedDescription }
        load()
        restored()
    }
}

/// The transcript header while choosing lines to remove: how many, Remove…, and Done.
struct LineSelectionBar: View {
    let count: Int
    let remove: () -> Void
    let done: () -> Void

    var body: some View {
        HStack(spacing: Theme.s3) {
            Text(count == 0 ? "Select lines to remove" : "\(count) selected").font(Theme.meta).foregroundStyle(Theme.ink2)
                .monospacedDigit()
            Spacer()
            Button("Remove\u{2026}", role: .destructive, action: remove)
                .buttonStyle(PillButtonStyle(tint: Theme.recording, filled: count > 0)).disabled(count == 0)
            Button("Done", action: done).buttonStyle(PillButtonStyle(tint: Theme.ink2, filled: false))
                .keyboardShortcut(.cancelAction)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transcript.selection")
    }
}

/// Asks before removing lines, with the choice to silence their audio too.
struct RemoveLinesSheet: View {
    let count: Int
    let hasAudio: Bool
    let remove: (_ silence: Bool) -> Void
    let cancel: () -> Void
    @State private var silence = true

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s4) {
            Text("Remove \(count) line\(count == 1 ? "" : "s")?").font(Theme.heading).foregroundStyle(Theme.ink)
            Text("They are taken out of the Meeting file and everything kept with it, so they don't come back in the notes.")
                .font(Theme.ui).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            if hasAudio {
                Toggle("Also silence them in the recording", isOn: $silence).font(Theme.ui)
                if !silence {
                    Text("Re-process would transcribe them again from the audio.").font(Theme.meta).foregroundStyle(Theme.ink3)
                        .transition(.opacity)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButtonStyle(tint: Theme.ink2, filled: false))
                Button("Remove") { remove(hasAudio && silence) }.keyboardShortcut(.defaultAction)
                    .buttonStyle(PillButtonStyle(tint: Theme.recording))
            }
        }
        .animation(Theme.gentle, value: silence)
        .padding(Theme.s5)
        .frame(width: 400)
    }
}
