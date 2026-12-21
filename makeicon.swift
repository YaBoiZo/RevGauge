// Draws the RevGauge app icon (1024x1024 PNG). Usage: swift makeicon.swift out.png
import AppKit

let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
// y-down like the gauge code
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

// macOS icon grid: 824pt body centered, ~185 corner radius.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: rgb(0, 0, 0, 0.35))
ctx.addPath(shape); ctx.setFillColor(rgb(21, 24, 29)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                      colors: [rgb(38, 43, 51), rgb(13, 15, 18)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
ctx.restoreGState()

let c = CGPoint(x: 512, y: 540)
func arc(_ r: CGFloat, _ p0: CGFloat, _ p1: CGFloat, _ w: CGFloat, _ col: CGColor, round: Bool) {
    ctx.beginPath()
    ctx.addArc(center: c, radius: r, startAngle: (135 + 270 * p0 / 100) * .pi / 180,
               endAngle: (135 + 270 * p1 / 100) * .pi / 180, clockwise: false)
    ctx.setLineWidth(w); ctx.setLineCap(round ? .round : .butt); ctx.setStrokeColor(col); ctx.strokePath()
}

// Track and red zone
arc(270, 0, 100, 62, rgb(255, 255, 255, 0.10), round: false)
arc(270, 88, 100, 62, rgb(244, 63, 94, 0.85), round: false)
// Sweep: cyan to amber, drawn in small steps so the color blends along the arc
let end: CGFloat = 78, steps = 120
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 30, color: rgb(34, 211, 238, 0.45))
for i in 0..<steps {
    let a = end * CGFloat(i) / CGFloat(steps), b = end * CGFloat(i + 1) / CGFloat(steps) + 0.3
    let k = max(0, min(1, (a - 20) / 55))
    arc(270, a, b, 62, rgb(34 + (251 - 34) * k, 211 + (191 - 211) * k, 238 + (36 - 238) * k), round: false)
}
ctx.restoreGState()
// round start cap
ctx.setFillColor(rgb(34, 211, 238))
let s0 = 135 * CGFloat.pi / 180
ctx.fillEllipse(in: CGRect(x: c.x + 270 * cos(s0) - 31, y: c.y + 270 * sin(s0) - 31, width: 62, height: 62))
// Inner violet ring (upload)
arc(150, 0, 100, 34, rgb(255, 255, 255, 0.10), round: false)
arc(150, 0, 55, 34, rgb(196, 140, 255), round: true)
// Hub
ctx.setFillColor(rgb(236, 238, 242))
ctx.fillEllipse(in: CGRect(x: c.x - 34, y: c.y - 34, width: 68, height: 68))

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
