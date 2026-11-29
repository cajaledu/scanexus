import CoreGraphics
import Foundation
import ImageIO
import ScanCore
import UniformTypeIdentifiers

// Flatbed / network-scanner commands (branch `flatbed`). Dispatched from main.swift's clearly marked block.

func flatbedValue(_ args: inout [String], _ f: String) -> String? {
    guard let i = args.firstIndex(of: f), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
}
func flatbedFlag(_ args: inout [String], _ f: String) -> Bool {
    if let i = args.firstIndex(of: f) { args.remove(at: i); return true }; return false
}
func loadCGImage(_ path: String) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}
func writeImage(_ img: CGImage, _ path: String, dpi: Int? = nil) {
    let url = URL(fileURLWithPath: path)
    let type: UTType = ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) ? .jpeg : (url.pathExtension.lowercased() == "tif" || url.pathExtension.lowercased() == "tiff" ? .tiff : .png)
    guard let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return }
    var props: [CFString: Any] = [:]
    if let dpi { props[kCGImagePropertyDPIWidth] = dpi; props[kCGImagePropertyDPIHeight] = dpi }
    CGImageDestinationAddImage(d, img, props as CFDictionary); CGImageDestinationFinalize(d)
}

func runFlatbedCommand(_ cmd: String, args argsIn: [String], settings s: ScanSettings, modeGiven: Bool, out: String?) {
    var args = argsIn
    switch cmd {
    case "net-list":
        let probe = flatbedFlag(&args, "--probe")
        let timeout = flatbedValue(&args, "--timeout").flatMap(Double.init) ?? 6
        do {
            try NetworkScanner.runBlocking {
                let t0 = Date()
                let infos = await NetworkScanner.discover(timeout: timeout)
                print(String(format: "found %d scanner(s) in %.1fs", infos.count, Date().timeIntervalSince(t0)))
                for i in infos {
                    print("\(i.name)\t\(i.transport)\t\(i.location)\t\(i.id)")
                    guard probe else { continue }
                    do {
                        let t1 = Date()
                        let sc = try await NetworkScanner.open(i)
                        print(String(format: "  session open in %.1fs; units: %@", Date().timeIntervalSince(t1), sc.functionalUnits.joined(separator: ", ")))
                        let caps = try await sc.selectFlatbed()
                        print("  flatbed: \(caps)")
                        sc.close()
                    } catch { print("  probe failed: \(error.localizedDescription)") }
                }
            }
        } catch { fail("net-list: \(error.localizedDescription)") }

    case "net-scan":
        let name = flatbedValue(&args, "--name")
        var fs = FlatbedSettings(s)
        if !modeGiven { fs.mode = .color }
        guard let out else { fail("net-scan needs -o out.png") }
        let settings = fs
        do {
            let (frame, timing) = try NetworkScanner.runBlocking { () -> (ScanFrame, String) in
                let t0 = Date()
                let sc = try await NetworkScanner.open(named: name)
                let t1 = Date()
                let caps = try await sc.selectFlatbed()
                log("scanner: \(sc.info)\nflatbed: \(caps)")
                let t2 = Date()
                let f = try await sc.scanFlatbed(settings)
                let t3 = Date()
                sc.close()
                return (f, String(format: "discover+open %.1fs, select flatbed %.1fs, scan+transfer %.1fs, total %.1fs",
                                  t1.timeIntervalSince(t0), t2.timeIntervalSince(t1), t3.timeIntervalSince(t2), t3.timeIntervalSince(t0)))
            }
            writeImage(frame.image, out, dpi: frame.dpi)
            print("scanned \(frame.image.width)x\(frame.image.height) @\(frame.dpi)dpi mode=\(settings.mode.rawValue) -> \(out)")
            print("timing: \(timing)")
        } catch { fail("net-scan: \(error.localizedDescription)") }

    case "detect-corners":
        runDetectCorners(&args, out: out)

    default:
        fail("unknown flatbed command \(cmd)")
    }
}

func runDetectCorners(_ args: inout [String], out: String?) {
    var o = FlatbedDetect.Options()
    if flatbedFlag(&args, "--fallback-only") { o.method = .fallbackOnly }
    if flatbedFlag(&args, "--vision-only") { o.method = .visionOnly }
    let multi = flatbedFlag(&args, "--multi")
    let apply = flatbedFlag(&args, "--apply")
    let overlay = flatbedValue(&args, "--overlay")
    guard let path = args.first, let img = loadCGImage(path) else { fail("detect-corners: need an input image") }
    let t0 = Date()
    var quads = FlatbedDetect.detect(img, options: o)
    let dt = Date().timeIntervalSince(t0)
    if !multi { quads = Array(quads.prefix(1)) }
    print(String(format: "%@ %dx%d: %d quad(s) in %.0f ms (method %@)%@", path, img.width, img.height, quads.count, dt * 1000,
                 o.method.rawValue, FlatbedDetect.lastVisionError.map { " · Vision error: \($0)" } ?? ""))
    for (i, q) in quads.enumerated() {
        let px = q.pixelCorners(width: img.width, height: img.height)
        print("  [\(i + 1)] \(q)")
        print("      px (top-left origin): " + px.map { String(format: "(%.1f, %.1f)", $0.x, $0.y) }.joined(separator: " "))
    }
    if let overlay { if let ov = drawOverlay(img, quads) { writeImage(ov, overlay) } }
    guard apply else { return }
    guard let out else { fail("--apply needs -o out.png") }
    let use = quads.isEmpty ? [FlatbedQuad.full] : quads
    for (i, q) in use.enumerated() {
        guard let c = FlatbedDetect.perspectiveCorrect(img, q) else { continue }
        let url = URL(fileURLWithPath: out)
        let dest = use.count == 1 ? out : url.deletingPathExtension().path + "-\(i + 1)." + (url.pathExtension.isEmpty ? "png" : url.pathExtension)
        writeImage(c, dest)
        print("  wrote \(dest) (\(c.width)x\(c.height))")
    }
}

/// The image with each quad outlined (diagnostics).
func drawOverlay(_ img: CGImage, _ quads: [FlatbedQuad]) -> CGImage? {
    let w = img.width, h = img.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    let lw = max(2, CGFloat(max(w, h)) / 400)
    ctx.setLineWidth(lw)
    for q in quads {
        ctx.setStrokeColor(CGColor(red: 1, green: 0.1, blue: 0.5, alpha: 0.9))
        let p = q.corners.map { CGPoint(x: $0.x * CGFloat(w), y: $0.y * CGFloat(h)) }   // CG is bottom-left like the quad
        ctx.addLines(between: p + [p[0]]); ctx.strokePath()
        ctx.setFillColor(CGColor(red: 0, green: 0.6, blue: 1, alpha: 0.9))
        for c in p { ctx.fillEllipse(in: CGRect(x: c.x - lw * 3, y: c.y - lw * 3, width: lw * 6, height: lw * 6)) }
    }
    return ctx.makeImage()
}
