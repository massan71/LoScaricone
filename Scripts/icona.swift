// Disegna l'icona dell'app: swift Scripts/icona.swift cartella.iconset
import AppKit
let out = CommandLine.arguments[1]
for (pt, scale) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let px = pt * scale, s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let box = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    NSGradient(starting: NSColor(red: 0.10, green: 0.45, blue: 0.50, alpha: 1),
               ending: NSColor(red: 0.05, green: 0.22, blue: 0.33, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18), angle: -90)
    let p = NSBezierPath()
    p.lineWidth = s * 0.08; p.lineCapStyle = .round; p.lineJoinStyle = .round
    p.move(to: NSPoint(x: s * 0.5, y: s * 0.74)); p.line(to: NSPoint(x: s * 0.5, y: s * 0.42))
    p.move(to: NSPoint(x: s * 0.36, y: s * 0.55)); p.line(to: NSPoint(x: s * 0.5, y: s * 0.41)); p.line(to: NSPoint(x: s * 0.64, y: s * 0.55))
    NSColor.white.setStroke(); p.stroke()
    let tray = NSBezierPath()
    tray.lineWidth = s * 0.08; tray.lineCapStyle = .round; tray.lineJoinStyle = .round
    tray.move(to: NSPoint(x: s * 0.28, y: s * 0.38)); tray.line(to: NSPoint(x: s * 0.28, y: s * 0.27))
    tray.line(to: NSPoint(x: s * 0.72, y: s * 0.27)); tray.line(to: NSPoint(x: s * 0.72, y: s * 0.38))
    NSColor(red: 1, green: 0.76, blue: 0.28, alpha: 1).setStroke(); tray.stroke()
    try! rep.representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: "\(out)/icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
}
