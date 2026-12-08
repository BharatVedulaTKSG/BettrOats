import AppKit
import CoreImage
import SwiftUI

/// A release as a short tour: one feature per page, a picture of it over a blurred copy of itself, and a
/// row of capsules that fill as the tour plays. Opens by itself once per release; again from the app menu or About.
struct WhatsNewView: View {
    static let windowID = "whats-new"

    struct Page: Identifiable {
        enum Picture { case shot(String), symbols([(symbol: String, label: String)]) }
        let id: Int
        let eyebrow: String
        let title: String
        let text: String
        let picture: Picture
    }

    static let pages: [Page] = [
        Page(id: 0, eyebrow: "Meetings", title: "Your notes, beside the conversation",
             text: "Write on the left while the call reads back on the right. Notes save as you type, and they stay put when a Meeting is processed again.",
             picture: .shot("notes")),
        Page(id: 1, eyebrow: "Playback", title: "Hear any moment again",
             text: "Play the call from the bar under the title. Scrub anywhere, skip 15 seconds, or listen at up to 2×. The line being said lights up, and any line plays from its own time.",
             picture: .shot("playback")),
        Page(id: 2, eyebrow: "Speakers", title: "Put a name to every voice",
             text: "Not sure who Speaker 2 is? Hear a few seconds of them and type their name. From then on, BettrOats knows them by their voice.",
             picture: .shot("speakers")),
        Page(id: 3, eyebrow: "Settings", title: "Everyone you've met, in one place",
             text: "Settings → Speakers shows everyone BettrOats knows and what it keeps for each. Rename someone in every Meeting at once, merge two names for one person, or forget a voice.",
             picture: .shot("people")),
        Page(id: 4, eyebrow: "Search", title: "Find anything that was said",
             text: "Press ⌘F in a Meeting and type a word. Only the lines that say it stay on screen, with the word marked.",
             picture: .shot("find")),
        Page(id: 5, eyebrow: "And more", title: "Made for macOS 26",
             text: "Liquid Glass throughout. Telugu and Hindi come out in English letters. And live subtitles go much easier on your battery.",
             picture: .symbols([("sparkles", "Liquid Glass"), ("character.bubble", "Telugu and Hindi"), ("battery.75percent", "Lighter on battery")])),
    ]

    /// The release these pages tour. The tour opens by itself again only when this changes.
    static let release = "2026-12-07"

    /// Seconds each page shows while the tour plays by itself.
    static let dwell: TimeInterval = 7

    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var forward = true
    /// How far the current page's capsule has filled while playing by itself; 1 once the reader takes over.
    @State private var progress: Double = 0
    @State private var playing: Bool
    @State private var hovering = false

    /// `page`: where to open (pictures of each page); such a tour doesn't play by itself.
    init(page: Int? = nil) {
        _page = State(initialValue: page ?? 0)
        _playing = State(initialValue: page == nil && !NSWorkspace.shared.isVoiceOverEnabled)
    }

    private var current: Page { Self.pages[page] }
    private var last: Bool { page == Self.pages.count - 1 }

    var body: some View {
        ZStack {
            backdrop
            VStack(spacing: 0) {
                TourStepper(count: Self.pages.count, page: page, progress: playing ? progress : 1) { go(to: $0) }
                    .padding(.top, Theme.s5)
                Spacer(minLength: Theme.s4)
                ZStack { content.id(page).transition(slide) }
                    .frame(maxWidth: .infinity)
                Spacer(minLength: Theme.s4)
                controls
            }
            .padding(.horizontal, Theme.s6)
            .padding(.bottom, Theme.s5)
        }
        .frame(width: 900, height: 640)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .onHover { hovering = $0 }
        .task(id: page) { await play() }
        .onAppear { if Snapshots.folder == nil { WhatsNew.markSeen() } }
        .background { shortcuts }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What's New in BettrOats")
    }

    // MARK: Pieces

