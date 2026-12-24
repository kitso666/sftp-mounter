import AppKit
import Foundation

let iconsetPath = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

func drawIcon(size: Int, outputPath: String) {
    let cgSize = CGSize(width: size, height: size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = CGRect(origin: .zero, size: cgSize)
    let inset = CGFloat(size) * 0.08
    let bgRect = rect.insetBy(dx: inset, dy: inset)
    let radius = bgRect.width * 0.22
    let path = NSBezierPath(roundedRect: bgRect, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.16, green: 0.45, blue: 0.96, alpha: 1.0),
        NSColor(calibratedRed: 0.27, green: 0.22, blue: 0.85, alpha: 1.0)
    ])!
    gradient.draw(in: path, angle: -55)

    NSColor.white.withAlphaComponent(0.14).setStroke()
    path.lineWidth = max(1, CGFloat(size) * 0.012)
    path.stroke()

    let symConfig = NSImage.SymbolConfiguration(pointSize: CGFloat(size) * 0.44, weight: .semibold)
    if let sym = NSImage(systemSymbolName: "externaldrive.connected.to.line.below.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(symConfig) {
        let tinted = NSImage(size: sym.size, flipped: false) { r in
            sym.draw(in: r)
            NSColor.white.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let targetW = min(bgRect.width * 0.66, tinted.size.width)
        let scale = targetW / max(tinted.size.width, 1)
        let targetH = tinted.size.height * scale
        let drawRect = CGRect(
            x: (CGFloat(size) - targetW) / 2,
            y: (CGFloat(size) - targetH) / 2,
            width: targetW,
            height: targetH
        )
        tinted.draw(in: drawRect)
    }

    NSGraphicsContext.restoreGraphicsState()

    if let png = rep.representation(using: .png, properties: [.compressionFactor: 1.0]) {
        try? png.write(to: URL(fileURLWithPath: outputPath))
    }
}

// Only emit core resolutions needed by macOS Dock/Finder/Spotlight (saves ~70% .icns size)
let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png")
]

for (px, filename) in specs {
    drawIcon(size: px, outputPath: "\(iconsetPath)/\(filename)")
}
