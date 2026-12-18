import AppKit
import OatsCapture
import OatsCore
import UniformTypeIdentifiers

/// Recording runs in-process; Processing runs through the shared `ProcessingQueue`, each Meeting in an
/// `oats process <id>` child at background priority, so CoreML memory never stays in the app.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    struct QueuedMeeting { var id: String, label: String }

    /// `OATS_MEETINGS_DIR` overrides the root (tests); the `oats` child inherits it.
    let store = ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"].map { MeetingStore(root: URL(fileURLWithPath: $0)) }
        ?? MeetingStore()
    let settings = SettingsStore(usageLedger: UsageLedger())
    @Published private(set) var recorder: Recorder?
    @Published private(set) var startedAt: Date?
    /// The recording is a Self-recording: your microphone only, not tied to a Call.
    @Published private(set) var selfRecording = false
    @Published private(set) var queue: [QueuedMeeting] = []
    @Published private(set) var processingID: String?
    /// Free bytes once the Recorder warns about disk space, until the recording ends.
    @Published private(set) var lowDiskSpace: Int64?
    /// The Meeting selected in the window (a notification click selects its Meeting).
    @Published var selection: MeetingEntry.ID?
    /// Onboarding's status line for the background `oats download` of the on-device model.
    @Published private(set) var modelDownload: String?
    /// Calls in progress, oldest first, without ignored apps.
    @Published private(set) var calls: [CallApp] = []
    /// The Call a recording was started for; the recording stops when that Call ends.
    private var recordingCall: CallApp?
    /// The recording's title from the Teams call window ("Weekly Status", "Call with Jane Doe"), re-read while it runs.
    @Published private(set) var recordingTitle: String?
    private var titleTimer: Timer?
    /// Muted in the Teams call: the Mic track records silence until unmuted.
    @Published private(set) var mutedInCall = false
    private var muteTimer: Timer?
    private let teamsMute = TeamsMute()
    /// Once a second during a Teams recording: who is in the call, muted, and their speaking ring (`teams-signals.jsonl`).
    private var signalTimer: Timer?
    private let teamsRing = TeamsRing()
    private var askedForScreenRecording = false
    private var teamsTitles: [String] = []
    private var askedForAccessibility = false
    private lazy var callWatcher: CallWatcher = CallWatcher { event in Task { @MainActor in AppModel.shared.handle(event) } }
    private lazy var processing: ProcessingQueue = ProcessingQueue(store: store) { folder in await AppModel.shared.runChild(folder) }
    private var child: Process?
    private var quitting = false
    /// A recording was stopped because the Mac went to sleep; on wake, Meeting detection starts over.
    private var stoppedForSleep = false

    var onboarded: Bool {
        get { settings.consentAcknowledged }
        set { settings.consentAcknowledged = newValue }
    }

    /// Migration, then recovery of Interrupted meetings, then the queue.
    func launch() {
        Migration.runIfNeeded(settings)
        for folder in store.list() {
            Processing.repairNoticeNames(folder, voiceBookURL: VoiceBook.defaultURL)
            Processing.repairTaggedNames(folder)
        }
        var book = VoiceBook.load()
        if book.tidy() { try? book.save() }
        for meeting in store.recoverInterruptedMeetings() {
            nameFromCalendar(meeting.folder)
            Notifier.post(meeting.message, "Its Meeting file will be marked as interrupted.", meeting: meeting.folder.id)
        }
        Task {
            await processing.resumePending()
            refreshQueue()
        }
        store.pruneStalePreps()
        CallStartPrompt.shared.watchCalendar()
        watchCalls()
        watchSleep()
    }

    /// Closing the lid (or any sleep) ends the recording, and the Meeting is processed like any other: the `oats`
    /// child starts now and carries on when the Mac wakes. Left running, the recording would pick up again on
    /// wake and keep capturing the room, hours later, into the same Meeting.
    private func watchSleep() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.systemWillSleep() }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.systemDidWake() }
        }
    }

    func systemWillSleep() {
        guard recorder != nil else { return }
        stop()
        stoppedForSleep = true
        Notifier.post("Recording stopped", "Your Mac went to sleep. The meeting will be processed as usual.")
    }

    /// The Call detector still holds the Call recorded before sleep, and asks once per Call, so a Call that is still
    /// on after wake would never prompt. Starting detection over makes it a new Call that asks again.
    func systemDidWake() {
        guard stoppedForSleep else { return }
        stoppedForSleep = false
        guard ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1" else { return }
        callWatcher.stop()
        CallPrompt.withdraw(calls)
        calls = []
        callWatcher.start()
    }

    /// Calls are always watched, so a recording stops when its Call ends; the setting only decides whether a Call
    /// prompts "Record this meeting?". Off in the UI smoke suite, whose fake capture has no Calls.
    func watchCalls() {
        if ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1" {
            callWatcher.start()
        } else {
            callWatcher.stop()
            calls = []
        }
        if !settings.load().askToRecordCalls { CallPrompt.withdraw(calls) }
    }

    /// Records a Call from its prompt or the menu, if it is still on.
    func record(_ call: CallApp) {
        guard calls.contains(call), recorder == nil else { return }
        start()
        if recorder != nil { recordingCall = call }
    }

    /// "Don't Ask for <app>": its Calls are left alone until Settings asks again.
    func ignore(_ call: CallApp) {
        if !SettingsModel.shared.settings.ignoredCallApps.contains(call.id) { SettingsModel.shared.settings.ignoredCallApps.append(call.id) }
        CallPrompt.withdraw([call])
        calls.removeAll { $0 == call }
    }

    private func handle(_ event: CallEvent) {
        switch event {
        case let .started(call):
            guard !settings.load().ignoredCallApps.contains(call.id), !calls.contains(call) else { return }
            calls.append(call)
            // Recording started before joining: the recording is of this Call, and ends with it. Not a Self-recording,
            // which belongs to no Call.
            if recorder != nil, recordingCall == nil, !selfRecording { recordingCall = call }
            // One prompt per Call, and none while recording: a Call that was recorded, or answered, isn't asked again.
            if recorder == nil, settings.load().askToRecordCalls { CallStartPrompt.shared.ask(call) }
        case let .ended(call):
            calls.removeAll { $0 == call }
            CallPrompt.withdraw([call])
            guard call == recordingCall, recorder != nil else { return }
            stop()
            Notifier.post("Recording stopped", "The \(call.name) call ended.")
        }
    }

    func toggleRecording() { recorder == nil ? start() : stop() }

    /// Starts or stops a Self-recording (the Self-recording shortcut). Stops any recording that's on.
    func toggleSelfRecording() { recorder == nil ? startSelfRecording() : stop() }

    /// Records your microphone alone, as a Self-recording: no system audio, no Call. Processed like any Meeting.
    func startSelfRecording() { start(selfRecording: true) }

    func start(selfRecording: Bool = false) {
        guard recorder == nil else { return }
        do {
            // `OATS_FAKE_CAPTURE=1` (UI smoke suite): a test tone instead of the mic and system audio.
            let source: any CaptureSource = ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] == "1" ? ToneSource()
                : LiveCapture(includeSystem: !selfRecording) { problem in Task { @MainActor in Notifier.post("Recording problem", "\(problem)") } }
            recorder = try Recorder.start(store: store, source: source, language: settings.load().meetingLanguage,
                                          selfRecording: selfRecording,
                                          onEvent: { event in Task { @MainActor in AppModel.shared.handle(event) } })
            startedAt = Date()
            self.selfRecording = selfRecording
            CallPrompt.withdraw(calls)
            startLive()
            startDraft()
            if let recorder, let startedAt { ScreenVideo.shared.start(recorder.folder, startedAt: startedAt) }
            // A Self-recording is no Call's: it doesn't stop with one, and reads nothing from Teams or the screen.
            guard !selfRecording else { return }
            // A Call already on: this recording is of it, so it stops when the Call ends (record(_:) may name another).
            recordingCall = calls.last
            startTitles()
            if let recorder, let startedAt { ShareSnapshots.shared.start(recorder.folder, startedAt: startedAt) }
        } catch {
            Notifier.post("Couldn't start recording", error.localizedDescription)
        }
    }

    func stop() {
        guard let recorder else { return }
        self.recorder = nil
        startedAt = nil
        lowDiskSpace = nil
        recordingCall = nil
        let wasSelfRecording = selfRecording
        selfRecording = false
        ScreenVideo.shared.stop()
        stopTitles()
        do { try recorder.stop() } catch { Notifier.post("The recording didn't close cleanly", error.localizedDescription) }
        LiveSession.shared.finish()
        // A Self-recording isn't the meeting on your calendar: no title or prep notes from it.
        if !wasSelfRecording {
            nameFromCalendar(recorder.folder)
            fillFromPrep(recorder.folder)
        }
        enqueue(recorder.folder)
    }

    /// With "Show a live transcript" on: the `oats live` child for the new recording, and its window (ADR 0007).
    /// Transcribes the recording in the background as it grows, so the Meeting file is ready seconds after Stop.
    private func startDraft() {
        guard let recorder, settings.load().transcription.type == .onDevice,
              ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1" else { return }
        let process = Self.oatsChild("draft", recorder.folder.id)
        try? process.run()
    }

    private func startLive(fromNow: Bool = false) {
        guard settings.load().liveTranscript, let recorder, let startedAt,
              ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1" else { return }
        let process = fromNow ? Self.oatsChild("live", recorder.folder.id, "--from-end") : Self.oatsChild("live", recorder.folder.id)
        process.qualityOfService = .utility
        LiveSession.shared.start(recorder.folder, startedAt: startedAt, child: process)
        if settings.load().liveDisplay == .window { AppActions.openLiveWindow() } // subtitles follow the session themselves
    }

    /// While recording a Teams Call, reads the Teams window titles every 5 s and titles the Meeting from them, so a
    /// person added mid-call updates it. Every new set of titles goes to `teams-titles.log` in the Meeting folder
    /// (on this Mac only) to tune `CallTitle`'s rules. Asks once for the Accessibility permission it needs.
    private func startTitles() {
        stopTitles()
        titleTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.readTeamsTitle() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppModel.shared.readTeamsTitle() }
        muteTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.followTeamsMute() }
        }
        signalTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.logTeamsSignals() }
        }
    }

    /// For naming speakers after the call (`SpeakerNaming`): who Teams shows, who is muted, and how much of each tile's
    /// border is the speaking ring (only with Screen Recording allowed and "Use the speaking ring" on).
    private func logTeamsSignals() {
        let s = settings.load()
        guard s.teamsSpeakerNames, let recorder, let startedAt, TeamsWindows.allowed,
              recordingCall?.id == "com.microsoft.teams2" || calls.contains(where: { $0.id == "com.microsoft.teams2" }),
              let roster = TeamsRoster.read() else { return }
        let t = Date().timeIntervalSince(startedAt)
        let folder = recorder.folder
        let me = roster.tiles.first { $0.isMe }?.name
        func write(_ rings: [String: Double]) {
            folder.appendTeamsSignal(TeamsSnapshot(t: t, people: roster.tiles.map {
                TeamsSnapshot.Person(name: $0.name, muted: $0.muted, ring: rings[$0.name])
            }, me: me))
        }
        guard s.teamsSpeakingRing else { return write([:]) }
        if !TeamsRing.allowed {
            if !askedForScreenRecording {
                askedForScreenRecording = true
                TeamsRing.requestAccess()
            }
            return write([:])
        }
        Task { @MainActor in
            write(await AppModel.shared.teamsRing.measure(window: roster.window, frame: roster.frame, tiles: roster.tiles))
        }
    }

    /// While recording a Teams Call with "Don't record me while muted" on, the Mic track follows Teams' mute button.
    private func followTeamsMute() {
        guard let recorder else { return }
        let teamsCall = recordingCall?.id == "com.microsoft.teams2" || calls.contains { $0.id == "com.microsoft.teams2" }
        let muted = settings.load().followTeamsMute && teamsCall && TeamsWindows.allowed ? teamsMute.read() ?? false : false
        guard muted != mutedInCall else { return }
        mutedInCall = muted
        recorder.setMicMuted(muted)
    }

    /// Unmutes you in the Teams call (the menu bar panel's mic button); the Mic track follows on the next read.
    func unmuteInTeams() {
        guard mutedInCall, teamsMute.press() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { AppModel.shared.followTeamsMute() }
    }

    private func stopTitles() {
        titleTimer?.invalidate()
        titleTimer = nil
        muteTimer?.invalidate()
        muteTimer = nil
        signalTimer?.invalidate()
        signalTimer = nil
        ShareSnapshots.shared.stop()
        mutedInCall = false
        teamsMute.reset()
        recordingTitle = nil
        teamsTitles = []
    }

    private func readTeamsTitle() {
        guard settings.load().titleFromTeams || settings.load().followTeamsMute || settings.load().teamsSpeakerNames, let recorder,
              recordingCall?.id == "com.microsoft.teams2" || calls.contains(where: { $0.id == "com.microsoft.teams2" }) else { return }
        guard TeamsWindows.allowed else {
            if !askedForAccessibility {
                askedForAccessibility = true
                TeamsWindows.requestAccess()
            }
            return
        }
        let titles = TeamsWindows.titles()
        guard titles != teamsTitles else { return }
        teamsTitles = titles
        let elapsed = Int(Date().timeIntervalSince(startedAt ?? Date()))
        let line = "[\(elapsed / 60):\(String(format: "%02d", elapsed % 60))] " + titles.map { "\"\($0)\"" }.joined(separator: "  ") + "\n"
        let log = recorder.folder.url.appendingPathComponent("teams-titles.log")
        if let handle = try? FileHandle(forWritingTo: log) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: log)
        }
        guard settings.load().titleFromTeams, let title = CallTitle.from(teamsWindowTitles: titles), title != recordingTitle else { return }
        recordingTitle = title
        _ = try? recorder.folder.updateStatus { $0.title = title }
    }

    /// The live transcript switch (menu bar or Settings) during a recording: off stops the preview at once (before a
    /// screen share, say), on starts it again from what is said next. Without a recording it only sets the next one.
    func liveTranscriptChanged(_ on: Bool) {
        guard recorder != nil else { return }
        if on { startLive(fromNow: true) } else { LiveSession.shared.pause() }
    }

    /// With "Name Meetings from your calendar" on, titles a just-recorded Meeting after the event it was part of,
    /// before Processing writes its Meeting file. Without a matching event the Notes title is used, as always.
    private func nameFromCalendar(_ folder: MeetingFolder) {
        guard settings.load().titleFromCalendar == true, let status = try? folder.readStatus(), status.title == nil,
              let end = status.endedAt, end > status.startedAt,
              let title = CalendarTitles.title(for: DateInterval(start: status.startedAt, end: end)) else { return }
        _ = try? folder.updateStatus { $0.title = title }
    }

    /// The calendar event a recording was started for from its prompt, so its prep notes are found by id.
    var recordingEventID: String?

    /// Prep notes written in Up next for this event become the Meeting's notes (and title, if it has none).
    private func fillFromPrep(_ folder: MeetingFolder) {
        _ = try? store.applyPrep(to: folder, eventID: recordingEventID)
        recordingEventID = nil
    }

    /// Queues a Meeting (after Stop, Retry, re-process, import).
    func enqueue(_ folder: MeetingFolder) {
        Task {
            try? await processing.enqueue(folder)
            refreshQueue()
        }
    }

    /// Clears the checkpoints and queues the Meeting again, with the current Settings backends.
    func reprocess(_ entry: MeetingEntry) throws {
        guard let folder = entry.folder, !entry.isBusy else { return }
        try Processing.prepareReprocess(folder)
        enqueue(folder)
    }

    /// One audio file becomes a Meeting with a single mixed track, labelled `Speaker`, in the saved language.
    func importAudio(_ urls: [URL]) throws {
        guard urls.count == 1, let url = urls.first,
              UTType(filenameExtension: url.pathExtension)?.conforms(to: .audiovisualContent) == true else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSLocalizedDescriptionKey: "Drop a single audio file to import it."])
        }
        let folder = try store.importAudio([url], language: settings.load().meetingLanguage)
        enqueue(folder)
        selection = folder.id
    }

    private func handle(_ event: RecorderEvent) {
        switch event {
        case let .lowDisk(free):
            lowDiskSpace = free
            Notifier.post("Low disk space", "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free. Recording stops below 200 MB.")
        case let .stopped(folder, reason):
            if recorder?.folder == folder {
                recorder = nil
                startedAt = nil
                lowDiskSpace = nil
                recordingCall = nil
                stopTitles()
            }
            Notifier.post("Recording stopped", reason)
            LiveSession.shared.finish()
            nameFromCalendar(folder)
            fillFromPrep(folder)
            enqueue(folder)
        }
    }

    private func refreshQueue() {
        queue = store.list().compactMap { folder in
            guard let status = try? folder.readStatus(), status.state == .processing else { return nil }
            return QueuedMeeting(id: folder.id, label: status.title ?? status.startedAt.formatted(date: .abbreviated, time: .shortened))
        }
    }

    /// The queue's runner: an `oats process` child with the API keys on stdin. Returns when it exits.
    private func runChild(_ folder: MeetingFolder) async {
        let process = Self.oatsChild("process", folder.id)
        let input = Pipe()
        process.standardInput = input
        processingID = folder.id
        refreshQueue()
        var launchError: Error?
        await withCheckedContinuation { (exited: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in exited.resume() }
            do { try process.run() } catch {
                launchError = error
                return exited.resume()
            }
            child = process
            // Fails only if the child already exited; its meeting.json then says why.
            try? input.fileHandleForWriting.write(contentsOf: passedSecrets())
            try? input.fileHandleForWriting.close()
        }
        child = nil
        processingID = nil
        guard !quitting else { return }
        if let launchError { fail(folder, "Couldn't start Processing: \(launchError.localizedDescription)") } else { finished(folder) }
        refreshQueue()
    }

    /// An `oats` child at background priority that exits with the app.
    private static func oatsChild(_ arguments: String...) -> Process {
        let process = Process()
        process.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("oats")
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["OATS_APP_CHILD": "1"]) { $1 }
        process.qualityOfService = .background
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    /// `oatsChild` with stdout kept, for a child that answers in JSON lines (`oats ask`).
    static func oatsChild(stdout: Pipe, _ arguments: String...) -> Process {
        let process = oatsChild()
        process.arguments = arguments
        process.standardOutput = stdout
        return process
    }

    /// Fetches the on-device model now, so the first Meeting doesn't wait for it.
    func downloadModel() {
        guard modelDownload == nil, settings.load().transcription.type == .onDevice else { return }
        let process = Self.oatsChild("download")
        process.terminationHandler = { process in
            let ok = process.terminationStatus == 0
            Task { @MainActor in
                AppModel.shared.modelDownload = ok ? "Transcription model ready." : "The transcription model will download with your first Meeting."
            }
        }
        modelDownload = "Downloading the transcription model…"
        do { try process.run() } catch { modelDownload = nil }
    }

    /// Progress of the Indian-language model's download (0…1), nil when none is running.
    @Published var indicDownload: Double?

    /// Fetches Indic-Transcribe-Flex (about 1.2 GB) in the background, reporting progress.
    func downloadIndicModel() {
        guard indicDownload == nil else { return }
        let process = Self.oatsChild("indic", "--download")
        let pipe = Pipe()
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let text = String(decoding: handle.availableData, as: UTF8.self)
            guard let percent = text.components(separatedBy: "…").last.flatMap({ Double($0.replacingOccurrences(of: "%", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)) }) else { return }
            Task { @MainActor in AppModel.shared.indicDownload = percent / 100 }
        }
        process.terminationHandler = { _ in
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                AppModel.shared.indicDownload = nil
                SettingsModel.shared.objectWillChange.send()
            }
        }
        indicDownload = 0
        do { try process.run() } catch { indicDownload = nil }
    }

    private func finished(_ folder: MeetingFolder) {
        let status = try? folder.readStatus()
        switch status?.state {
        case .done:
            let name = status?.meetingFile.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? ""
            Notifier.post("Meeting file ready", name, meeting: folder.id)
        case .needsAttention: Notifier.post("A Meeting needs attention", status?.lastError ?? "", meeting: folder.id)
        case .processing where !folder.isBusy: fail(folder, "Processing stopped unexpectedly.")
        default: break // deleted, or another OpenOats (the CLI) is processing it
        }
    }

    private func fail(_ folder: MeetingFolder, _ error: String) {
        _ = try? folder.updateStatus {
            $0.state = .needsAttention
            $0.lastError = error
        }
        Notifier.post("A Meeting needs attention", error, meeting: folder.id)
    }

    /// On quit; the Meeting stays `processing` and resumes on next launch.
    func stopProcessingChild() {
        quitting = true
        child?.terminate()
        LiveSession.shared.stop()
    }

    /// The API keys of the saved backends, for the child's stdin.
    func passedSecrets() -> Data {
        let s = settings.load()
        var keys: [String: String] = [:]
        keys[SettingsStore.keyAccount(for: s.transcription)] = settings.apiKey(for: s.transcription)
        keys[SettingsStore.keyAccount(for: s.notes)] = settings.apiKey(for: s.notes)
        return (try? JSONEncoder().encode(keys)) ?? Data("{}".utf8)
    }
}
