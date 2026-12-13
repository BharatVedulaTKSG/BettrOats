import AVFoundation
import OatsCore
import SwiftUI

/// The call as you heard it: the Mic and System tracks mixed into one recording, with the transport the window
/// shows (play, seek, skip, speed). Times are seconds from the start of the recording, as in the transcript.
@MainActor final class MeetingPlayer: ObservableObject {
    @Published private(set) var ready = false
    @Published private(set) var playing = false
    @Published private(set) var time: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    /// The screen video's size when the Meeting has any (`ScreenVideo`); nil without.
    @Published private(set) var videoSize: CGSize?
    @Published var rate: Float = 1 { didSet { if playing { player.rate = rate } } }

    let player = AVPlayer()
    private var observer: Any?
    private var ended: NSObjectProtocol?

    static let rates: [Float] = [1, 1.25, 1.5, 2]

    /// Mixes the kept tracks (Mic and System, or the one track of an import) from time zero.
    func load(_ folder: MeetingFolder?) async {
        guard let folder else { return }
        let files = [Track.mic, .system, .mixed].compactMap { track in folder.trackFiles(track).first { $0.pathExtension != "pcm" } }
        guard !files.isEmpty else { return }
        let composition = AVMutableComposition()
        for file in files {
            let asset = AVURLAsset(url: file)
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let length = try? await asset.load(.duration),
                  let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            try? track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: .zero)
        }
        guard !composition.tracks.isEmpty else { return }
        // The screen video's stretches, each at the second of the recording it started at, on one video track. Gaps
        // (no call window then) show nothing.
        var size: CGSize?
        let segments = folder.videoSegments()
        if !segments.isEmpty, let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioEnd = composition.duration
            for segment in segments {
                let asset = AVURLAsset(url: segment.url)
                guard let source = try? await asset.loadTracks(withMediaType: .video).first,
                      let length = try? await asset.load(.duration), length.seconds > 0 else { continue }
                let at = CMTime(seconds: segment.start, preferredTimescale: 600)
                guard at < audioEnd else { continue }
                let fits = CMTimeMinimum(length, audioEnd - at)
                try? video.insertTimeRange(CMTimeRange(start: .zero, duration: fits), of: source, at: at)
                if size == nil, let natural = try? await source.load(.naturalSize) { size = natural }
            }
            if video.segments.isEmpty { composition.removeTrack(video) }
        }
        videoSize = size
        let item = AVPlayerItem(asset: composition)
        item.audioTimePitchAlgorithm = .timeDomain // speech stays natural at 1.5× and 2×
        player.replaceCurrentItem(with: item)
        duration = composition.duration.seconds.isFinite ? composition.duration.seconds : 0
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.time = time.seconds.isFinite ? time.seconds : 0 }
        }
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playing = false }
        }
        ready = duration > 0
    }

    func toggle() { playing ? pause() : play() }

    func play(from start: TimeInterval? = nil) {
        guard ready else { return }
        if let start { seek(to: start) } else if time >= duration - 0.25 { seek(to: 0) }
        player.playImmediately(atRate: rate)
        playing = true
    }

    func pause() {
        player.pause()
        playing = false
    }

    func seek(to seconds: TimeInterval) {
        let t = min(max(0, seconds), duration)
        time = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ seconds: TimeInterval) { seek(to: time + seconds) }

    func stop() {
        pause()
        if let observer { player.removeTimeObserver(observer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
        observer = nil
        ended = nil
        player.replaceCurrentItem(with: nil)
        videoSize = nil
    }

    /// The line being heard: the last one that started at or before now.
    func current(in turns: [TranscriptTurn]) -> Int? {
        guard ready, time > 0 || playing else { return nil }
        return turns.last { $0.seconds <= time + 0.05 }?.id
    }
}

/// The screen video, playing with the call (it's part of the same player): click to play or pause.
struct ScreenVideoView: View {
    @ObservedObject var player: MeetingPlayer
    let size: CGSize

    var body: some View {
        PlayerLayerView(player: player.player)
            .aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 420)
            .background(Color.black.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
            .contentShape(Rectangle())
            .onTapGesture { player.toggle() }
            .help(player.playing ? "Pause" : "Play the call")
            .accessibilityElement()
            .accessibilityLabel("Screen video")
            .accessibilityAddTraits(.startsMediaSession)
    }

    private struct PlayerLayerView: NSViewRepresentable {
        let player: AVPlayer
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.wantsLayer = true
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            view.layer = layer
            return view
        }
        func updateNSView(_ view: NSView, context: Context) { (view.layer as? AVPlayerLayer)?.player = player }
    }
}

