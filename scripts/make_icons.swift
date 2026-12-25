// Draws the Mona logo as vectors and writes:
//   assets/Mona.icns              app icon (macOS grid: 824 px squircle on a 1024 canvas,
//                                 nothing outside the squircle, so macOS 26+ does not
//                                 put it into a gray box)
//   assets/icon_1024.png          preview
//   assets/MonaTemplate.png/@2x   menu bar template (black on transparent, 18 pt)
// Run: swift scripts/make_icons.swift   (Command Line Tools only)
import AppKit
import CoreGraphics

let assets = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "assets")

// ---------------------------------------------------------------- mark
// Mona silhouette in a 100x100 box (y grows downward). Single colour: long
// hair, a filled oval face and the shoulders, separated by thin transparent
// gaps (gap = width of the gaps in box units; larger for tiny sizes).
func drawMark(_ ctx: CGContext, in r: CGRect, color: CGColor, gradient: CGGradient? = nil, gap: CGFloat = 3.2) {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: r.minX + x / 100 * r.width, y: r.minY + y / 100 * r.height)
    }
    func u(_ v: CGFloat) -> CGFloat { v / 100 * r.width }
    let hair = CGMutablePath()
    hair.move(to: p(50, 4))
    hair.addCurve(to: p(79, 34), control1: p(68, 4), control2: p(79, 17))
    hair.addCurve(to: p(86, 88), control1: p(79, 56), control2: p(80, 76))
    hair.addLine(to: p(14, 88))
    hair.addCurve(to: p(21, 34), control1: p(20, 76), control2: p(21, 56))
    hair.addCurve(to: p(50, 4), control1: p(21, 17), control2: p(32, 4))
    hair.closeSubpath()
    let face = CGRect(x: p(36.5, 0).x, y: p(0, 17).y, width: u(27), height: u(38))
    let neck = CGRect(x: p(45, 0).x, y: p(0, 50).y, width: u(10), height: u(24))
    let shoulders = CGMutablePath()
    shoulders.move(to: p(4, 100))
    shoulders.addCurve(to: p(50, 71), control1: p(6, 81), control2: p(28, 71))
    shoulders.addCurve(to: p(96, 100), control1: p(72, 71), control2: p(94, 81))
    shoulders.closeSubpath()

    func paint(_ path: CGPath) {
        ctx.addPath(path)
        if let gr = gradient {
            ctx.saveGState(); ctx.clip()
            ctx.drawLinearGradient(gr, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
            ctx.restoreGState()
        } else { ctx.setFillColor(color); ctx.fillPath() }
    }
    func clear(_ path: CGPath, stroke: CGFloat = 0) {
        ctx.setBlendMode(.clear)
        ctx.addPath(path)
        if stroke > 0 { ctx.setLineWidth(stroke); ctx.strokePath() } else { ctx.fillPath() }
        ctx.setBlendMode(.normal)
    }
    let g = u(gap)
    ctx.saveGState()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    paint(hair)
    clear(CGPath(ellipseIn: face.insetBy(dx: -g, dy: -g), transform: nil))
    clear(CGPath(rect: neck.insetBy(dx: -g, dy: 0), transform: nil))
    paint(CGPath(ellipseIn: face, transform: nil))
    paint(CGPath(rect: neck, transform: nil))
    clear(shoulders, stroke: 2 * g)
    clear(shoulders)
    paint(shoulders)
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

// ---------------------------------------------------------------- squircle
// Apple-style continuous corners approximated by a superellipse (n = 5).
func squircle(_ r: CGRect, n: CGFloat = 5.0) -> CGPath {
    let path = CGMutablePath()
    let a = r.width / 2, b = r.height / 2, cx = r.midX, cy = r.midY
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * copysign(pow(abs(c), 2 / n), c)
        let y = cy + b * copysign(pow(abs(s), 2 / n), s)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func bitmap(_ w: Int, _ h: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Flip so y grows downward, like the mark coordinates.
    ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    return ctx
}

func save(_ ctx: CGContext, _ name: String) {
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent(name))
}

// ---------------------------------------------------------------- app icon
func appIcon(size: Int) -> CGContext {
    let ctx = bitmap(size, size)
    let s = CGFloat(size) / 1024
    let body = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = squircle(body)
    // Background: deep olive-green, like the painting's landscape.
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let bg = CGGradient(colorsSpace: nil, colors: [rgb(0x50684F), rgb(0x18211A)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: body.midX, y: body.minY), end: CGPoint(x: body.midX, y: body.maxY), options: [])
    // Soft warm glow behind the head.
    let glow = CGGradient(colorsSpace: nil, colors: [rgb(0xF2D9A0, 0.30), rgb(0xF2D9A0, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: body.midX, y: body.minY + body.height * 0.42), startRadius: 0,
                           endCenter: CGPoint(x: body.midX, y: body.minY + body.height * 0.42), endRadius: body.width * 0.55, options: [])
    // Mark: cream-gold, bottom-anchored so the shoulders sit on the edge.
    let m = body.width * 0.70
    let markRect = CGRect(x: body.midX - m / 2, y: body.maxY - m * 1.0, width: m, height: m)
    let gold = CGGradient(colorsSpace: nil, colors: [rgb(0xFBF1D6), rgb(0xE6C987)] as CFArray, locations: [0, 1])!
    drawMark(ctx, in: markRect, color: rgb(0xF4E4BC), gradient: gold, gap: 2.6)
    // Thin inner highlight on the rim.
    ctx.addPath(shape); ctx.setStrokeColor(rgb(0xFFFFFF, 0.10)); ctx.setLineWidth(3 * s); ctx.strokePath()
    ctx.restoreGState()
    return ctx
}

// ---------------------------------------------------------------- outputs
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Mona-\(getpid()).iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let rep = NSBitmapImageRep(cgImage: appIcon(size: px).makeImage()!)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
save(appIcon(size: 1024), "icon_1024.png")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", assets.appendingPathComponent("Mona.icns").path]
try! task.run(); task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)

// Menu bar template: 18 pt tall (16 pt mark), black on transparent.
for (h, name) in [(18, "MonaTemplate.png"), (36, "MonaTemplate@2x.png")] {
    let ctx = bitmap(h, h)
    let pad = CGFloat(h) / 18.0
    drawMark(ctx, in: CGRect(x: pad, y: pad, width: CGFloat(h) - 2 * pad, height: CGFloat(h) - 2 * pad), color: rgb(0x000000), gap: h == 18 ? 7.0 : 5.0)
    save(ctx, name)
}
print("icons written to \(assets.path)")
