// Draws the app icon at 1024 px. Usage: swift scripts/make-icon.swift out.png
import AppKit

let s: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let blue = NSColor(srgbRed: 0.16, green: 0.36, blue: 0.70, alpha: 1)

// Squircle-ish background on the standard macOS icon grid (824 px body, 100 px margin).
let bg = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(srgbRed: 0.30, green: 0.58, blue: 0.95, alpha: 1), ending: NSColor(srgbRed: 0.10, green: 0.22, blue: 0.50, alpha: 1))!
    .draw(in: bg, angle: -90)

// Database cylinder: body, top face, two tier lines.
let (x, w, ry, top, bottom): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (292, 440, 62, 700, 330)
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35); shadow.shadowBlurRadius = 30; shadow.shadowOffset = NSSize(width: 0, height: -14)
NSGraphicsContext.saveGraphicsState()
shadow.set()
let body = NSBezierPath(rect: NSRect(x: x, y: bottom, width: w, height: top - bottom))
body.append(NSBezierPath(ovalIn: NSRect(x: x, y: bottom - ry, width: w, height: 2 * ry)))
body.append(NSBezierPath(ovalIn: NSRect(x: x, y: top - ry, width: w, height: 2 * ry)))
NSColor.white.setFill(); body.fill()
NSGraphicsContext.restoreGraphicsState()

NSColor(srgbRed: 0.86, green: 0.91, blue: 0.98, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: x + 14, y: top - ry + 10, width: w - 28, height: 2 * ry - 20)).fill()

for cy in [top - (top - bottom) / 3, top - 2 * (top - bottom) / 3] {
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: s, height: cy)).addClip() // lower half of the ellipse only
    let arc = NSBezierPath(ovalIn: NSRect(x: x + 8, y: cy - ry, width: w - 16, height: 2 * ry)) // inset by half the stroke
    arc.lineWidth = 16; blue.setStroke(); arc.stroke()
    NSGraphicsContext.restoreGraphicsState()
}

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