/// The recording bar: play, skip 15 s, the scrubber (tinted by who speaks when), the time and the speed.
struct AudioBar: View {
    @ObservedObject var player: MeetingPlayer
    let turns: [TranscriptTurn]
    let tints: [String: Color]

    var body: some View {
        HStack(spacing: Theme.s2) {
            Button { player.toggle() } label: {
                Image(systemName: player.playing ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .font(Theme.uiStrong).foregroundStyle(Theme.onFill)
                    .frame(width: 30, height: 30).background(Circle().fill(Theme.accent))
            }
            .buttonStyle(PressScale())
            .help(player.playing ? "Pause" : "Play the call")
            .accessibilityLabel(player.playing ? "Pause" : "Play the call")
            Button { player.skip(-15) } label: { Image(systemName: "gobackward.15") }
                .buttonStyle(QuietButtonStyle(square: true)).help("Back 15 seconds").accessibilityLabel("Back 15 seconds")
            Button { player.skip(15) } label: { Image(systemName: "goforward.15") }
                .buttonStyle(QuietButtonStyle(square: true)).help("Forward 15 seconds").accessibilityLabel("Forward 15 seconds")
            Text(Self.clock(player.time)).font(Theme.mono).foregroundStyle(Theme.ink2).frame(minWidth: 40, alignment: .trailing)
            Scrubber(player: player, turns: turns, tints: tints)
            Text(Self.clock(player.duration)).font(Theme.mono).foregroundStyle(Theme.ink3).frame(minWidth: 40, alignment: .leading)
            Menu {
                Picker("Speed", selection: $player.rate) {
                    ForEach(MeetingPlayer.rates, id: \.self) { Text(Self.speed($0)).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(Self.speed(player.rate)).font(Theme.meta.weight(.medium)).monospacedDigit().foregroundStyle(Theme.ink2)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Playback speed").accessibilityLabel("Playback speed \(Self.speed(player.rate))")
        }
        .foregroundStyle(Theme.ink2)
        .padding(.leading, 6).padding(.trailing, Theme.s3).frame(height: 44)
        .glassTile(radius: 22)
        .opacity(player.ready ? 1 : 0.5)
        .disabled(!player.ready)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Call recording")
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func speed(_ r: Float) -> String { r == 1 ? "1×" : String(format: "%g×", r) }

    private struct PressScale: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.scaleEffect(configuration.isPressed && !Theme.reduceMotion ? 0.94 : 1)
                .animation(Theme.snappy, value: configuration.isPressed)
        }
    }
}

/// The timeline: who speaks when as tinted bands, the played part, and a knob that follows the pointer while dragged.
private struct Scrubber: View {
    @ObservedObject var player: MeetingPlayer
    let turns: [TranscriptTurn]
    let tints: [String: Color]
    @State private var dragging: TimeInterval?
    @State private var hover = false

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width, duration = max(player.duration, 1)
            let shown = dragging ?? player.time
            let x = CGFloat(shown / duration) * width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.1)).frame(height: 6)
                // Who speaks when: each line's stretch in its voice's colour.
                Canvas { context, size in
                    for (i, turn) in turns.enumerated() {
                        let end = i + 1 < turns.count ? turns[i + 1].seconds : min(duration, turn.seconds + 8)
                        let rect = CGRect(x: CGFloat(turn.seconds / duration) * size.width, y: 0,
                                          width: max(1, CGFloat((end - turn.seconds) / duration) * size.width), height: size.height)
                        context.fill(Path(rect), with: .color((turn.speaker.flatMap { tints[$0] } ?? Theme.ink3).opacity(0.45)))
                    }
                }
                .frame(height: 6).clipShape(Capsule())
                Capsule().fill(Theme.accent).frame(width: max(0, x), height: 2).offset(y: 0)
                Circle().fill(Theme.ink).frame(width: hover || dragging != nil ? 14 : 10, height: hover || dragging != nil ? 14 : 10)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .offset(x: x - (hover || dragging != nil ? 7 : 5))
                    .animation(Theme.snappy, value: hover || dragging != nil)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in dragging = min(max(0, Double(value.location.x / width)), 1) * duration }
                .onEnded { value in
                    player.seek(to: min(max(0, Double(value.location.x / width)), 1) * duration)
                    dragging = nil
                })
            .help(Self.tip(dragging ?? player.time))
        }
        .frame(minWidth: 120)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(AudioBar.clock(player.time))
        .accessibilityAdjustableAction { direction in
            player.skip(direction == .increment ? 15 : -15)
        }
    }

    private static func tip(_ t: TimeInterval) -> String { AudioBar.clock(t) }
}
