import Foundation

/// How the live transcript is shown (ADR 0007): movie-style subtitles over everything, an island that grows out of
/// the notch, or a window.
public enum LiveDisplay: String, Codable, Sendable, CaseIterable {
    case subtitles, notch, window
}

/// The notch island's background: solid black (one with the notch), or black melting into frosted glass.
public enum NotchBackground: String, Codable, Sendable, CaseIterable {
    case black, glass
}

/// The look of the live subtitles, edited in Settings → Live. Colours are `#RRGGBB` hex.
public struct SubtitleStyle: Codable, Sendable, Equatable {
    public enum Position: String, Codable, Sendable, CaseIterable { case bottom, top }
    public enum Weight: String, Codable, Sendable, CaseIterable { case regular, medium, semibold, bold }

    /// A font family name; nil = SF Pro (the system font).
    public var fontFamily: String?
    public var fontSize: Double = 18
    public var weight: Weight = .regular
    public var textColor = "#FFFFFF"
    public var backgroundColor = "#000000"
    /// 0 = no background, just text with a shadow. A soft backing by default: white text over a white slide is
    /// hard work to read.
    public var backgroundOpacity = 0.5
    public var position: Position = .bottom
    /// Rows of text on screen (1–4); the row before them dissolves into the top edge as the caption rolls up.
    public var lines = 2
    /// No longer used: older rows fade at the top edge instead of blurring line by line. Kept so saved settings
    /// round-trip.
    public var blurOlderLines = true
    /// "You" / "Them" before each line.
    public var showSpeaker = true
    /// Share of the screen's width the subtitles may use.
    public var width = 0.70
    /// Seconds of silence after which the subtitles fade away.
    public var hideAfter = 8.0
    /// Background of the notch island.
    public var notchBackground: NotchBackground = .black
    /// The notch island is Liquid Glass under black that comes down from the notch: how far down the black fades
    /// to clear, as a share of the island below the notch (0 = glass right under the notch, 1 = black all the way).
    public var notchFade = 0.55

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SubtitleStyle()
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily)
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        weight = try c.decodeIfPresent(Weight.self, forKey: .weight) ?? d.weight
        textColor = try c.decodeIfPresent(String.self, forKey: .textColor) ?? d.textColor
        backgroundColor = try c.decodeIfPresent(String.self, forKey: .backgroundColor) ?? d.backgroundColor
        backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? d.backgroundOpacity
        position = try c.decodeIfPresent(Position.self, forKey: .position) ?? d.position
        lines = try c.decodeIfPresent(Int.self, forKey: .lines) ?? d.lines
        blurOlderLines = try c.decodeIfPresent(Bool.self, forKey: .blurOlderLines) ?? d.blurOlderLines
        showSpeaker = try c.decodeIfPresent(Bool.self, forKey: .showSpeaker) ?? d.showSpeaker
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? d.width
        hideAfter = try c.decodeIfPresent(Double.self, forKey: .hideAfter) ?? d.hideAfter
        notchBackground = try c.decodeIfPresent(NotchBackground.self, forKey: .notchBackground) ?? d.notchBackground
        notchFade = try c.decodeIfPresent(Double.self, forKey: .notchFade) ?? d.notchFade
    }

    /// `#RRGGBB` → components 0…1; nil when it doesn't parse.
    public static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        let digits = hex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return (Double(value >> 16 & 0xFF) / 255, Double(value >> 8 & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    public static func hex(r: Double, g: Double, b: Double) -> String {
        func byte(_ v: Double) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
