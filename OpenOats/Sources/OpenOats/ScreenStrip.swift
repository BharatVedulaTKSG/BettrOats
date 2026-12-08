import AppKit
import ImageIO
import OatsCore
import SwiftUI

/// The shared-screen snapshots of a Meeting, as a row of thumbnails with their times. A click plays the call from
/// that moment (or opens the picture when there's no audio); the one on screen at the playhead is marked.
struct ScreenStrip: View {
    let shots: [ScreenSnapshot]
    /// The playhead, to mark the snapshot showing then; nil without audio.
    let time: TimeInterval?
    let open: (ScreenSnapshot) -> Void

    private var current: ScreenSnapshot.ID? {
        guard let time else { return nil }
        return shots.last { $0.time <= time + 0.5 }?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Shared screen").font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink3)
                Text("\(shots.count)").font(Theme.meta).monospacedDigit().foregroundStyle(Theme.ink3)
            }
            ScrollView(.horizontal) {
                LazyHStack(spacing: Theme.s2) {
                    ForEach(shots) { shot in
                        Thumb(shot: shot, current: current == shot.id) { open(shot) }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shared screen, \(shots.count) snapshots")
        .accessibilityIdentifier("meeting.screens")
    }
}

private struct Thumb: View {
    let shot: ScreenSnapshot
    let current: Bool
    let open: () -> Void
    @State private var image: NSImage?
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.r2, style: .continuous).fill(Theme.ink.opacity(0.06))
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    }
                }
                .frame(width: 128, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous)
                    .strokeBorder(current ? Theme.accent : Theme.ink.opacity(hover ? 0.25 : 0.1), lineWidth: current ? 2 : 1))
                Text(AudioBar.clock(shot.time)).font(Theme.mono).foregroundStyle(current ? Theme.accent : Theme.ink2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Theme.fade, value: hover)
        .help("Play from \(AudioBar.clock(shot.time))")
        .contextMenu {
            Button("Open Picture") { NSWorkspace.shared.open(shot.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([shot.url]) }
        }
        .accessibilityLabel("Snapshot at \(AudioBar.clock(shot.time))")
        .accessibilityAddTraits(current ? .isSelected : [])
        .task(id: shot.url) { image = await Self.thumbnail(shot.url) }
    }

    /// A small decoded copy (256 px), so a long call's strip stays light.
    nonisolated static func thumbnail(_ url: URL) async -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
    }
}