    /// The page's own picture, scaled to fill, blurred and dimmed: the room takes on the colour of what's shown.
    private var backdrop: some View {
        ZStack {
            Color.black
            Group {
                switch current.picture {
                case .shot(let name):
                    if let image = WhatsNew.backdrop(name) {
                        Image(nsImage: image).resizable().scaledToFill().scaleEffect(1.15)
                    }
                case .symbols:
                    LinearGradient(colors: [Theme.accent, Theme.them], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .blur(radius: 48, opaque: true)
                }
            }
            .id(page)
            .transition(.opacity)
            Color.black.opacity(0.42)
        }
        .clipped()
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private var content: some View {
        VStack(spacing: Theme.s5) {
            picture
            VStack(spacing: Theme.s2) {
                Text(current.eyebrow.uppercased()).font(Theme.eyebrow).tracking(1).foregroundStyle(.white.opacity(0.6))
                Text(current.title).font(Theme.serifTitle).tracking(-0.3).foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text(current.text).font(Theme.reading).lineSpacing(3).foregroundStyle(.white.opacity(0.82))
                    .multilineTextAlignment(.center).frame(maxWidth: 540).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var picture: some View {
        switch current.picture {
        case .shot(let name):
            if let image = WhatsNew.image(name) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: Theme.r3, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.r3, style: .continuous).strokeBorder(.white.opacity(0.18)))
                    .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
                    .frame(maxWidth: 680, maxHeight: 340)
                    .accessibilityLabel(current.title)
            }
        case .symbols(let items):
            GlassEffectContainer(spacing: Theme.s4) {
                HStack(spacing: Theme.s4) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        SymbolTile(symbol: item.symbol, label: item.label, delay: Double(i) * 0.08)
                    }
                }
            }
            .frame(height: 340)
        }
    }

    private var controls: some View {
        HStack {
            Button { go(to: page - 1) } label: { Text("Back").foregroundStyle(.white) }
                .buttonStyle(.glass).controlSize(.large)
                .opacity(page == 0 ? 0 : 1).disabled(page == 0)
            Spacer()
            Text("\(page + 1) of \(Self.pages.count)").font(Theme.meta).monospacedDigit().foregroundStyle(.white.opacity(0.55))
                .contentTransition(.numericText(value: Double(page)))
            Spacer()
            Button { last ? dismiss() : go(to: page + 1) } label: {
                Text(last ? "Get Started" : "Continue").foregroundStyle(Theme.onFill)
            }
                .buttonStyle(.glassProminent).tint(Theme.accent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: 680)
    }

    /// ← → move between pages, Esc closes; Return is Continue.
    private var shortcuts: some View {
        ZStack {
            Button("Previous") { go(to: page - 1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next") { go(to: page + 1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    // MARK: Motion

    /// Forward: the new page comes in from the right and the old one leaves to the left; back is the mirror.
    private var slide: AnyTransition {
        guard !Theme.reduceMotion else { return .opacity }
        let edge: CGFloat = forward ? 1 : -1
        return .asymmetric(
            insertion: .offset(x: 70 * edge).combined(with: .opacity).combined(with: .scale(scale: 0.97))
                .combined(with: .modifier(active: Blurred(radius: 10), identity: Blurred(radius: 0))),
            removal: .offset(x: -70 * edge).combined(with: .opacity).combined(with: .scale(scale: 0.97))
                .combined(with: .modifier(active: Blurred(radius: 10), identity: Blurred(radius: 0))))
    }

    private func go(to target: Int) {
        guard Self.pages.indices.contains(target), target != page else { return }
        playing = false // the reader has taken over; the tour stops playing by itself
        forward = target > page
        withAnimation(Theme.reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.86)) { page = target }
    }

    /// Fills the current capsule over `dwell` seconds, pausing while the pointer is over the window, then turns the page.
    private func play() async {
        progress = 0
        guard playing else { return }
        let tick: TimeInterval = 1.0 / 30
        while progress < 1 {
            try? await Task.sleep(for: .seconds(tick))
            guard !Task.isCancelled, playing else { return }
            if !hovering { progress = min(1, progress + tick / Self.dwell) }
        }
        guard !last else { return }
        forward = true
        withAnimation(Theme.reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.86)) { page += 1 }
    }
}

/// The row of capsules: past pages full, the current one filling, later ones empty. Each one opens its page.
private struct TourStepper: View {
    let count: Int
    let page: Int
    let progress: Double
    let go: (Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Button { go(i) } label: {
                    GeometryReader { geo in
                        let fill = i < page ? 1 : i == page ? progress : 0
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.22))
                            Capsule().fill(.white).frame(width: max(0, geo.size.width * fill))
                        }
                    }
                    .frame(width: i == page ? 56 : 28, height: 4)
                    .padding(.vertical, 8) // a taller target than it looks
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(WhatsNewView.pages[i].title)
                .accessibilityLabel("Page \(i + 1): \(WhatsNewView.pages[i].title)")
                .accessibilityAddTraits(i == page ? .isSelected : [])
            }
        }
        .animation(Theme.reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.8), value: page)
    }
}

