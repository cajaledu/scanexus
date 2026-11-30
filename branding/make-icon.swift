// Scanexus "magnifier" icon concepts (v7: lowercase "scanexus", larger magnified "sca", smooth falloff), drawn entirely in code (no third-party images). Own work, same licence as Scanexus.
// Usage: swift branding/make-icon.swift <out-dir> [current-icon.png]   (writes the PNGs, iconset, previews)
// Writes per variant: <name>-1024.png (opaque full-bleed square for Icon Composer / the system mask),
// <name>-masked-1024.png (macOS squircle preview), plus sizes-strip.png and dock-preview.png.
import AppKit
import CoreImage

struct Variant {
    let name: String
    let words: [String]      // one or two lines of text on the sheet
    let lensLine: Int        // which line the lens sits on
    let textWidth: CGFloat   // widest line as a fraction of the icon width
    let blur: CGFloat        // blur outside the glass, growing with distance (fraction of the icon width)
    let focus: Double        // where the lens centre sits along its line (0 = first letter, 1 = end)
    let magnify: CGFloat     // CIBumpDistortion scale (0.5 ≈ 1.6× in the centre)
    let stroke: CGFloat; let lensR: CGFloat; let lines: Int; let bold: Bool
    let bgTop: NSColor; let bgBottom: NSColor
}
let variants = [
    // Word nearly as wide as the sheet (with margins), centred; lens centred on "c" so "s", "c" and "a" are inside it.
    Variant(name: "scanexus-v7", words: ["scanexus"], lensLine: 0, textWidth: 0.44, blur: 0.0028, focus: 0, magnify: 0.08,
            stroke: 0.035, lensR: 0.108, lines: 2, bold: true, bgTop: NSColor(red: 0.12, green: 0.55, blue: 0.30, alpha: 1), bgBottom: NSColor(red: 0.03, green: 0.30, blue: 0.22, alpha: 1)),
]

let cyan = NSColor(red: 0.62, green: 1, blue: 0.96, alpha: 1), glow = NSColor(red: 0.35, green: 0.95, blue: 1.0, alpha: 1)
let ink = NSColor(red: 0.07, green: 0.22, blue: 0.20, alpha: 1)
let rgb = CGColorSpaceCreateDeviceRGB()
let ciContext = CIContext(options: [.useSoftwareRenderer: false])

func font(_ size: CGFloat, bold: Bool) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: bold ? .heavy : .bold)
    if let d = base.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: d, size: size) { return f }
    return base
}


/// v7 layout, like a real hand lens. Inside the glass, "sca" is magnified evenly (M×), in the same lowercase font.
/// Outside, "nexus" continues right after the rim: its first letters are nearly as large as the magnified ones and
/// each next letter is a little smaller and softer, along one smooth curve (no step at the rim). Lens + word are
/// centred on the sheet.
let lensWord = "sca", restWord = "nexus"
let M: CGFloat = 1.55, kRim: CGFloat = 1.30, kFar: CGFloat = 0.74
struct Layout { let sheet: CGRect; let fold: CGFloat; let c: CGPoint; let r: CGFloat; let barY: CGFloat
               let size: CGFloat; let rest: [(x: CGFloat, w: CGFloat, k: CGFloat)]; let baseY: CGFloat }

func restLetters(_ v: Variant, size: CGFloat, startX: CGFloat, reach: CGFloat) -> [(x: CGFloat, w: CGFloat, k: CGFloat)] {
    var x = startX, out: [(x: CGFloat, w: CGFloat, k: CGFloat)] = []
    for ch in restWord.map(String.init) {
        // Scale from the letter's start position: smoothstep from kRim at the rim to kFar at `reach`.
        let t = min(1, max(0, (x - startX) / reach)), e = t * t * (3 - 2 * t)
        let k = kRim - (kRim - kFar) * e
        let w = NSAttributedString(string: ch, attributes: [.font: font(size * k, bold: v.bold)]).size().width
        out.append((x, w, k)); x += w
    }
    return out
}

