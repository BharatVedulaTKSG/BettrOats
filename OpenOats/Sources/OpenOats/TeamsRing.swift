import AppKit
import OatsCapture
import OatsCore
import ScreenCaptureKit

/// How much of each Teams participant tile's border is the speaking ring's blue, from a capture of the Teams call
/// window only. Needs the Screen Recording permission. The image is measured and dropped at once, never saved.
@MainActor
final class TeamsRing {
    private var target: (title: String, filter: SCContentFilter, width: CGFloat)?
    private var busy = false

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }
    static func requestAccess() { _ = CGRequestScreenCaptureAccess() }
    static var privacySettings: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")! }

    /// Ring share per tile name (0…1); empty without permission, or while the last capture is still running.
    func measure(window title: String, frame: CGRect, tiles: [TeamsRoster.Tile]) async -> [String: Double] {
        guard Self.allowed, !busy else { return [:] }
        busy = true
        defer { busy = false }
        do {
            if target?.title != title || target?.width != frame.width {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let window = content.windows.first(where: {
                    $0.owningApplication?.bundleIdentifier == "com.microsoft.teams2" && $0.title == title
                }) else { return [:] }
                target = (title, SCContentFilter(desktopIndependentWindow: window), frame.width)
            }
            guard let target else { return [:] }
            let config = SCStreamConfiguration()
            // 1 px per point: the ring is several points wide, and a quarter of the pixels to capture and scan.
            config.width = Int(frame.width)
            config.height = Int(frame.height)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: target.filter, configuration: config)
            guard let data = image.dataProvider?.data, let pixels = CFDataGetBytePtr(data) else { return [:] }
            let scale = CGFloat(image.width) / frame.width
            var out: [String: Double] = [:]
            for tile in tiles {
                let rect = CGRect(x: (tile.frame.minX - frame.minX) * scale, y: (tile.frame.minY - frame.minY) * scale,
                                  width: tile.frame.width * scale, height: tile.frame.height * scale)
                out[tile.name] = Self.blueBorder(pixels, bytesPerRow: image.bytesPerRow, width: image.width, height: image.height,
                                                 rect: rect, scale: scale)
            }
            return out
        } catch {
            target = nil
            return [:]
        }
    }

    /// Share of a band around the tile's edge (a few points outside to ~10 inside) that is blue/indigo.
    /// `scale` is pixels per point; the band is the same in points at any scale.
    static func blueBorder(_ px: UnsafePointer<UInt8>, bytesPerRow: Int, width: Int, height: Int, rect: CGRect,
                           scale: CGFloat = 2) -> Double {
        var hit = 0, total = 0
        let x0 = Int(rect.minX), y0 = Int(rect.minY), x1 = Int(rect.maxX), y1 = Int(rect.maxY)
        func check(_ x: Int, _ y: Int) {
            guard x >= 0, y >= 0, x < width, y < height else { return }
            let o = y * bytesPerRow + x * 4 // BGRA
            let b = Int(px[o]), g = Int(px[o + 1]), r = Int(px[o + 2])
            total += 1
            if b > 120 && b > g + 25 && b > r + 10 { hit += 1 }
        }
        let step = max(1, Int((1.5 * scale).rounded()))
        for band in Int((-3 * scale).rounded())...Int((11 * scale).rounded()) {
            for x in stride(from: x0, through: x1, by: step) { check(x, y0 + band); check(x, y1 - band) }
            for y in stride(from: y0, through: y1, by: step) { check(x0 + band, y); check(x1 - band, y) }
        }
        return total > 0 ? Double(hit) / Double(total) : 0
    }
}
