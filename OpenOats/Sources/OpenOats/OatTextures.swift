import AppKit
import OatsCore
import SwiftUI

extension OatTexture {
    /// The texture's shapes filling `size`, varied a little by the folder name's hash. Static: drawn once per layout.
    @MainActor func path(in size: CGSize, name: String) -> Path {
        let phase = Double(Self.hash(name) % 997) / 97
        let w = size.width, h = size.height
        var path = Path()
        switch self {
        case .grains:
            // A row of grains, alternately leaning.
            let grain = oatGrain(height: h * 0.9), step = max(4, h * 0.75)
            for (i, x) in stride(from: step / 2, to: w, by: step).enumerated() {
                let lean = (i.isMultiple(of: 2) ? 1 : -1) * (0.15 + 0.15 * sin(Double(i) + phase))
                path.addPath(grain.applying(CGAffineTransform(translationX: x, y: h * 0.95).rotated(by: lean)))
            }
        case .cells:
            // A dot grid whose dots swell and shrink along the band.
            let cell = max(3, h / 2)
            for row in 0..<max(1, Int(h / cell)) {
                for x in stride(from: cell / 2, to: w, by: cell) {
                    let r = cell * (0.12 + 0.3 * (0.5 + 0.5 * sin(Double(x) / 11 + Double(row) * 1.3 + phase)))
                    path.addEllipse(in: CGRect(x: x - r, y: (CGFloat(row) + 0.5) * cell - r, width: 2 * r, height: 2 * r))
                }
            }
        case .beam:
            // Thin vertical bars of varying width.
            for (i, x) in stride(from: 1, to: w, by: 4).enumerated() {
                let bar = 0.5 + 1.8 * (0.5 + 0.5 * sin(Double(i) * 1.37 + phase) * cos(Double(i) * 0.41))
                path.addRect(CGRect(x: x, y: 0, width: bar, height: h))
            }
        case .swell:
            // Rows of short dashes that thicken in a wave.
            let rows = max(1, Int(h / 4)), pitch = h / CGFloat(rows)
            for row in 0..<rows {
                for x in stride(from: CGFloat(row % 2) * 3, to: w, by: 7) {
                    let thick = 0.6 + 1.6 * (0.5 + 0.5 * sin(Double(x) / 16 - Double(row) * 0.9 + phase))
                    path.addRoundedRect(in: CGRect(x: x, y: (CGFloat(row) + 0.5) * pitch - thick / 2, width: 5, height: thick),
                                        cornerSize: CGSize(width: thick / 2, height: thick / 2))
                }
            }
        }
        return path
    }

    /// A small swatch for the folder in a menu (menus draw images, not views).
    @MainActor static func swatch(_ name: String, size: CGSize = CGSize(width: 16, height: 10)) -> NSImage {
        let path = OatTexture(folder: name).path(in: size, name: name).cgPath
        let color = NSColor(OatMark.sageBottom).cgColor
        let clip = CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
        return NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(clip)
            context.clip()
            context.setFillColor(color.copy(alpha: 0.12) ?? color)
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(color)
            context.addPath(path)
            context.fillPath()
            return true
        }
    }
}

/// A folder's texture as a thin band on the Meeting header.
struct FolderBand: View {
    let name: String

    var body: some View {
        Canvas { context, size in
            context.fill(OatTexture(folder: name).path(in: size, name: name), with: .color(Theme.accent.opacity(0.75)))
        }
        .frame(height: 10)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A folder's texture as a small rounded swatch: in the folder chip.
struct FolderSwatch: View {
    let name: String

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.accent.opacity(0.12)))
            context.fill(OatTexture(folder: name).path(in: size, name: name), with: .color(Theme.accent))
        }
        .frame(width: 16, height: 10)
        .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
        .accessibilityHidden(true)
    }
}
