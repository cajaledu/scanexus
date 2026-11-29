// Renders the Folio app icon (macOS squircle style) at all iconset sizes. Usage: swift make-icon.swift <out.iconset>
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    // macOS icon grid: 824/1024 body with shadow margin
    let inset = s * 0.098, body = CGRect(x: inset, y: inset * 1.15, width: s - inset * 2, height: s - inset * 2)
    let radius = body.width * 0.225
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    let squircle = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.addPath(squircle); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(squircle); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor(red: 0.10, green: 0.36, blue: 0.82, alpha: 1).cgColor, NSColor(red: 0.04, green: 0.62, blue: 0.62, alpha: 1).cgColor] as CFArray,
        locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
    // soft highlight
    let hl = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [NSColor.white.withAlphaComponent(0.22).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(hl, start: CGPoint(x: body.midX, y: body.maxY), end: CGPoint(x: body.midX, y: body.midY), options: [])
    // sheet with folded corner
    let sw = body.width * 0.50, sh = body.height * 0.62
    let sheet = CGRect(x: body.midX - sw / 2, y: body.midY - sh / 2, width: sw, height: sh)
    let fold = sw * 0.28
    let p = CGMutablePath()
    p.move(to: CGPoint(x: sheet.minX, y: sheet.maxY)); p.addLine(to: CGPoint(x: sheet.maxX - fold, y: sheet.maxY))
    p.addLine(to: CGPoint(x: sheet.maxX, y: sheet.maxY - fold)); p.addLine(to: CGPoint(x: sheet.maxX, y: sheet.minY))
    p.addLine(to: CGPoint(x: sheet.minX, y: sheet.minY)); p.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.025, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(p); ctx.setFillColor(NSColor.white.cgColor); ctx.fillPath()
    ctx.restoreGState()
    // folded corner triangle
    let f = CGMutablePath()
    f.move(to: CGPoint(x: sheet.maxX - fold, y: sheet.maxY)); f.addLine(to: CGPoint(x: sheet.maxX - fold, y: sheet.maxY - fold))
    f.addLine(to: CGPoint(x: sheet.maxX, y: sheet.maxY - fold)); f.closeSubpath()
    ctx.addPath(f); ctx.setFillColor(NSColor(white: 0.82, alpha: 1).cgColor); ctx.fillPath()
    // text lines on the sheet
    ctx.setFillColor(NSColor(red: 0.10, green: 0.36, blue: 0.82, alpha: 0.35).cgColor)
    for i in 0..<5 {
        let lw = sw * (i == 4 ? 0.42 : 0.68)
        let y = sheet.maxY - fold * 1.25 - CGFloat(i) * sh * 0.12
        ctx.fill(CGRect(x: sheet.minX + sw * 0.14, y: y, width: lw, height: max(1, sh * 0.035)))
    }
    // scan light bar with glow
    let barY = sheet.minY + sh * 0.36
    ctx.setShadow(offset: .zero, blur: s * 0.04, color: NSColor(red: 0.3, green: 1, blue: 0.9, alpha: 0.95).cgColor)
    let bar = CGRect(x: body.minX + body.width * 0.12, y: barY, width: body.width * 0.76, height: max(2, s * 0.03))
    ctx.addPath(CGPath(roundedRect: bar, cornerWidth: bar.height / 2, cornerHeight: bar.height / 2, transform: nil))
    ctx.setFillColor(NSColor(red: 0.55, green: 1, blue: 0.93, alpha: 1).cgColor); ctx.fillPath()
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
try! render(1024).write(to: URL(fileURLWithPath: "\(out)/../folio-icon-1024.png"))
