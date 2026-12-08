import AppKit
import OatsCore
import SwiftUI

/// About BettrOats: who made it, what it is built on, and every release in plain words.
struct AboutView: View {
    static let windowID = "about"

    struct Credit: Identifiable {
        let role: String
        let name: String
        var link: URL?
        var id: String { role }
    }

    static let credits: [Credit] = [
        Credit(role: "Developer", name: "Bharat Vedula"),
        Credit(role: "Built on", name: "OpenOats, MIT licence", link: URL(string: "https://github.com/yazinsai/OpenOats")),
        Credit(role: "Speech", name: "Parakeet on this Mac, through FluidAudio", link: URL(string: "https://github.com/FluidInference/FluidAudio")),
        Credit(role: "Telugu and Hindi", name: "Indic-Transcribe-Flex, from Bodhan AI and AI4Bharat"),
        Credit(role: "Updates", name: "Sparkle", link: URL(string: "https://sparkle-project.org")),
    ]

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "Development"
        let build = info?["CFBundleVersion"] as? String
        return build.map { $0 == short ? "Version \(short)" : "Version \(short) (\($0))" } ?? "Version \(short)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.s6) {
                header
                section("Credits") { credits }
                section("What's changed") { changelog }
            }
            .padding(.horizontal, Theme.s6)
            .padding(.top, Theme.s7)
            .padding(.bottom, Theme.s6)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 520, idealHeight: 680)
        .background(Theme.canvas)
    }

    private var header: some View {
        VStack(spacing: Theme.s3) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
                .accessibilityHidden(true)
            Text("BettrOats").font(Theme.serifTitle).tracking(-0.3).foregroundStyle(Theme.ink)
            Text(Self.version).font(Theme.meta).monospacedDigit().foregroundStyle(Theme.ink3)
                .textSelection(.enabled)
            Text("Your calls, written down on this Mac. Nothing leaves it.")
                .font(Theme.reading).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
            Button {
                AppActions.openWhatsNew()
            } label: {
                Label("What's New", systemImage: "sparkles")
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .padding(.top, Theme.s2)
        }
        .frame(maxWidth: .infinity)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            Text(title.uppercased()).font(Theme.eyebrow).tracking(0.6).foregroundStyle(Theme.ink3)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private var credits: some View {
        VStack(spacing: 0) {
            ForEach(Array(Self.credits.enumerated()), id: \.element.id) { i, credit in
                if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, Theme.s4) }
                HStack(alignment: .firstTextBaseline, spacing: Theme.s3) {
                    Text(credit.role).font(Theme.ui).foregroundStyle(Theme.ink3)
                        .frame(width: 120, alignment: .leading)
                    if let link = credit.link {
                        Link(destination: link) {
                            HStack(spacing: 3) {
                                Text(credit.name).multilineTextAlignment(.leading)
                                Image(systemName: "arrow.up.right").font(Theme.caption).foregroundStyle(Theme.ink3)
                            }
                        }
                        .font(Theme.ui).foregroundStyle(Theme.ink)
                        .help(link.absoluteString)
                    } else {
                        Text(credit.name).font(i == 0 ? Theme.uiStrong : Theme.ui).foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.s4).padding(.vertical, 10)
                .accessibilityElement(children: .combine)
            }
        }
        .glassTile(radius: Theme.r3)
    }

    /// Releases as a timeline: a dot per release on one thread, newest at the top.
    private var changelog: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Release.all.enumerated()), id: \.element.id) { i, release in
                HStack(alignment: .top, spacing: Theme.s4) {
                    VStack(spacing: 0) {
                        Circle()
                            .fill(i == 0 ? Theme.accent : Theme.line)
                            .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 2))
                            .frame(width: 12, height: 12)
                            .padding(.top, 3)
                        if i < Release.all.count - 1 {
                            Rectangle().fill(Theme.line).frame(width: 2).frame(maxHeight: .infinity)
                        }
                    }
                    .frame(width: 12)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Theme.s2) {
                        HStack(spacing: Theme.s2) {
                            Text(release.displayDate).font(Theme.meta).foregroundStyle(Theme.ink3)
                            if i == 0 {
                                Text("Latest").font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Capsule().fill(Theme.accent.opacity(0.12)))
                            }
                        }
                        Text(release.title).font(Theme.heading).foregroundStyle(Theme.ink)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(release.items, id: \.self) { item in
                                HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
                                    Text("•").foregroundStyle(Theme.ink3).accessibilityHidden(true)
                                    Text(item).fixedSize(horizontal: false, vertical: true)
                                }
                                .font(Theme.ui).foregroundStyle(Theme.ink2)
                            }
                        }
                    }
                    .padding(.bottom, Theme.s5)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