func layout(_ v: Variant, _ s: CGFloat) -> Layout {
    let sw = s * 0.50, sh = s * 0.60
    let sheet = CGRect(x: s / 2 - sw / 2, y: s / 2 - sh / 2 - s * 0.01, width: sw, height: sh)
    func measure(_ size: CGFloat) -> (r: CGFloat, gap: CGFloat, rest: [(x: CGFloat, w: CGFloat, k: CGFloat)], total: CGFloat) {
        let wSca = NSAttributedString(string: lensWord, attributes: [.font: font(size, bold: v.bold)]).size().width
        let r = wSca * M / 2 * 1.20, gap = size * 0.05
        let rest = restLetters(v, size: size, startX: 0, reach: size * 2.6)
        return (r, gap, rest, 2 * r + gap + rest.reduce(0) { $0 + $1.w })
    }
    let ref: CGFloat = 100
    let size = ref * (sheet.width * 0.90) / measure(ref).total
    let m = measure(size)
    let left = sheet.midX - m.total / 2
    let baseY = sheet.maxY - sh * 0.36 - size * 0.67
    let c = CGPoint(x: left + m.r, y: baseY + size * 0.27)
    let rest = restLetters(v, size: size, startX: left + 2 * m.r + m.gap, reach: size * 2.6)
    return Layout(sheet: sheet, fold: sw * 0.26, c: c, r: m.r, barY: sheet.minY + sh * 0.22, size: size, rest: rest, baseY: baseY)
}

