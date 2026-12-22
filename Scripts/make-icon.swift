import AppKit
// Usage: swift make-icon.swift <output.iconset>
let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = CGFloat(points * scale)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px), bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let box = NSRect(x: 0, y: 0, width: px, height: px).insetBy(dx: px * 0.09, dy: px * 0.09)
    NSColor(red: 0.08, green: 0.42, blue: 0.44, alpha: 1).setFill()
    NSBezierPath(roundedRect: box, xRadius: px * 0.18, yRadius: px * 0.18).fill()
    let config = NSImage.SymbolConfiguration(pointSize: px * 0.4, weight: .medium).applying(.init(paletteColors: [.white]))
    let symbol = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    symbol.draw(in: NSRect(x: (px - symbol.size.width) / 2, y: (px - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height))
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/" + name))
}
