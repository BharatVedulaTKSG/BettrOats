import AppKit
import OatsCore
import SwiftUI

/// The window: the meeting list on the left, the rendered Meeting file on the right. Drop an audio file to import it.
struct MeetingsWindow: View {
    @ObservedObject var model: AppModel
    @State private var entries: [MeetingEntry] = []
    @State private var renaming: MeetingEntry.ID?
    @State private var deleting: MeetingEntry?
    @State private var problem: String?
    @State private var dropping = false
    /// Everyone in the Meetings (the header's people filter), and the one whose Meetings the list shows; nil shows all.
    @State private var people: [PeopleIndex.Person] = []
    @State private var person: String?
    /// The folder whose Meetings the list shows; nil shows all.
    @State private var folder: String?
    /// The sidebar's search across Meetings, and the line a result opened (the Meeting and the second).
    @State private var search = ""
    @State private var jump: (id: MeetingEntry.ID, time: TimeInterval, play: Bool)?
    /// The Meeting New Folder… is naming a folder for.
    @State private var filing: MeetingEntry?
    @State private var newFolder = ""
    @StateObject private var upNext = UpNextModel.shared
    /// The upcoming meeting whose prep notes the detail shows instead of a Meeting.
    @State private var preparing: CalendarEvent?
    @FocusState private var listFocused: Bool