/// Background, sheet, word at its normal size and text lines (everything the lens looks through).
func baseLayer(_ v: Variant, _ L: Layout, _ ctx: CGContext, _ s: CGFloat) {
    let g = CGGradient(colorsSpace: rgb, colors: [v.bgTop.cgColor, v.bgBottom.cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    let hl = CGGradient(colorsSpace: rgb, colors: [NSColor.white.withAlphaComponent(0.18).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(hl, start: CGPoint(x: s / 2, y: s), end: CGPoint(x: s / 2, y: s / 2), options: [])
    let sh = L.sheet, fold = L.fold
    let p = CGMutablePath()
    p.move(to: CGPoint(x: sh.minX, y: sh.maxY)); p.addLine(to: CGPoint(x: sh.maxX - fold, y: sh.maxY))
    p.addLine(to: CGPoint(x: sh.maxX, y: sh.maxY - fold)); p.addLine(to: CGPoint(x: sh.maxX, y: sh.minY))
    p.addLine(to: CGPoint(x: sh.minX, y: sh.minY)); p.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.025, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(p); ctx.setFillColor(NSColor.white.cgColor); ctx.fillPath()
    ctx.restoreGState()
    let f = CGMutablePath()
    f.move(to: CGPoint(x: sh.maxX - fold, y: sh.maxY)); f.addLine(to: CGPoint(x: sh.maxX - fold, y: sh.maxY - fold))
    f.addLine(to: CGPoint(x: sh.maxX, y: sh.maxY - fold)); f.closeSubpath()
    ctx.addPath(f); ctx.setFillColor(NSColor(white: 0.84, alpha: 1).cgColor); ctx.fillPath()
    // (The word is drawn by textLayer, so only the letters get the depth-of-field treatment.)
    // Document lines under the word.
    ctx.setFillColor(v.bgTop.withAlphaComponent(0.35).cgColor)
    for i in 0..<v.lines {
        let lw = sh.width * (i == v.lines - 1 ? 0.42 : 0.70)
        let y = L.baseY - L.size * 0.55 - CGFloat(i) * sh.height * 0.085
        if y < L.barY + sh.height * 0.06 { break }
        ctx.fill(CGRect(x: sh.minX + sh.width * 0.12, y: y, width: lw, height: max(1, sh.height * 0.03)))
    }
}

/// The word(s): full size under the lens, letters getting smaller step by step away from it (they keep their
/// baseline and spacing), the other line slightly smaller. Transparent layer.
func textLayer(_ v: Variant, _ L: Layout, _ ctx: CGContext, _ s: CGFloat) {
    for (i, ch) in restWord.map(String.init).enumerated() {
        let l = L.rest[i]
        NSAttributedString(string: ch, attributes: [.font: font(L.size * l.k, bold: v.bold), .foregroundColor: ink])
            .draw(at: CGPoint(x: l.x, y: L.c.y - L.size * l.k * 0.27))   // x-height centre on the lens centre line
    }
}

/// What the glass shows: "sca" magnified M×, centred on the lens (transparent layer).
func lensTextLayer(_ v: Variant, _ L: Layout, _ ctx: CGContext, _ s: CGFloat) {
    let f = font(L.size * M, bold: v.bold)
    let str = NSAttributedString(string: lensWord, attributes: [.font: f, .foregroundColor: ink])
    let w = str.size().width
    // Vertical: put the x-height centre of the big letters on the lens centre.
    str.draw(at: CGPoint(x: L.c.x - w / 2, y: L.c.y - L.size * M * 0.27))
}

/// Full-bleed artwork in a square of side `s` (origin bottom-left).
func artwork(_ v: Variant, _ ctx: CGContext, _ s: CGFloat) {
    let L = layout(v, s)
    let px = Int(s.rounded())
    // 1. Base layer offscreen, then a real spherical-lens distortion (bulge) over the lens area: magnified in the
    //    centre, compressing towards the rim and identical to the page at the rim, so letters continue outside without
    //    a jump.
    let base = image(px, opaque: true) { c, ss in baseLayer(v, L, c, ss) }
    let words = image(px, opaque: false) { c, ss in textLayer(v, L, c, ss) }
    let ci = CIImage(cgImage: base)
    // Letters outside the glass soften gradually with distance (depth of field); the sheet itself stays sharp.
    let mask = CIFilter(name: "CIRadialGradient", parameters: ["inputCenter": CIVector(x: L.c.x, y: L.c.y),
        "inputRadius0": L.r * 1.0, "inputRadius1": L.r * 3.6,
        "inputColor0": CIColor(red: 0, green: 0, blue: 0), "inputColor1": CIColor(red: 1, green: 1, blue: 1)])!.outputImage!.cropped(to: ci.extent)
    let softWords = CIFilter(name: "CIMaskedVariableBlur", parameters: [kCIInputImageKey: CIImage(cgImage: words),
        "inputMask": mask, kCIInputRadiusKey: s * v.blur])!.outputImage!.cropped(to: ci.extent)
    let page = ciContext.createCGImage(softWords.composited(over: ci), from: ci.extent)!
    ctx.draw(page, in: CGRect(x: 0, y: 0, width: s, height: s))
    // Inside the glass: the page behind enlarged M× about the lens centre, the big "sca" on top, a slight bulge.
    let zoom = CGAffineTransform(translationX: -L.c.x, y: -L.c.y).concatenating(CGAffineTransform(scaleX: M, y: M))
        .concatenating(CGAffineTransform(translationX: L.c.x, y: L.c.y))
    let zoomed = ci.transformed(by: zoom).cropped(to: ci.extent)
    let big = CIImage(cgImage: image(px, opaque: false) { c, ss in lensTextLayer(v, L, c, ss) })
    let inside = CIFilter(name: "CIBumpDistortion", parameters: [kCIInputImageKey: big.composited(over: zoomed),
        kCIInputCenterKey: CIVector(x: L.c.x, y: L.c.y), kCIInputRadiusKey: L.r, kCIInputScaleKey: v.magnify])!
        .outputImage!.cropped(to: ci.extent)
    let lensImg = ciContext.createCGImage(inside, from: ci.extent)!
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: L.c.x - L.r, y: L.c.y - L.r, width: 2 * L.r, height: 2 * L.r)); ctx.clip()
    ctx.draw(lensImg, in: CGRect(x: 0, y: 0, width: s, height: s))
    ctx.restoreGState()

    // 2. Glass: a faint cool tint, darker edge (optics), crescent reflection and a small glint.
    let c = L.c, r = L.r
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)); ctx.clip()
    ctx.setFillColor(NSColor(red: 0.80, green: 0.95, blue: 1.0, alpha: 0.12).cgColor); ctx.fill(CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    let edge = CGGradient(colorsSpace: rgb, colors: [NSColor.clear.cgColor, NSColor(red: 0.02, green: 0.20, blue: 0.25, alpha: 0.30).cgColor] as CFArray, locations: [0.78, 1])!
    ctx.drawRadialGradient(edge, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
    let refl = CGMutablePath()
    refl.addArc(center: c, radius: r * 0.84, startAngle: .pi * 0.58, endAngle: .pi * 1.05, clockwise: false)
    refl.addArc(center: CGPoint(x: c.x + r * 0.12, y: c.y - r * 0.08), radius: r * 0.82, startAngle: .pi * 1.03, endAngle: .pi * 0.60, clockwise: true)
    refl.closeSubpath()
    ctx.addPath(refl); ctx.setFillColor(NSColor.white.withAlphaComponent(0.45).cgColor); ctx.fillPath()
    ctx.addEllipse(in: CGRect(x: c.x + r * 0.34, y: c.y - r * 0.60, width: r * 0.16, height: r * 0.10))
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.35).cgColor); ctx.fillPath()
    ctx.restoreGState()

    // 3. One continuous scan line that never crosses itself: from the left along the bar, up the left side of the
    //    handle to the rim, clockwise all the way round the lens, down the right side of the handle into the
    //    lightning spike, and back up to the bar to the right.
    let w = s * v.stroke
    let joint = -CGFloat.pi * 0.33, gap: CGFloat = 0.30
    let aIn = joint - gap, aOut = joint + gap
    let rimIn = CGPoint(x: c.x + r * cos(aIn), y: c.y + r * sin(aIn))
    let rimOut = CGPoint(x: c.x + r * cos(aOut), y: c.y + r * sin(aOut))
    let dir = CGPoint(x: cos(joint), y: sin(joint))            // handle direction (outwards from the lens)
    let handleLen = (c.y + r * sin(joint) - L.barY) / -dir.y    // reach the bar
    _ = handleLen
    // Both handle strokes run along the same direction `dir`, so they are exactly parallel.
    let tIn = (rimIn.y - L.barY) / -dir.y
    let footIn = CGPoint(x: rimIn.x + dir.x * tIn, y: L.barY)
    let tOut = (rimOut.y - (L.barY - s * 0.12)) / -dir.y
    let spikeBottom = CGPoint(x: rimOut.x + dir.x * tOut, y: rimOut.y + dir.y * tOut)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: s * 0.12, y: L.barY))
    path.addLine(to: footIn)
    path.addLine(to: rimIn)
    path.addArc(center: c, radius: r, startAngle: aIn, endAngle: aOut, clockwise: true)
    path.addLine(to: spikeBottom)
    path.addLine(to: CGPoint(x: spikeBottom.x + s * 0.045, y: L.barY))
    path.addLine(to: CGPoint(x: s * 0.88, y: L.barY))
    ctx.saveGState()
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setShadow(offset: .zero, blur: s * 0.045, color: glow.cgColor)
    ctx.addPath(path); ctx.setLineWidth(w); ctx.setStrokeColor(cyan.cgColor); ctx.strokePath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.addPath(path); ctx.setLineWidth(w * 0.40); ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor); ctx.strokePath()
    ctx.restoreGState()
}

