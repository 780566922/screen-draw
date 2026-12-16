import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: size, height: size)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

let inset: CGFloat = 84
let rect = CGRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2)
let corner: CGFloat = 190
let bg = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)

NSGraphicsContext.saveGraphicsState()
bg.addClip()
let c1 = NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.30, alpha: 1)
let c2 = NSColor(calibratedRed: 0.78, green: 0.02, blue: 0.08, alpha: 1)
NSGradient(starting: c1, ending: c2)!.draw(in: rect, angle: -55)
NSColor.white.withAlphaComponent(0.10).setFill()
NSBezierPath(ovalIn: CGRect(x: rect.minX - 260, y: rect.midY, width: rect.width * 1.35, height: rect.height * 0.85)).fill()
NSGraphicsContext.restoreGraphicsState()

NSColor.white.withAlphaComponent(0.20).setStroke()
bg.lineWidth = 7
bg.stroke()

// Pencil
let center = CGPoint(x: 512, y: 512)
let d: CGFloat = 0.70710678
func P(_ s: CGFloat, _ off: CGFloat) -> CGPoint {
    CGPoint(x: center.x + d * s - d * off, y: center.y + d * s + d * off)
}
let body = NSBezierPath()
body.move(to: P(-235, 0))
body.line(to: P(-140, 62))
body.line(to: P(180, 62))
body.line(to: P(208, 52))
body.line(to: P(218, 0))
body.line(to: P(208, -52))
body.line(to: P(180, -62))
body.line(to: P(-140, -62))
body.close()
NSColor.white.setFill()
body.fill()

// graphite tip
let tip = NSBezierPath()
tip.move(to: P(-235, 0))
tip.line(to: P(-202, 18))
tip.line(to: P(-202, -18))
tip.close()
NSColor(calibratedRed: 0.18, green: 0.08, blue: 0.08, alpha: 1).setFill()
tip.fill()

// ferrule band
let band = NSBezierPath()
band.move(to: P(118, 62))
band.line(to: P(118, -62))
NSColor(calibratedRed: 0.62, green: 0.02, blue: 0.06, alpha: 1).setStroke()
band.lineWidth = 16
band.stroke()

NSGraphicsContext.restoreGraphicsState()

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let data = rep.representation(using: .png, properties: [:])!
try! data.write(to: out)
print("icon master written")
