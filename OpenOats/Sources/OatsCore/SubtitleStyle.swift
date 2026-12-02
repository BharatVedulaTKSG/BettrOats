import Foundation

/// How the live transcript is shown (ADR 0007): movie-style subtitles over everything, or a window.
public enum LiveDisplay: String, Codable, Sendable, CaseIterable {
    case subtitles, window
}

/// The look of the live subtitles, edited in Settings → Live. Colours are `#RRGGBB` hex.
public struct SubtitleStyle: Codable, Sendable, Equatable {
    public enum Position: String, Codable, Sendable, CaseIterable { case bottom, top }
    public enum Weight: String, Codable, Sendable, CaseIterable { case regular, medium, semibold, bold }

    /// A font family name; nil = SF Pro (the system font).
    public var fontFamily: String?
    public var fontSize: Double = 26
    public var weight: Weight = .semibold
    public var textColor = "#FFFFFF"
    public var backgroundColor = "#000000"
    /// 0 = no background, just text with a shadow.
    public var backgroundOpacity = 0.55
    public var position: Position = .bottom
    /// Lines on screen: the newest and the ones before it, which fade and blur as they move up.
    public var lines = 3
    public var blurOlderLines = true
    /// "You" / "Them" before each line.
    public var showSpeaker = true
    /// Share of the screen's width the subtitles may use.
    public var width = 0.62
    /// Seconds of silence after which the subtitles fade away.
    public var hideAfter = 8.0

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
    }

    /// Blur radius, opacity and scale of a line `age` lines older than the newest: Apple Music lyrics, roughly.
    public func look(age: Int) -> (blur: Double, opacity: Double, scale: Double) {
        guard age > 0 else { return (0, 1, 1) }
        let a = Double(age)
        return (blurOlderLines ? 1.6 * a : 0, max(0.15, 1 - 0.3 * a), max(0.8, 1 - 0.05 * a))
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