    private var notesFolder: URL { model.settings.load().notesFolder }
    private var selected: MeetingEntry? { entries.first { $0.id == model.selection } }
    private var folders: [Folders.Folder] { Folders.all(entries.map(\.folders)) }
    /// The Meetings the list shows: all, or those with the chosen person and in the chosen folder.
    private var listed: [MeetingEntry] {
        var shown = entries
        if let person, let ids = people.first(where: { $0.name == person })?.meetings { shown = shown.filter { ids.contains($0.id) } }
        if let folder { shown = shown.filter { $0.folders.contains(folder) } }
        return shown
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 296)
            Theme.line.frame(width: 1)
            detail.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)
        }
        .background(Theme.sidebar)
        .ignoresSafeArea()
        .frame(minWidth: 680, minHeight: 440)
        .overlay { if dropping { DropTarget().transition(Theme.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98))) } }
        .dropDestination(for: URL.self) { urls, _ in importAudio(urls) } isTargeted: { targeted in
            withAnimation(Theme.snappy) { dropping = targeted }
        }
        .onAppear {
            refresh()
            upNext.start()
            listFocused = true
        }
        .onReceive(model.objectWillChange) { DispatchQueue.main.async { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: FeatureSnapshots.choosePerson)) { person = $0.object as? String }
        .onReceive(NotificationCenter.default.publisher(for: FeatureSnapshots.openPrep)) { preparing = $0.object as? CalendarEvent }
        .onReceive(NotificationCenter.default.publisher(for: FeatureSnapshots.chooseFolder)) { folder = $0.object as? String }
        .onReceive(NotificationCenter.default.publisher(for: FeatureSnapshots.searchFor)) { search = $0.object as? String ?? "" }
        .onReceive(NotificationCenter.default.publisher(for: AskWindow.cite)) { note in
            guard let citation = note.object as? Citation else { return }
            preparing = nil
            jump = citation.time.map { (citation.meetingID, $0, true) }
            withAnimation(Theme.snappy) { model.selection = citation.meetingID }
        }
        .background(HiddenShortcut(key: "k") { AskWindow.open(person.map(AskScope.person) ?? folder.map(AskScope.folder) ?? .all) })
        .onChange(of: [person, folder]) {
            // The newest Meeting that passes the filter, unless the selected one does.
            if let first = listed.first, !listed.contains(where: { $0.id == model.selection }) { model.selection = first.id }
        }
        .confirmationDialog("Move this Meeting to the Trash?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }) {
            Button("Move to Trash", role: .destructive) { if let entry = deleting { perform { try model.store.trash(entry) } } }
        } message: {
            Text("The Meeting file and its audio go to the Trash. Restore it from Recently Deleted until the Trash is emptied.")
        }
        .alert(problem ?? "", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {}
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: Theme.s2) {
                Text("Meetings").font(Theme.heading).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                if !entries.isEmpty { Text("\(listed.count)").font(Theme.meta).monospacedDigit().foregroundStyle(Theme.ink3) }
                PeopleFilter(people: people, selected: $person, folders: folders, folder: $folder)
            }
            .padding(.leading, Theme.s5).padding(.trailing, Theme.s4).padding(.top, 44).padding(.bottom, Theme.s3)
            if !entries.isEmpty {
                SidebarSearchField(text: $search).padding(.horizontal, Theme.s4).padding(.bottom, Theme.s3)
            }
            if person != nil || folder != nil {
                HStack(spacing: Theme.s2) {
                    if let person { PersonFilterChip(name: person) { withAnimation(Theme.snappy) { self.person = nil } } }
                    if let folder { FolderFilterChip(name: folder) { withAnimation(Theme.snappy) { self.folder = nil } } }
                }
                .padding(.horizontal, Theme.s5).padding(.bottom, Theme.s2)
                .transition(Theme.rise)
            }
            if !search.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchResults(query: search, entries: listed, selected: model.selection) { id, time in
                    preparing = nil
                    jump = time.map { (id, $0, false) }
                    withAnimation(Theme.snappy) { model.selection = id }
                }
            } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: .sectionHeaders) {
                        // In the list, not above it: arriving late, it would otherwise shrink the list and scroll it.
                        WeeklyHarvestSection(store: model.store, entries: entries, folder: folder).padding(.horizontal, Theme.s1).padding(.bottom, Theme.s2)
                        UpNextSection(model: upNext, selected: preparing?.id) { event in
                            withAnimation(Theme.snappy) { preparing = event }
                        }
                        ForEach(Self.days(listed), id: \.0) { day, rows, recent in
                            Section {
                                ForEach(rows) { row($0, recent: recent) }
                            } header: {
                                Text(day).font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink3)
                                    .padding(.horizontal, Theme.s3).padding(.top, Theme.s3).padding(.bottom, Theme.s1 + 2)
                                    .frame(maxWidth: .infinity, alignment: .leading).background(Theme.sidebar)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                    .padding(.horizontal, Theme.s3).padding(.bottom, Theme.s4)
                    .animation(Theme.gentle, value: listed)
                }
                .defaultScrollAnchor(.top, for: .sizeChanges)
                .onChange(of: model.selection) { _, id in
                    if !(id == nil) { preparing = nil }
                    proxy.scrollTo(id)
                }
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onMoveCommand { direction in
                let shown = listed
                guard let i = shown.firstIndex(where: { $0.id == model.selection }) else { return }
                let next = direction == .up ? i - 1 : direction == .down ? i + 1 : i
                if shown.indices.contains(next) { select(shown[next]) }
            }
            .onKeyPress(.return) { selected.map { beginRename($0) } != nil ? .handled : .ignored }
            .onDeleteCommand { if let entry = selected, !entry.isBusy { deleting = entry } }
            .overlay {
                if entries.isEmpty {
                    Text("Your Meetings will appear here.").font(Theme.meta).foregroundStyle(Theme.ink3).padding(Theme.s5)
                } else if listed.isEmpty {
                    Text("No Meetings here.").font(Theme.meta).foregroundStyle(Theme.ink3).padding(Theme.s5)
                }
            }
            }
            RecentlyDeletedNote(store: model.store, version: entries.count) { refresh() }
        }
        .alert("New Folder", isPresented: Binding { filing != nil } set: { if !$0 { filing = nil } }) {
            TextField("Name", text: $newFolder)
            Button("Add") {
                if let entry = filing, let meeting = entry.folder { perform { try model.store.setFolders(entry.folders + [newFolder], for: meeting) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meetings.list")
    }

    private func row(_ entry: MeetingEntry, recent: Bool) -> some View {
        MeetingRow(entry: entry, recent: recent, selected: preparing == nil && entry.id == model.selection, focused: listFocused)
            .id(entry.id)
            .onTapGesture { select(entry) }
            .contextMenu { actions(entry) }
            .accessibilityAction { select(entry) }
            .transition(Theme.rise)
    }

    private func select(_ entry: MeetingEntry) {
        listFocused = true
        preparing = nil
        if jump?.play == true { jump = nil } // a citation plays once
        if renaming != entry.id { renaming = nil }
        model.selection = entry.id // no animation: arrow keys run through the list
    }

    /// Rows grouped under Today, Yesterday, a weekday of the last week (`recent`: rows show only the time), or the month.
    static func days(_ entries: [MeetingEntry]) -> [(String, [MeetingEntry], Bool)] {
        let calendar = Calendar.current
        let weekAgo = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -6, to: .now)!)
        var groups: [(String, [MeetingEntry], Bool)] = []
        for entry in entries {
            let date = entry.date, recent = date >= weekAgo
            let day = calendar.isDateInToday(date) ? "Today" : calendar.isDateInYesterday(date) ? "Yesterday"
                : recent ? date.formatted(.dateTime.weekday(.wide)) : date.formatted(.dateTime.month(.wide).year())
            if groups.last?.0 == day { groups[groups.count - 1].1.append(entry) } else { groups.append((day, [entry], recent)) }
        }
        return groups
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let preparing {
            PrepDetail(event: preparing, store: model.store).id(preparing.id).transition(.opacity)
        } else if entries.isEmpty {
            EmptyMeetings(hotkey: Hotkey.saved?.label, start: model.recorder == nil ? { model.start() } : nil)
        } else if let entry = selected {
            MeetingDetail(
                entry: entry, recording: model.recorder?.folder.id == entry.id, renaming: renaming == entry.id,
                rename: { title in
                    guard renaming == entry.id else { return }
                    renaming = nil
                    if let title, title != entry.title { perform { try model.store.rename(entry, to: title) } }
                },
                retry: { retry(entry) }, stop: { model.stop() }, jump: jump?.id == entry.id ? jump?.time : nil,
                plays: jump?.id == entry.id && jump?.play == true
            ) { actions(entry) }
            .id("\(entry.id)|\(jump?.id == entry.id ? jump?.time ?? -1 : -1)")
            .transition(.opacity)
        } else {
            VStack(spacing: Theme.s5) {
                DotGrid()
                Text("Select a Meeting").font(Theme.ui).foregroundStyle(Theme.ink3)
            }
            .padding(Theme.s6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func actions(_ entry: MeetingEntry) -> some View {
        let file = entry.meetingFile
        let audio = entry.audioFiles
        let busy = entry.isBusy
        Button("Rename…") { beginRename(entry) }.disabled(busy)
        Button("Copy") { Self.copy(file) }.disabled(file == nil)
        Button("Open in Editor") { file.map { _ = NSWorkspace.shared.open($0) } }.disabled(file == nil)
        Button("Show in Finder") { file.map { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }.disabled(file == nil)
        Button("Show Audio in Finder") { NSWorkspace.shared.activateFileViewerSelecting(audio) }.disabled(audio.isEmpty)
        FolderMenu(entry: entry, all: folders, set: { names in
            if let meeting = entry.folder { perform { try model.store.setFolders(names, for: meeting) } }
        }, new: { newFolder = ""; filing = entry })
        Divider()
        ShareMenuItems(file: file)
        Divider()
        if case .needsAttention = entry.state { Button("Retry") { retry(entry) } }
        RegenerateNotesMenu(entry: entry) { id in perform { try model.regenerateNotes(entry, template: id) } }
        Button("Re-process") { perform { try model.reprocess(entry) } }.disabled(entry.folder == nil || audio.isEmpty || busy)
        Divider()
        Button("Move to Trash…", role: .destructive) { deleting = entry }.disabled(busy)
    }

    private func beginRename(_ entry: MeetingEntry) {
        guard !entry.isBusy else { return }
        model.selection = entry.id
        renaming = entry.id
    }

    private func refresh() {
        let fresh = model.store.entries(notesFolder: notesFolder)
        if fresh != entries {
            entries = fresh
            let index = PeopleIndex.build(fresh, voices: Array(VoiceBook.load().voices.keys))
            if index != people { people = index }
            if let person, !people.contains(where: { $0.name == person }) { self.person = nil }
            if let folder, !folders.contains(where: { $0.name == folder }) { self.folder = nil }
        }
        if model.selection == nil || selected == nil { model.selection = entries.first?.id }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { problem = error.localizedDescription }
        refresh()
    }

    private func retry(_ entry: MeetingEntry) {
        if let folder = entry.folder { model.enqueue(folder) }
        refresh()
    }

    @discardableResult static func copy(_ file: URL?) -> Bool {
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }

    private func importAudio(_ urls: [URL]) -> Bool {
        perform { try model.importAudio(urls) }
        return problem == nil
    }
}

struct MeetingRow: View {
    let entry: MeetingEntry
    let recent: Bool
    let selected: Bool
    let focused: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: Theme.s2) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).font(Theme.uiStrong).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.tail)
                HStack(spacing: Theme.s1 + 2) {
                    Text(entry.date.formatted(recent ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated).hour().minute())).fixedSize()
                    if let minutes = entry.minutes { Text("·").foregroundStyle(Theme.ink3).accessibilityHidden(true); Text("\(minutes) min").fixedSize() }
                    if entry.selfRecording { SelfRecordingTag(compact: true).fixedSize() }
                    Spacer(minLength: 0)
                    StateBadge(state: entry.state).fixedSize().layoutPriority(1)
                }
                .font(Theme.meta).foregroundStyle(Theme.ink2).lineLimit(1)
                if case .needsAttention(let reason) = entry.state {
                    Text(reason).font(Theme.meta).foregroundStyle(Theme.ink2).lineLimit(2).padding(.top, 1)
                }
            }
            if let tasks = entry.tasks, tasks.total > 0 { TasksPie(tasks: tasks, count: selected) }
        }
        .padding(.horizontal, Theme.s3).padding(.vertical, Theme.s2 + 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if selected {
                // Each row draws its own highlight. A highlight shared across rows
                // (matchedGeometryEffect) could be left on the old row when the window opens on a notification.
                RoundedRectangle(cornerRadius: Theme.r2, style: .continuous)
                    .fill(focused ? Theme.accent.opacity(0.14) : Theme.ink.opacity(0.07))
            } else if hover {
                RoundedRectangle(cornerRadius: Theme.r2, style: .continuous).fill(Theme.ink.opacity(0.04))
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(Theme.fade, value: hover)
        .animation(Theme.gentle, value: entry.state)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The tag on a Self-recording (your microphone only), in the sidebar row and the Meeting's header.
struct SelfRecordingTag: View {
    /// The sidebar's smaller version.
    var compact = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "mic.fill").imageScale(.small)
            Text("Self-recording")
        }
        .font(compact ? Theme.caption.weight(.medium) : Theme.meta)
        .foregroundStyle(Theme.ink2)
        .padding(.horizontal, compact ? 6 : Theme.s2).frame(height: compact ? 18 : 22)
        .background(Capsule().fill(Theme.ink.opacity(0.07)))
        .help("Self-recording: only your microphone was recorded")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Self-recording")
    }
}

