// Draws Resources/AppIcon.icns: a dark display on a charcoal tile. Run from the repository root:
//   swift scripts/make-icon.swift
// The artwork is drawn here on purpose. SF Symbols may not be used in app icons.
import AppKit

func render(_ pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

    let tile = CGRect(x: size * 0.098, y: size * 0.098, width: size * 0.804, height: size * 0.804)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: size * 0.18, yRadius: size * 0.18)
    NSGradient(colors: [NSColor(white: 0.20, alpha: 1), NSColor(white: 0.07, alpha: 1)])!.draw(in: tilePath, angle: -90)

    let screen = CGRect(x: size * 0.25, y: size * 0.40, width: size * 0.50, height: size * 0.32)
    let screenPath = NSBezierPath(roundedRect: screen, xRadius: size * 0.035, yRadius: size * 0.035)
    NSColor.black.setFill()
    screenPath.fill()
    NSColor(white: 0.92, alpha: 1).setStroke()
    screenPath.lineWidth = size * 0.026
    screenPath.stroke()

    let stand = NSBezierPath()
    stand.lineWidth = size * 0.026
    stand.lineCapStyle = .round
    stand.move(to: CGPoint(x: size * 0.50, y: size * 0.40))
    stand.line(to: CGPoint(x: size * 0.50, y: size * 0.31))
    stand.move(to: CGPoint(x: size * 0.40, y: size * 0.30))
    stand.line(to: CGPoint(x: size * 0.60, y: size * 0.30))
    stand.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("DeskVeil-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try render(points * scale).write(to: iconset.appendingPathComponent(name))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try tool.run()
tool.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
exit(tool.terminationStatus)
