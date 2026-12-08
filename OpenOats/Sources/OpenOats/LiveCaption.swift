import AppKit
import OatsCore
import SwiftUI

/// The live lines as a roll-up caption, shared by the subtitles and the notch island (ADR 0007).
///
/// Calm by construction:
/// - Text is left-aligned in a column of fixed width, so a word never moves sideways once it is on screen; only the
///   words after one the recogniser rewrites can move.
/// - A line keeps its identity from partial to final, so committing it changes nothing.
/// - Words appended since the last update fade in where they land (0.25 s ease-out from 20%); a word the recogniser
///   rewrites in place just changes, so nothing already on screen blinks. Nothing scales or re-enters.
/// - The column moves only when a row fills or a new turn starts: everything rises together (0.45 s, critically
///   damped), the new row coming up from under a soft bottom edge, and the oldest row dissolves into a soft top
///   edge instead of stepping through blur levels.
/// - Each line (utterance) starts a row of its own; a small, tinted name in capitals opens each speaker's turn.
struct CaptionStack: View {
    var lines: [(line: LiveLine, id: String)]
    var look: CaptionLook
    /// Rows fully shown; the one before them fades out above.
    var rows: Int
    /// How much of the row above shows as it dissolves, in rows.
    var ghost: CGFloat = 0.85
    /// The height the text takes on screen (no more than the column), for the pointer box and the background.
    var onTextHeight: ((CGFloat) -> Void)?
    @State private var differ = CaptionDiffer()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Slows the caption's motion down, for the snapshots' frame-by-frame check.
    @MainActor static var slowMotion: Double = 1

    /// Words fading in: quick enough to keep up with speech (partials land every ~0.5 s), slow enough not to pop.
    static let fadeIn = 0.25
    /// Rows rising when one fills: critically damped, no overshoot.
    static let roll = 0.45

    var body: some View {
        let paragraphs = differ.paragraphs(for: lines)
        let column = look.column(rows: rows, ghost: ghost)
        let fade = (reduceMotion ? 0.18 : Self.fadeIn) * Self.slowMotion
        let roll: Animation? = reduceMotion ? nil : .smooth(duration: Self.roll * Self.slowMotion)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(paragraphs) { paragraph in
                text(paragraph)
                    // A new speaker gets a little more air than the next line of the same one.
                    .padding(.top, paragraph.id == paragraphs.first?.id ? 0
                             : paragraph.opensTurn ? look.paragraphSpacing : look.lineGap)
                    .lineSpacing(look.lineSpacing)
                    .contentTransition(.identity) // words change in place; the renderer fades the new ones
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .shadow(color: .black.opacity(look.shadow ? 0.75 : 0), radius: 2.5, y: 1)
                    .shadow(color: .black.opacity(look.shadow ? 0.22 : 0), radius: 8)
                    // A new turn rises in with the rows above it, from under the bottom edge, rather than
                    // appearing on top of a row that is still moving up.
                    .transition(.asymmetric(insertion: .move(edge: .bottom), removal: .identity))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .keyframeAnimator(initialValue: 1.0, trigger: differ.version) { content, progress in
            content.textRenderer(FreshWordsRenderer(progress: progress))
        } keyframes: { _ in
            MoveKeyframe(0.2)
            LinearKeyframe(1.0, duration: fade, timingCurve: .easeOut)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            onTextHeight?(min(height + look.foot, column))
        }
        .padding(.bottom, look.foot)
        .frame(maxWidth: .infinity, minHeight: column, maxHeight: column, alignment: .bottom)
        // Rows rise together only when one fills; a new partial that fits the row moves nothing.
        .animation(roll, value: paragraphs.map(\.text))
        .animation(roll, value: rows)
        // The fade at the top, and a soft edge under the newest row for rows rising into view. The mask reaches past
        // the column's sides and bottom so the text's shadow isn't cut off.
        .mask {
            let margin = look.shadowMargin, total = column + margin
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: .black, location: look.pitch * ghost / total),
                                   .init(color: .black, location: (column + margin * 0.35) / total),
                                   .init(color: .black.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.horizontal, -margin)
                .padding(.bottom, -margin)
        }
    }