func image(_ px: Int, opaque: Bool, _ body: (CGContext, CGFloat) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    body(ctx, CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}

/// macOS-style masked icon (squircle on the standard grid with a soft shadow), transparent outside.
func masked(_ v: Variant, _ px: Int) -> CGImage {
    image(px, opaque: false) { ctx, s in
        let inset = s * 0.098, body = CGRect(x: inset, y: inset * 1.15, width: s - inset * 2, height: s - inset * 2)
        let sq = CGPath(roundedRect: body, cornerWidth: body.width * 0.225, cornerHeight: body.width * 0.225, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.addPath(sq); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState(); ctx.addPath(sq); ctx.clip()
        ctx.translateBy(x: body.minX, y: body.minY)
        artwork(v, ctx, body.width)
        ctx.restoreGState()
    }
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
func save(_ img: CGImage, _ name: String) {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(out)/\(name)") as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
}

var maskedImages: [NSImage] = []
for v in variants {
    save(image(1024, opaque: true) { ctx, s in artwork(v, ctx, s) }, "\(v.name)-1024.png")
    let m = masked(v, 1024); save(m, "\(v.name)-masked-1024.png")
    maskedImages.append(NSImage(cgImage: m, size: NSSize(width: 1024, height: 1024)))
}
let current = NSImage(contentsOfFile: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "") ?? NSImage()

// Sizes strip: each variant at 16/32/64/128 on light and dark, rendered at those real pixel sizes (no smoothing).
let sizes = [16, 32, 64, 128]
let rowH = 170
let W = 40 + (sizes.reduce(0, +) + sizes.count * 24) * 2 + 80, H = 60 + rowH * variants.count
let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                              isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
let half = W / 2
NSColor(white: 0.96, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: half, height: H).fill()
NSColor(white: 0.12, alpha: 1).setFill(); NSRect(x: half, y: 0, width: W - half, height: H).fill()
for (row, v) in variants.enumerated() {
    let y = H - 60 - (row + 1) * rowH + 20
    for (side, x0) in [(0, 30), (1, half + 30)] {
        var x = x0
        for px in sizes {
            let rep = masked(v, px)
            let img = NSImage(cgImage: rep, size: NSSize(width: px, height: px))
            NSGraphicsContext.current?.imageInterpolation = .none
            img.draw(in: NSRect(x: x, y: y + (128 - px) / 2, width: px, height: px))
            x += px + 24
        }
        let label = NSAttributedString(string: v.name, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                                                      .foregroundColor: side == 0 ? NSColor.black : NSColor.white])
        label.draw(at: NSPoint(x: x0, y: y + 132))
    }
}
NSAttributedString(string: "16 · 32 · 64 · 128 px, light and dark", attributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.gray]).draw(at: NSPoint(x: 30, y: H - 40))
NSGraphicsContext.restoreGraphicsState()
try! canvas.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/sizes-strip.png"))

// Dock preview: current icon + 3 variants at 64 pt (128 px) in a light and a dark dock.
let DW = 900, DH = 460
let dock = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: DW, pixelsHigh: DH, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: dock)
let wall = NSGradient(colors: [NSColor(red: 0.85, green: 0.72, blue: 0.60, alpha: 1), NSColor(red: 0.25, green: 0.30, blue: 0.45, alpha: 1)])!
wall.draw(in: NSRect(x: 0, y: 0, width: DW, height: DH), angle: -90)
let icons = [current] + maskedImages
let names = ["actual"] + variants.map(\.name)
for (k, dark) in [false, true].enumerated() {
    let dy = DH - 200 - k * 210
    let dr = NSRect(x: 80, y: dy, width: DW - 160, height: 150)
    (dark ? NSColor(white: 0.12, alpha: 0.75) : NSColor(white: 1, alpha: 0.55)).setFill()
    NSBezierPath(roundedRect: dr, xRadius: 28, yRadius: 28).fill()
    for (i, img) in icons.enumerated() {
        let x = 110 + i * 175
        NSGraphicsContext.current?.imageInterpolation = .high
        img.draw(in: NSRect(x: x, y: dy + 18, width: 128, height: 128))
        NSAttributedString(string: names[i], attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: dark ? NSColor.white : NSColor.black])
            .draw(at: NSPoint(x: x + 30, y: dy + 2))
    }
}
NSGraphicsContext.restoreGraphicsState()
try! dock.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/dock-preview.png"))
print("done")

// App iconset (macOS grid with transparent margin, like branding/make-icon.swift) for iconutil.
for v in variants {
    let setDir = "\(out)/\(v.name).iconset"
    try? FileManager.default.createDirectory(atPath: setDir, withIntermediateDirectories: true)
    for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                       ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
        let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(setDir)/icon_\(name).png") as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, masked(v, px), nil); CGImageDestinationFinalize(d)
    }
}
print("iconset done")
