import AppKit

/// The ram from Herdr's app icon as a menu bar template image: dark pixels
/// become solid, the cream tile and the eye become transparent, so macOS can
/// tint it for light and dark menu bars like any native icon.
enum MenuIcon {
    static let ram: NSImage? = make(pointHeight: 16)

    private static var labels: [String: NSImage] = [:]

    /// The whole menu bar label as one template image: the ram, then the count
    /// ("2", "1!", "✓1") if any. A SwiftUI Image plus Text becomes the status
    /// item's image and title, and the button keeps room for a title even when
    /// there's none, which left a gap after the ram.
    static func label(count: String) -> NSImage? {
        guard let ram else { return nil }
        if count.isEmpty { return ram }
        if let cached = labels[count] { return cached }
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        let text = NSAttributedString(string: count, attributes: [.font: font, .foregroundColor: NSColor.black])
        let textSize = text.size()
        let icon = ram.size
        let gap: CGFloat = 3
        let height = max(icon.height, ceil(textSize.height))
        let size = NSSize(width: ceil(icon.width + gap + textSize.width), height: height)
        let image = NSImage(size: size, flipped: false) { _ in
            ram.draw(in: NSRect(x: 0, y: (height - icon.height) / 2, width: icon.width, height: icon.height))
            text.draw(at: NSPoint(x: icon.width + gap, y: (height - textSize.height) / 2))
            return true
        }
        image.isTemplate = true
        labels[count] = image
        return image
    }

    /// Herdr's icon: the copy bundled by a local build, else the one in the
    /// installed Herdr.app (release downloads don't ship Herdr's logo).
    static var herdrIcon: NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.herdr.app") else { return nil }
        let icns = app.appendingPathComponent("Contents/Resources/Herdr.icns")
        return NSImage(contentsOf: icns) ?? NSWorkspace.shared.icon(forFile: app.path)
    }

    static func make(pointHeight: CGFloat) -> NSImage? {
        guard let source = herdrIcon else { return nil }
        let px = 256
        var rect = NSRect(x: 0, y: 0, width: px, height: px)
        guard let cg = source.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let ctx = CGContext(
                data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let data = ctx.data
        else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: px, height: px))

        let buf = data.bindMemory(to: UInt8.self, capacity: px * px * 4)
        var minX = px, minY = px, maxX = -1, maxY = -1
        for y in 0..<px {
            for x in 0..<px {
                let i = (y * px + x) * 4
                let a = Double(buf[i + 3]) / 255
                var alpha = 0.0
                if a > 0 {
                    // Unpremultiply, then map darkness to coverage.
                    let r = Double(buf[i]) / 255 / a, g = Double(buf[i + 1]) / 255 / a, b = Double(buf[i + 2]) / 255 / a
                    let lum = 0.299 * r + 0.587 * g + 0.114 * b
                    alpha = min(max((0.7 - lum) / 0.35, 0), 1) * a
                }
                let v = UInt8((alpha * 255).rounded())
                buf[i] = 0; buf[i + 1] = 0; buf[i + 2] = 0; buf[i + 3] = v
                if v > 25 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, let full = ctx.makeImage() else { return nil }
        // Bitmap rows run top-down in memory; CGImage cropping uses the same order.
        let crop = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        guard let cropped = full.cropping(to: crop) else { return nil }
        let size = NSSize(width: pointHeight * crop.width / crop.height, height: pointHeight)
        let image = NSImage(cgImage: cropped, size: size)
        image.isTemplate = true
        return image
    }
}
