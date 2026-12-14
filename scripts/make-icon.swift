// Draws Herdr Bar's own app icon: a dark rounded square holding three rows,
// each a status dot (needs you, done, working) and a text bar, like the
// popover. Writes an .iconset folder; turn it into .icns with iconutil.
//
//   swift scripts/make-icon.swift /tmp/HerdrBar.iconset
//   iconutil -c icns /tmp/HerdrBar.iconset -o Resources/HerdrBar.icns

import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "HerdrBar.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws the icon on a 1024-point canvas scaled to `px` pixels.
func render(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    // macOS icon grid: an 824-point tile, centred, with a soft drop shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x1E1F24))
    ctx.fillPath()
    ctx.restoreGState()

    // Background: a gentle top-to-bottom gradient.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [color(0x34363D), color(0x1A1B1F)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // A menu bar strip across the top.
    ctx.setFillColor(color(0xFFFFFF, 0.07))
    ctx.fill(CGRect(x: 100, y: 800, width: 824, height: 124))
    ctx.setFillColor(color(0xFFFFFF, 0.10))
    ctx.fill(CGRect(x: 100, y: 798, width: 824, height: 3))
    ctx.restoreGState()

    // Three rows: dot plus text bar. The first row gets a tinted plate,
    // like the "needs you" row in the popover.
    let rows: [(dot: UInt32, bar: CGFloat)] = [(0xFF9F0A, 420), (0x30D158, 340), (0x0A84FF, 380)]
    for (i, row) in rows.enumerated() {
        let y = CGFloat(640 - i * 170)
        if i == 0 {
            let plate = CGPath(roundedRect: CGRect(x: 172, y: y - 62, width: 680, height: 124),
                               cornerWidth: 34, cornerHeight: 34, transform: nil)
            ctx.addPath(plate)
            ctx.setFillColor(color(0xFF9F0A, 0.16))
            ctx.fillPath()
            ctx.addPath(plate)
            ctx.setStrokeColor(color(0xFF9F0A, 0.45))
            ctx.setLineWidth(5)
            ctx.strokePath()
        }
        ctx.setFillColor(color(row.dot))
        ctx.fillEllipse(in: CGRect(x: 222, y: y - 30, width: 60, height: 60))
        let bar = CGPath(roundedRect: CGRect(x: 322, y: y - 18, width: row.bar, height: 36),
                         cornerWidth: 18, cornerHeight: 18, transform: nil)
        ctx.addPath(bar)
        ctx.setFillColor(color(0xFFFFFF, i == 0 ? 0.92 : 0.7))
        ctx.fillPath()
    }

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
print("Wrote \(out.path)")