/// The state beside a row's time: a glyph and a word, never colour alone. Nothing for a finished Meeting.
struct StateBadge: View {
    let state: MeetingEntry.State

    var body: some View {
        if let label = state.label {
            Label {
                Text(label)
            } icon: {
                if state == .recording { Circle().fill(state.color).frame(width: 6, height: 6) } else { Image(systemName: state.symbol) }
            }
            .labelStyle(Tight())
            .font(Theme.meta.weight(.medium)).foregroundStyle(state.color)
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
    }

    private struct Tight: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: Theme.s1) { configuration.icon.imageScale(.small); configuration.title }
        }
    }
}

extension MeetingEntry.State {
    var label: String? {
        switch self {
        case .recording: "Recording"
        case .processing: "Processing"
        case .needsAttention: "Needs attention"
        case .interrupted: "Interrupted"
        case .done: nil
        }
    }

    var symbol: String {
        switch self {
        case .processing: "circle.dotted.circle"
        case .needsAttention: "exclamationmark.triangle.fill"
        default: "bolt.horizontal.circle"
        }
    }

    var color: Color {
        switch self {
        case .recording: Theme.recording
        case .processing: Theme.accent
        case .needsAttention: Theme.attention
        case .interrupted: Theme.interrupted
        case .done: Theme.ink2
        }
    }
}