/// One glass tile with a symbol that springs in a moment after the page arrives.
private struct SymbolTile: View {
    let symbol: String
    let label: String
    let delay: Double
    @State private var shown = false

    var body: some View {
        VStack(spacing: Theme.s3) {
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
                .symbolEffect(.bounce, value: shown)
                .frame(height: 56)
            Text(label).font(Theme.uiStrong).foregroundStyle(.white.opacity(0.9))
        }
        .frame(width: 180, height: 170)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .scaleEffect(shown || Theme.reduceMotion ? 1 : 0.92)
        .opacity(shown ? 1 : 0)
        .onAppear {
            withAnimation(Theme.reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.75).delay(delay)) { shown = true }
        }
    }
}

private struct Blurred: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}

/// Where the tour's pictures live, and whether this release's tour has been seen.
@MainActor
enum WhatsNew {
    private static let seenKey = "v2.whatsNewSeen"

    /// Shown once per release to someone who has finished the welcome tour; a new install skips it.
    static func showIfNew() {
        let defaults = AppModel.shared.settings.defaults
        let latest = WhatsNewView.release
        guard defaults.string(forKey: seenKey) != latest else { return }
        guard AppModel.shared.onboarded else { markSeen(); return }
        AppActions.openWhatsNew()
    }

    static func markSeen() {
        AppModel.shared.settings.defaults.set(WhatsNewView.release, forKey: seenKey)
    }

    /// The pictures ship in the app target's resource bundle. Found by hand rather than through `Bundle.module`, which
    /// looks beside the .app instead of in its Resources and stops the app when the bundle isn't there.
    private static let bundle: Bundle? = {
        let name = "OpenOats_OpenOats.bundle"
        let places = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent()]
        return places.lazy.compactMap { $0?.appendingPathComponent(name) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
            .flatMap(Bundle.init(url:))
    }()

    private static var cache: [String: NSImage] = [:]
    private static var blurred: [String: NSImage] = [:]

    /// The picture shrunk, blurred and made richer once, so the page behind it costs nothing to draw or animate.
    static func backdrop(_ name: String) -> NSImage? {
        if let image = blurred[name] { return image }
        guard let source = image(name), let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let small = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        let soft = small.clampedToExtent()
            .applyingGaussianBlur(sigma: 14)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.4])
            .cropped(to: small.extent)
        guard let out = CIContext().createCGImage(soft, from: small.extent) else { return nil }
        let image = NSImage(cgImage: out, size: NSSize(width: out.width, height: out.height))
        blurred[name] = image
        return image
    }

    static func image(_ name: String) -> NSImage? {
        if let image = cache[name] { return image }
        guard let url = bundle?.url(forResource: name, withExtension: "jpg", subdirectory: "WhatsNew"),
              let image = NSImage(contentsOf: url) else { return nil }
        cache[name] = image
        return image
    }
}