    private func text(_ paragraph: CaptionParagraph) -> Text {
        var out = Text(verbatim: "")
        if look.speakers, paragraph.opensTurn {
            let cue = Text(verbatim: paragraph.speaker.uppercased())
                .font(.system(size: look.size * 0.6, weight: .semibold))
                .tracking(look.size * 0.05)
                .foregroundStyle(paragraph.track == .mic ? SubtitleColors.you : SubtitleColors.them)
            out = cue + Text(verbatim: "\u{2002}")
        }
        // Concatenated, not interpolated: `Text("\(a)\(b)")` misplaces the custom attribute marking the new words.
        for (index, segment) in paragraph.segments.enumerated() {
            if !segment.settled.isEmpty {
                out = out + Text(verbatim: (index == 0 ? "" : " ") + segment.settled)
            }
            if !segment.fresh.isEmpty {
                let lead = segment.settled.isEmpty && index == 0 ? "" : " "
                out = out + Text(verbatim: lead + segment.fresh).customAttribute(FreshWords())
            }
        }
        return out.font(look.font).foregroundStyle(look.color)
    }
}

/// Marks the words that just arrived.
struct FreshWords: TextAttribute {}

/// Draws the marked words at `progress` opacity; everything else as usual. No blur: a filter per run each frame
/// costs more and shimmers. `progress` comes frame by frame from the keyframe animator and is deliberately not
/// animatable: otherwise the rows' roll-up spring, running in the same transaction, would interpolate it.
struct FreshWordsRenderer: TextRenderer {
    var progress: Double

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                guard progress < 1, run[FreshWords.self] != nil else {
                    context.draw(run)
                    continue
                }
                var copy = context
                copy.opacity = progress
                copy.draw(run)
            }
        }
    }
}

/// Type and spacing of a caption, and the column height it needs for some rows.
struct CaptionLook {
    var font: Font
    var size: CGFloat
    var color: Color
    var speakers: Bool
    /// A shadow keeps text without a background readable over anything.
    var shadow: Bool
    /// One row of text, from the font's own metrics.
    var lineHeight: CGFloat

    var lineSpacing: CGFloat { (size * 0.16).rounded() }
    var pitch: CGFloat { lineHeight + lineSpacing }
    /// Between speakers, and between two lines of one speaker.
    var paragraphSpacing: CGFloat { (size * 0.45).rounded() }
    var lineGap: CGFloat { (size * 0.18).rounded() }
    /// How far the shadow reaches past the glyphs.
    var shadowMargin: CGFloat { shadow ? 12 : 2 }
    /// Room under the newest row for descenders and the shadow.
    var foot: CGFloat { (size * 0.3).rounded() }
    /// About 75 characters a row: past that the eye loses the next line.
    var measure: CGFloat { size * 38 }

    func column(rows: Int, ghost: CGFloat) -> CGFloat { (pitch * (CGFloat(max(1, rows)) + ghost) + foot).rounded(.up) }

    /// The subtitles: the font, size and colours from Settings.
    init(_ style: SubtitleStyle) {
        let size = CGFloat(style.fontSize)
        let weight: Font.Weight = switch style.weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
        self.font = style.fontFamily.map { Font.custom($0, size: size).weight(weight) } ?? .system(size: size, weight: weight)
        self.size = size
        self.color = Color(hex: style.textColor)
        self.speakers = style.showSpeaker
        self.shadow = style.backgroundOpacity < 0.3
        self.lineHeight = Self.lineHeight(family: style.fontFamily, size: size, bold: style.weight == .bold || style.weight == .semibold)
    }

    /// The notch island: system type, no larger than 17 pt, on black.
    static func notch(_ style: SubtitleStyle) -> CaptionLook {
        var look = CaptionLook(style)
        look.size = CGFloat(min(style.fontSize, 17))
        look.font = .system(size: look.size, weight: .medium)
        look.shadow = style.notchFade < 1 // over the glass part of the island
        look.lineHeight = lineHeight(family: nil, size: look.size, bold: false)
        return look
    }

    private static func lineHeight(family: String?, size: CGFloat, bold: Bool) -> CGFloat {
        let font = family.flatMap { NSFontManager.shared.font(withFamily: $0, traits: bold ? .boldFontMask : [], weight: 5, size: size) }
            ?? NSFont.systemFont(ofSize: size)
        return ceil(font.ascender - font.descender + font.leading)
    }
}