struct MeetingDetail<Actions: View>: View {
    enum Pane: String, CaseIterable { case notes = "Notes", transcript = "Transcript", ask = "Ask" }

    let entry: MeetingEntry
    let recording: Bool
    let renaming: Bool
    let rename: (String?) -> Void
    let retry: () -> Void
    let stop: () -> Void
    /// Opened from a search result: the second of the line to show and stand on.
    var jump: TimeInterval? = nil
    /// Play from `jump` (a citation in the Ask window) rather than only show it.
    var plays = false
    @ViewBuilder let actions: () -> Actions
    /// The Meeting file, read once per file and state change rather than on every render.
    @State private var file: LoadedMeeting?
    /// Bumped after renaming a speaker, to load the rewritten Meeting file.
    @State private var fileVersion = 0
    @State private var draft = ""
    @State private var copied = false
    @State private var searching = false
    @State private var query = ""
    @State private var showsSpeakers = false
    @State private var showsSpeakersFromToolbar = false
    /// Lines chosen for removal; nil when not choosing.
    @State private var chosenLines: Set<Int>?
    @State private var confirmingRemoval = false
    /// Shared-screen snapshots in the Meeting folder.
    @State private var shots: [ScreenSnapshot] = []
    /// In a narrow window the two panes take turns.
    @State private var pane = Pane.transcript
    /// The Ask pane beside the Transcript in a wide window, and the line a citation in it showed.
    @State private var showsAsk = false
    @State private var askJump: TimeInterval?
    @FocusState private var titleFocused: Bool
    /// Processing just finished for this Meeting: the grains gather into the mark by the Notes heading, once.
    @State private var harvesting = false
    @ObservedObject private var settings = SettingsModel.shared
    @StateObject private var player = MeetingPlayer()

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 900
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if showsCalendarTip { calendarTip.padding(.top, Theme.s4).transition(.opacity) }
                    banner.padding(.top, Theme.s5)
                    if file != nil, player.ready, let size = player.videoSize {
                        ScreenVideoView(player: player, size: size).padding(.top, Theme.s4).transition(.opacity)
                    }
                    if let file, player.ready {
                        AudioBar(player: player, turns: file.turns, tints: file.tints).padding(.top, Theme.s4).transition(Theme.rise)
                    }
                    if !shots.isEmpty {
                        ScreenStrip(shots: shots, time: player.ready ? player.time : nil) { shot in
                            if player.ready { player.play(from: shot.time) } else { NSWorkspace.shared.open(shot.url) }
                        }
                        .padding(.top, Theme.s4).transition(.opacity)
                    }
                    if file != nil, !wide {
                        Picker("Show", selection: $pane) { ForEach(Pane.allCases.filter { $0 != .ask || asks }, id: \.self) { Text($0.rawValue) } }
                            .pickerStyle(.segmented).labelsHidden().frame(width: asks ? 300 : 220).padding(.top, Theme.s4)
                    }
                }
                .padding(.horizontal, Theme.s6).padding(.top, 60).padding(.bottom, Theme.s4)
                if let file {
                    if wide {
                        HStack(alignment: .top, spacing: 0) {
                            notes(file).frame(width: min(440, max(300, geometry.size.width * (showsAsk && asks ? 0.3 : 0.4))))
                            Theme.line.frame(width: 1).padding(.vertical, Theme.s4)
                            transcript(file)
                            if showsAsk, asks { Theme.line.frame(width: 1).padding(.vertical, Theme.s4); ask(file).frame(width: min(380, max(280, geometry.size.width * 0.28))).transition(.opacity) }
                        }
                        .animation(Theme.snappy, value: showsAsk)
                    } else if pane == .notes {
                        notes(file)
                    } else if pane == .ask, asks {
                        ask(file)
                    } else {
                        transcript(file)
                    }
                } else {
                    placeholder.frame(maxWidth: .infinity).padding(.top, Theme.s7).transition(.opacity)
                    Spacer(minLength: 0)
                }
            }
        }
        .overlay(alignment: .topTrailing) { toolbar.padding(.top, Theme.s3).padding(.trailing, Theme.s4) }
        .overlay(alignment: .bottom) {
            if entry.state == .recording {
                RecordingPill(since: entry.date, stop: recording ? stop : nil).padding(.bottom, Theme.s5).transition(Theme.rise)
            }
        }
        .animation(Theme.gentle, value: entry.state)
        .onChange(of: entry.state) { old, new in
            if old == .processing, new == .done, !Motion.reduced, Harvest.played.insert(entry.id).inserted { harvesting = true }
        }
        .animation(Theme.gentle, value: file == nil)
        .animation(Theme.snappy, value: searching)
        .task(id: "\(entry.id)|\(entry.state == .done)") {
            guard entry.state == .done else { return }
            await player.load(entry.folder)
            if let seek = jump ?? Snapshots.seek { if plays { player.play(from: seek) } else { player.seek(to: seek) } }
        }
        .onDisappear { player.stop() }
        .onAppear {
            if let find = Snapshots.find { searching = true; query = find }
        }
        .onReceive(NotificationCenter.default.publisher(for: FeatureSnapshots.openAsk)) { _ in showsAsk = true }
        .animation(Theme.gentle, value: player.ready)
        .task(id: "\(entry.id)|\(entry.meetingFile?.path ?? "")|\(fileVersion)|\(entry.state == .done)") {
            file = entry.meetingFile.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(LoadedMeeting.init)
            shots = entry.folder?.screenSnapshots() ?? []
        }
        .onChange(of: renaming, initial: true) { _, on in
            guard on else { return }
            draft = entry.title
            DispatchQueue.main.async { titleFocused = true }
        }
    }

    // MARK: Panes

    private func notes(_ file: LoadedMeeting) -> some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            NotesPane(folder: entry.folder, notes: file.notes, editable: entry.state == .done && entry.folder != nil && !entry.isBusy) {
                NewNotesBar(folder: entry.folder, version: "\(entry.id)|\(file.notes)|\(entry.state == .done)") { fileVersion += 1 }
            }
                .id("\(entry.id)|\(file.notes)")
            if entry.state == .done || entry.state == .interrupted {
                AfterMeetingBar(file: entry.meetingFile, date: entry.date, duration: entry.duration,
                                tasks: MeetingText.actionItems(in: file.notes).count, meetingID: entry.folder?.id)
                    .padding(.leading, 5).padding(.top, Theme.s2)
            }
        }
        .padding(.leading, Theme.s6 - 5).padding(.trailing, Theme.s5).padding(.bottom, Theme.s4)
        .overlay(alignment: .topLeading) {
            // Centred just right of the NOTES heading.
            if harvesting { HarvestSweep { harvesting = false }.offset(x: 11, y: -21) }
        }
    }

    private func transcript(_ file: LoadedMeeting) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let chosen = chosenLines {
                    LineSelectionBar(count: chosen.count, remove: { confirmingRemoval = true }, done: { withAnimation(Theme.gentle) { chosenLines = nil } })
                        .transition(.opacity)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        eyebrow("Transcript")
                        Spacer()
                        Text("\(file.turns.count) lines").font(Theme.meta).monospacedDigit().foregroundStyle(Theme.ink3)
                        if canRemoveLines, !file.turns.isEmpty {
                            Button("Select") { withAnimation(Theme.gentle) { chosenLines = [] } }
                                .buttonStyle(.plain).font(Theme.meta.weight(.medium)).foregroundStyle(Theme.accent)
                                .help("Choose lines to remove from this Meeting")
                        }
                    }
                }
            }
            .frame(maxWidth: Theme.measure).padding(.horizontal, Theme.s6)
            .sheet(isPresented: $confirmingRemoval) {
                RemoveLinesSheet(count: chosenLines?.count ?? 0, hasAudio: !entry.audioFiles.isEmpty) { silence in
                    confirmingRemoval = false
                    removeChosenLines(file, silence: silence)
                } cancel: { confirmingRemoval = false }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    TranscriptPane(turns: file.turns, tints: file.tints, query: searching ? query : "", menu: speakerMenu,
                                   current: player.current(in: file.turns) ?? (askJump ?? jump).flatMap { jump in file.turns.last { $0.seconds <= jump }?.id },
                                   play: player.ready ? { turn in player.play(from: turn.seconds) } : nil,
                                   selection: chosenLines == nil ? nil : Binding { chosenLines ?? [] } set: { chosenLines = $0 },
                                   startSelecting: canRemoveLines ? { turn in withAnimation(Theme.gentle) { chosenLines = [turn.id] } } : nil)
                        .frame(maxWidth: Theme.measure, alignment: .leading)
                        .padding(.horizontal, Theme.s6).padding(.bottom, Theme.s8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .task(id: askJump ?? jump) {
                    guard let jump = askJump ?? jump, let turn = file.turns.last(where: { $0.seconds <= jump }) else { return }
                    pane = .transcript
                    try? await Task.sleep(for: .milliseconds(200))
                    proxy.scrollTo(turn.id, anchor: .center)
                }
                // While playing, the line being heard stays in view.
                .onChange(of: player.current(in: file.turns)) { _, id in
                    guard player.playing, let id, !searching else { return }
                    withAnimation(Theme.gentle) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.025)],
                                 startPoint: .top, endPoint: .bottom))
        }
    }

    /// Ask about this Meeting: not while it records or processes, nor without a Meeting folder.
    private var asks: Bool { !entry.isBusy && entry.folder != nil }

    @ViewBuilder private func ask(_ file: LoadedMeeting) -> some View {
        if let folder = entry.folder {
            AskPane(folder: folder, people: file.speakers) { citation in
                guard let time = citation.time else { return }
                pane = .transcript
                askJump = time
                if player.ready { player.play(from: time) }
            }
            .padding(.horizontal, Theme.s5).padding(.bottom, Theme.s4)
        }
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text).font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink3).accessibilityAddTraits(.isHeader)
    }

    private func matches(_ file: LoadedMeeting) -> Int {
        file.turns.filter { $0.text.localizedCaseInsensitiveContains(query) || ($0.speaker?.localizedCaseInsensitiveContains(query) ?? false) }.count
    }

    private func closeSearch() {
        searching = false
        query = ""
    }

    /// Names to offer for a speaker: the people Teams showed in this call, then voices you've named before.
    private var speakerMenu: MeetingFileView.SpeakerMenu? {
        guard let folder = entry.folder, !entry.isBusy, entry.state == .done else { return nil }
        // Only people: never a Teams notice or share tile, and without Teams' tags ("External", "Guest").
        var names: [String] = []
        for name in folder.teamsParticipants() + VoiceBook.load().voices.keys.sorted() where !TeamsSnapshot.isNotice(name) {
            let person = TeamsSnapshot.personName(name)
            if !person.isEmpty, !names.contains(person) { names.append(person) }
        }
        return MeetingFileView.SpeakerMenu(names: names) { old, new in
            do {
                try Processing.renameSpeaker(folder, from: old, to: new, voiceBookURL: VoiceBook.defaultURL)
                fileVersion += 1
                NameFlowBack.start(new, from: folder, store: AppModel.shared.store)
            } catch {
                Notifier.post("Couldn't rename \(old)", error.localizedDescription)
            }
        } relabel: { time, old, new in
            do {
                try Processing.relabelLines(folder, at: time, from: old, to: new)
                fileVersion += 1
            } catch {
                Notifier.post("Couldn't relabel \(old)", error.localizedDescription)
            }
        }
    }

    private var canRemoveLines: Bool { entry.state == .done && entry.folder != nil && !entry.isBusy }

    /// Takes the chosen lines out of the Meeting (and, with `silence`, out of its audio), then reloads it.
    private func removeChosenLines(_ file: LoadedMeeting, silence: Bool) {
        guard let folder = entry.folder, let chosen = chosenLines else { return }
        let lines = file.turns.filter { chosen.contains($0.id) }.map { TranscriptLine(time: $0.time, speaker: $0.speaker, text: $0.text) }
        player.stop()
        do {
            try Processing.removeLines(folder, lines, silenceAudio: silence)
        } catch {
            Notifier.post("Couldn't remove the lines", error.localizedDescription)
        }
        withAnimation(Theme.gentle) { chosenLines = nil }
        fileVersion += 1
        Task { await player.load(entry.folder) }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            if let folder = entry.folders.first { FolderBand(name: folder).frame(width: 240).padding(.bottom, Theme.s1) }
            Text(entry.date.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()))
                .font(Theme.meta).foregroundStyle(Theme.ink2)
            if renaming {
                TextField("Title", text: $draft)
                    .textFieldStyle(.plain).font(Theme.serifTitle).tracking(-0.3).foregroundStyle(Theme.ink)
                    .focused($titleFocused)
                    .onSubmit { rename(draft) }
                    .onExitCommand { rename(nil) }
                    .onChange(of: titleFocused) { _, focused in if !focused { rename(draft) } }
                    .overlay(alignment: .bottom) { Capsule().fill(Theme.accent).frame(height: 2).offset(y: 4) }
            } else {
                Text(entry.title).font(Theme.serifTitle).tracking(-0.3).foregroundStyle(Theme.ink).textSelection(.enabled)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 180)
                    .accessibilityAddTraits(.isHeader)
            }
            chips.padding(.top, 2)
        }
    }

    /// Today · 4 people · 32 min. The people chip opens Speakers.
    private var chips: some View {
        HStack(spacing: Theme.s2) {
            Text(Self.day(entry.date)).modifier(Chip())
            if let minutes = entry.minutes { Text("\(minutes) min").monospacedDigit().modifier(Chip()) }
            if entry.selfRecording { SelfRecordingTag() }
            if let file, !file.speakers.isEmpty {
                Button { showsSpeakers = true } label: {
                    HStack(spacing: Theme.s1) {
                        HStack(spacing: -5) {
                            ForEach(file.speakers.prefix(4), id: \.self) { speaker in
                                Circle().fill(file.tints[speaker] ?? Theme.ink3).frame(width: 9, height: 9)
                                    .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 1.5))
                            }
                        }
                        Text("\(file.speakers.count) \(file.speakers.count == 1 ? "person" : "people")")
                    }
                    .modifier(Chip(interactive: true))
                }
                .buttonStyle(.plain)
                .help("Name the speakers")
                .popover(isPresented: $showsSpeakers, arrowEdge: .bottom) {
                    SpeakersPanel(meeting: file, folder: entry.folder, menu: speakerMenu)
                }
            }
        }
    }

    private struct Chip: ViewModifier {
        var interactive = false
        @State private var hover = false

        func body(content: Content) -> some View {
            content.font(Theme.meta).foregroundStyle(Theme.ink2)
                .padding(.horizontal, Theme.s2).frame(height: 22)
                .background(Capsule().fill(Theme.ink.opacity(interactive && hover ? 0.1 : 0.06)))
                .contentShape(Capsule())
                .onHover { hover = $0 }
                .animation(Theme.fade, value: hover)
        }
    }

    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        return calendar.isDateInToday(date) ? "Today" : calendar.isDateInYesterday(date) ? "Yesterday"
            : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// Offered once, on a finished Meeting, until the user turns calendar titles on or says Not Now.
    private var showsCalendarTip: Bool {
        settings.settings.titleFromCalendar == nil && !settings.calendarDenied && entry.state == .done && entry.folder != nil && !renaming
    }

    private var calendarTip: some View {
        HStack(spacing: Theme.s3) {
            Label("Name Meetings after your calendar events?", systemImage: "calendar").foregroundStyle(Theme.ink2)
            Button("Turn On") { withAnimation(Theme.gentle) { settings.setCalendarTitles(true) } }
                .foregroundStyle(Theme.accent).fontWeight(.medium)
            Button("Not Now") { withAnimation(Theme.gentle) { settings.setCalendarTitles(false) } }
                .foregroundStyle(Theme.ink3)
        }
        .font(Theme.meta)
        .buttonStyle(.plain)
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting.calendarTip")
    }

    @ViewBuilder private var banner: some View {
        switch entry.state {
        case .needsAttention(let reason):
            Notice(tint: Theme.attention, symbol: "exclamationmark.triangle.fill", title: "Needs attention", detail: reason) {
                Button("Retry", action: retry).buttonStyle(PillButtonStyle(tint: Theme.attention))
            }
        case .interrupted:
            Notice(tint: Theme.interrupted, symbol: "bolt.horizontal.circle", title: "Interrupted",
                   detail: "The recording ended without Stop, so the end of this Meeting may be missing.") { EmptyView() }
        case .processing where file != nil:
            Notice(tint: Theme.accent, symbol: "circle.dotted.circle", title: "Processing",
                   detail: "This Meeting file is replaced when Processing finishes.") { EmptyView() }
        default: EmptyView()
        }
    }

    @ViewBuilder private var placeholder: some View {
        VStack(spacing: Theme.s3) {
            switch entry.state {
            case .recording:
                Circle().fill(Theme.recording).frame(width: 12, height: 12)
                    .background(Circle().fill(Theme.recording.opacity(0.15)).frame(width: 32, height: 32))
                    .padding(.bottom, Theme.s2)
                Text("Recording").font(Theme.display).foregroundStyle(Theme.ink)
                Text("The Meeting file appears here after you stop.").font(Theme.ui).foregroundStyle(Theme.ink2)
            case .processing:
                // Processing runs in an `oats` child that only writes meeting.json, so its steps are re-read each second.
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let status = try? entry.folder?.readStatus()
                    ProcessingSteps(done: status?.completedSteps ?? [], writesNotes: settings.settings.notes.type != .none,
                                    since: status?.stepStartedAt, now: timeline.date)
                }
            case .needsAttention:
                Text("No Meeting file yet. Retry picks up where Processing stopped.").font(Theme.ui).foregroundStyle(Theme.ink3)
            default:
                Text("The Meeting file isn't in your notes folder.").font(Theme.ui).foregroundStyle(Theme.ink3)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            if searching, let file {
                SearchField(query: $query, matches: matches(file)) { closeSearch() }
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            Button {
                if searching { closeSearch() } else {
                    if pane == .notes { pane = .transcript }
                    searching = true
                }
            } label: { Image(systemName: searching ? "xmark" : "magnifyingglass").contentTransition(.symbolEffect(.replace)) }
                .help(searching ? "Close (Esc)" : "Find in transcript (⌘F)").accessibilityLabel(searching ? "Close search" : "Find in transcript")
                .keyboardShortcut("f", modifiers: .command)
                .disabled(file == nil)
            if asks, file != nil {
                Button {
                    withAnimation(Theme.snappy) { showsAsk.toggle(); pane = showsAsk ? .ask : pane == .ask ? .transcript : pane }
                } label: { OatLeaves().fill(showsAsk || pane == .ask ? Theme.accent : Theme.ink2).frame(width: 14, height: 14) }
                    .help(showsAsk ? "Close Ask" : "Ask about this Meeting").accessibilityLabel(showsAsk ? "Close Ask" : "Ask about this Meeting")
                    .accessibilityIdentifier("meeting.ask")
            }
            Button { showsSpeakersFromToolbar.toggle() } label: { Image(systemName: "person.2") }
                .help("Name the speakers").accessibilityLabel("Speakers")
                .disabled(file?.speakers.isEmpty ?? true)
                .popover(isPresented: $showsSpeakersFromToolbar, arrowEdge: .bottom) {
                    if let file { SpeakersPanel(meeting: file, folder: entry.folder, menu: speakerMenu) }
                }
            Button {
                copyFile()
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
            }
            .help("Copy the Meeting file").accessibilityLabel(copied ? "Copied" : "Copy the Meeting file")
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(entry.meetingFile == nil)
            Button { entry.meetingFile.map { _ = NSWorkspace.shared.open($0) } } label: { Image(systemName: "square.and.pencil") }
                .help("Open in Editor").accessibilityLabel("Open in Editor")
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(entry.meetingFile == nil)
            Button { entry.meetingFile.map { NSWorkspace.shared.activateFileViewerSelecting([$0]) } } label: { Image(systemName: "folder") }
                .help("Show in Finder").accessibilityLabel("Show in Finder")
                .disabled(entry.meetingFile == nil)
            Menu { actions() } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(QuietButtonStyle(square: true)).menuIndicator(.hidden).fixedSize()
                .help("More actions").accessibilityLabel("More actions")
        }
        .buttonStyle(QuietButtonStyle(square: true))
        .foregroundStyle(Theme.ink2)
        .padding(.horizontal, 4).frame(height: 36)
        .glassTile(radius: 18)
    }

    private func copyFile() {
        guard MeetingsWindow.copy(entry.meetingFile) else { return }
        withAnimation(Theme.lively) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Theme.gentle) { copied = false }
        }
    }
}

/// A tinted banner above the Meeting file: Needs attention, Interrupted, Processing again.
struct Notice<Trailing: View>: View {
    let tint: Color
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: Theme.s3) {
            Image(systemName: symbol).font(Theme.ui).foregroundStyle(tint).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.uiStrong).foregroundStyle(tint)
                Text(detail).font(Theme.ui).foregroundStyle(Theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.s2)
            trailing()
        }
        .padding(Theme.s4)
        .card(tint, radius: Theme.r3)
        .padding(.bottom, Theme.s6)
        .accessibilityElement(children: .contain)
        .transition(Theme.rise)
    }
}

/// No Meetings yet: what to do first.
struct EmptyMeetings: View {
    let hotkey: String?
    let start: (() -> Void)?
    var pointer: CGPoint?

    var body: some View {
        VStack(spacing: Theme.s4) {
            DotGrid(pointer: pointer).padding(.bottom, Theme.s4)
            Text("No Meetings yet").font(Theme.display).foregroundStyle(Theme.ink)
            if let start {
                Button("Start Recording", action: start).buttonStyle(PillButtonStyle())
            }
            VStack(spacing: Theme.s1) {
                if let hotkey { Text("or press \(hotkey) anywhere") }
                Text("Drop an audio file here to import it.")
            }
            .font(Theme.meta).foregroundStyle(Theme.ink3)
        }
        .padding(Theme.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown while a file is dragged over the window.
struct DropTarget: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial)
            Theme.canvas.opacity(0.8)
            RoundedRectangle(cornerRadius: Theme.r3, style: .continuous)
                .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .background(RoundedRectangle(cornerRadius: Theme.r3, style: .continuous).fill(Theme.accent.opacity(0.04)))
                .padding(.horizontal, Theme.s4).padding(.bottom, Theme.s4).padding(.top, 36)
            VStack(spacing: Theme.s3) {
                Image(systemName: "arrow.down.to.line").font(.system(size: 28, weight: .medium)).foregroundStyle(Theme.accent)
                    .frame(width: 64, height: 64).background(Circle().fill(Theme.accent.opacity(0.12)))
                Text("Drop to import").font(Theme.display).foregroundStyle(Theme.ink)
                Text("One audio file becomes a new Meeting.").font(Theme.ui).foregroundStyle(Theme.ink2)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
