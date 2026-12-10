import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ScanCore

/// Synthetic flatbed scans: pages and photos rendered with rotation, slight perspective and a soft shadow onto a
/// light-grey lid with noise and vignetting. Ground truth corners are known exactly, so corner error is measured in px.
/// Every run writes the images and a results table to $TMPDIR/folio-tests/flatbed-synthetic/.
enum Synthetic {
    struct RNG { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) } }

    struct Object {
        var corners: [CGPoint]          // CG coordinates (bottom-left origin), any order matching TL,TR,BR,BL
        var kind: Kind
        enum Kind { case page, photo(hue: Double), borderedPhoto(hue: Double) }
    }
    struct Scene { var name: String; var w: Int; var h: Int; var lid: CGFloat; var objects: [Object]; var fibre = false; var shadow = true }

    /// Rectangle of size (pw, ph) centred at c, rotated by deg, corners jittered by `persp` px for slight perspective.
    static func quad(center c: CGPoint, size: CGSize, deg: Double, persp: Double, rng: inout RNG) -> [CGPoint] {
        let a = deg * .pi / 180
        let hw = Double(size.width) / 2, hh = Double(size.height) / 2
        // TL, TR, BR, BL in a y-up frame.
        return [(-hw, hh), (hw, hh), (hw, -hh), (-hw, -hh)].map { p in
            let x = p.0 * cos(a) - p.1 * sin(a) + Double(c.x) + (rng.next() - 0.5) * 2 * persp
            let y = p.0 * sin(a) + p.1 * cos(a) + Double(c.y) + (rng.next() - 0.5) * 2 * persp
            return CGPoint(x: x, y: y)
        }
    }

    /// Bilinear map from unit page coords (u right, v down from the top edge) into the object's quad.
    static func map(_ q: [CGPoint], _ u: Double, _ v: Double) -> CGPoint {
        let top = CGPoint(x: q[0].x + (q[1].x - q[0].x) * u, y: q[0].y + (q[1].y - q[0].y) * u)
        let bot = CGPoint(x: q[3].x + (q[2].x - q[3].x) * u, y: q[3].y + (q[2].y - q[3].y) * u)
        return CGPoint(x: top.x + (bot.x - top.x) * v, y: top.y + (bot.y - top.y) * v)
    }
    static func poly(_ ctx: CGContext, _ q: [CGPoint], u0: Double, v0: Double, u1: Double, v1: Double) {
        ctx.addLines(between: [map(q, u0, v0), map(q, u1, v0), map(q, u1, v1), map(q, u0, v1)]); ctx.closePath()
    }

    static func render(_ sc: Scene, seed: UInt64 = 7) -> CGImage {
        var rng = RNG(s: seed)
        let w = sc.w, h = sc.h
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        // Lid with a mild vignette (scanner lamp falls off at the edges).
        let lid = sc.lid
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                              colors: [CGColor(gray: lid / 255, alpha: 1), CGColor(gray: (lid - 7) / 255, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(grad, startCenter: CGPoint(x: w / 2, y: h / 2), startRadius: 0, endCenter: CGPoint(x: w / 2, y: h / 2),
                               endRadius: CGFloat(max(w, h)) * 0.75, options: [.drawsAfterEndLocation])
        let unit = CGFloat(max(w, h)) / 1755   // scale shadows etc. with resolution
        for o in sc.objects {
            let q = o.corners
            if sc.shadow {
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 3 * unit, height: -4 * unit), blur: 12 * unit, color: CGColor(gray: 0, alpha: 0.45))
                ctx.addLines(between: q); ctx.closePath()
                ctx.setFillColor(CGColor(gray: 0.98, alpha: 1)); ctx.fillPath()
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.addLines(between: q); ctx.closePath(); ctx.clip()
            switch o.kind {
            case .page:
                ctx.setFillColor(CGColor(gray: 0.982, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
                poly(ctx, q, u0: 0.1, v0: 0.07, u1: 0.6, v1: 0.1); ctx.fillPath()   // title
                var v = 0.16
                while v < 0.9 {
                    let len = 0.55 + 0.3 * rng.next()
                    var u = 0.1
                    while u < 0.1 + len * 0.8 { let wl = 0.02 + 0.05 * rng.next(); poly(ctx, q, u0: u, v0: v, u1: min(u + wl, 0.9), v1: v + 0.009); ctx.fillPath(); u += wl + 0.012 }
                    v += 0.022 + (rng.next() < 0.1 ? 0.03 : 0)
                }
            case .photo(let hue), .borderedPhoto(let hue):
                let inset = { if case .borderedPhoto = o.kind { return 0.06 } else { return 0.0 } }()
                if inset > 0 { ctx.setFillColor(CGColor(gray: 0.97, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
                ctx.saveGState()
                poly(ctx, q, u0: inset, v0: inset, u1: 1 - inset, v1: 1 - inset); ctx.clip()
                let c1 = color(hue, 0.55, 0.85), c2 = color(hue + 0.33, 0.6, 0.35)
                let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [c1, c2] as CFArray, locations: [0, 1])!
                ctx.drawLinearGradient(g, start: map(q, 0, 0), end: map(q, 1, 1), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                for _ in 0..<6 {
                    let u = 0.2 + 0.6 * rng.next(), v = 0.2 + 0.6 * rng.next(), r = 0.05 + 0.1 * rng.next()
                    ctx.setFillColor(color(hue + rng.next(), 0.7, 0.3 + 0.6 * rng.next()))
                    poly(ctx, q, u0: u - r, v0: v - r, u1: u + r, v1: v + r); ctx.fillPath()
                }
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }
        if sc.fibre {
            ctx.setStrokeColor(CGColor(red: 0.85, green: 0.2, blue: 0.25, alpha: 1)); ctx.setLineWidth(1.5 * unit)
            ctx.move(to: CGPoint(x: Double(w) * 0.6, y: Double(h) * 0.8))
            ctx.addCurve(to: CGPoint(x: Double(w) * 0.85, y: Double(h) * 0.82), control1: CGPoint(x: Double(w) * 0.7, y: Double(h) * 0.77), control2: CGPoint(x: Double(w) * 0.78, y: Double(h) * 0.79))
            ctx.strokePath()
        }
        // Sensor noise.
        for i in 0..<(w * h) {
            let n = Int((rng.next() - 0.5) * 7)
            for c in 0..<3 { buf[i * 4 + c] = UInt8(clamping: Int(buf[i * 4 + c]) + n) }
        }
        return ctx.makeImage()!
    }

    static func color(_ hue: Double, _ s: Double, _ b: Double) -> CGColor {
        let h = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let c = b * s, x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = b - c
        let (r, g, bl): (Double, Double, Double) = h < 1 ? (c, x, 0) : h < 2 ? (x, c, 0) : h < 3 ? (0, c, x) : h < 4 ? (0, x, c) : h < 5 ? (x, 0, c) : (c, 0, x)
        return CGColor(red: r + m, green: g + m, blue: bl + m, alpha: 1)
    }

    static func scenes() -> [Scene] {
        var rng = RNG(s: 42)
        let W = 1275, H = 1755   // A4-ish bed at 150 dpi
        var out: [Scene] = []
        out.append(Scene(name: "page-rotated", w: W, h: H, lid: 238, objects: [
            Object(corners: quad(center: CGPoint(x: 640, y: 900), size: CGSize(width: 1000, height: 1400), deg: 3.5, persp: 6, rng: &rng), kind: .page)]))
        out.append(Scene(name: "page-steep-lowcontrast", w: W, h: H, lid: 244, objects: [
            Object(corners: quad(center: CGPoint(x: 620, y: 860), size: CGSize(width: 820, height: 1160), deg: -12, persp: 8, rng: &rng), kind: .page)]))
        out.append(Scene(name: "photos-3", w: W, h: H, lid: 238, objects: [
            Object(corners: quad(center: CGPoint(x: 330, y: 1350), size: CGSize(width: 520, height: 360), deg: -8, persp: 3, rng: &rng), kind: .photo(hue: 0.05)),
            Object(corners: quad(center: CGPoint(x: 900, y: 1250), size: CGSize(width: 360, height: 520), deg: 5, persp: 3, rng: &rng), kind: .borderedPhoto(hue: 0.55)),
            Object(corners: quad(center: CGPoint(x: 600, y: 480), size: CGSize(width: 600, height: 420), deg: 15, persp: 3, rng: &rng), kind: .photo(hue: 0.3))]))
        // White page pushed into the top-left corner of the bed (only its right and bottom edges are visible).
        out.append(Scene(name: "page-corner", w: W, h: H, lid: 240, objects: [
            Object(corners: [CGPoint(x: -20, y: CGFloat(H) + 20), CGPoint(x: 1050, y: CGFloat(H) + 20), CGPoint(x: 1050, y: 300), CGPoint(x: -20, y: 300)], kind: .page)]))
        // Same, but the lid is as white as the paper: only the shadow lines show where the page ends.
        out.append(Scene(name: "page-corner-white-lid", w: W, h: H, lid: 254, objects: [
            Object(corners: [CGPoint(x: -20, y: CGFloat(H) + 20), CGPoint(x: 1010, y: CGFloat(H) + 20), CGPoint(x: 1010 + 25, y: 260), CGPoint(x: -20, y: 255)], kind: .page)]))
        // A full 300 dpi bed (2550×3510) for timing.
        out.append(Scene(name: "page-300dpi", w: 2550, h: 3510, lid: 238, objects: [
            Object(corners: quad(center: CGPoint(x: 1300, y: 1800), size: CGSize(width: 2300, height: 3200), deg: -2, persp: 10, rng: &rng), kind: .page)]))
        out.append(Scene(name: "empty-bed-fibre", w: W, h: H, lid: 238, objects: [], fibre: true))
        return out
    }

    /// Ground-truth corners clipped to the image (for the corner page) in top-left-origin pixels, ordered TL,TR,BR,BL.
    static func truth(_ o: Object, _ sc: Scene) -> [CGPoint] {
        let n = o.corners.map { CGPoint(x: min(max($0.x, 0), CGFloat(sc.w)) / CGFloat(sc.w), y: min(max($0.y, 0), CGFloat(sc.h)) / CGFloat(sc.h)) }
        return FlatbedQuad(points: n).pixelCorners(width: sc.w, height: sc.h)
    }

    static func evidenceDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("folio-tests/flatbed-synthetic", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func save(_ img: CGImage, _ url: URL) {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }
}

final class FlatbedDetectTests: XCTestCase {
    /// Max corner error (px) for each ground-truth object; matched to the detected quad with the nearest centre.
    func errors(_ sc: Synthetic.Scene, _ quads: [FlatbedQuad]) -> [Double] {
        sc.objects.map { o in
            let t = Synthetic.truth(o, sc)
            let tc = CGPoint(x: t.map(\.x).reduce(0, +) / 4, y: t.map(\.y).reduce(0, +) / 4)
            guard let q = quads.min(by: { a, b in
                let pa = a.pixelCorners(width: sc.w, height: sc.h), pb = b.pixelCorners(width: sc.w, height: sc.h)
                let ca = CGPoint(x: pa.map(\.x).reduce(0, +) / 4, y: pa.map(\.y).reduce(0, +) / 4)
                let cb = CGPoint(x: pb.map(\.x).reduce(0, +) / 4, y: pb.map(\.y).reduce(0, +) / 4)
                return hypot(ca.x - tc.x, ca.y - tc.y) < hypot(cb.x - tc.x, cb.y - tc.y)
            }) else { return .infinity }
            let p = q.pixelCorners(width: sc.w, height: sc.h)
            return zip(p, t).map { Double(hypot($0.x - $1.x, $0.y - $1.y)) }.max()!
        }
    }

    func runScene(_ name: String) -> (Synthetic.Scene, [FlatbedQuad], [Double], Double) {
        let sc = Synthetic.scenes().first { $0.name == name }!
        let img = Synthetic.render(sc)
        let dir = Synthetic.evidenceDir()
        Synthetic.save(img, dir.appendingPathComponent("\(name).png"))
        var o = FlatbedDetect.Options(); o.method = .fallbackOnly
        let t0 = Date()
        let quads = FlatbedDetect.detect(img, options: o)
        let ms = Date().timeIntervalSince(t0) * 1000
        let errs = errors(sc, quads)
        let line = "\(name)\t\(sc.w)x\(sc.h)\tobjects=\(sc.objects.count)\tfound=\(quads.count)\tmaxCornerErrPx=" +
            errs.map { String(format: "%.2f", $0) }.joined(separator: ",") + String(format: "\tms=%.0f\t", ms) +
            quads.map { "\($0.source.rawValue):\(String(format: "%.2f", $0.score))" }.joined(separator: ",") + "\n"
        let log = dir.appendingPathComponent("results.tsv")
        if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(to: log, atomically: true, encoding: .utf8) }
        print(line)
        return (sc, quads, errs, ms)
    }

    func testRotatedPageWithShadow() {
        let (_, quads, errs, _) = runScene("page-rotated")
        XCTAssertEqual(quads.count, 1)
        XCTAssertLessThan(errs[0], 3.0)
    }

    func testSteepLowContrastPage() {
        let (_, quads, errs, _) = runScene("page-steep-lowcontrast")
        XCTAssertEqual(quads.count, 1)
        XCTAssertLessThan(errs[0], 3.0)
    }

    func testThreePhotos() {
        let (_, quads, errs, _) = runScene("photos-3")
        XCTAssertEqual(quads.count, 3)
        for e in errs { XCTAssertLessThan(e, 3.0) }
    }

    func testPageInCornerOfBed() {
        let (_, quads, errs, _) = runScene("page-corner")
        XCTAssertEqual(quads.count, 1)
        XCTAssertLessThan(errs[0], 3.0)
    }

    func testPageInCornerOnWhiteLid() {
        let (_, quads, errs, _) = runScene("page-corner-white-lid")
        XCTAssertEqual(quads.count, 1)
        XCTAssertLessThan(errs[0], 3.0)
    }

    func testFullResolutionPage() {
        let (_, quads, errs, ms) = runScene("page-300dpi")
        XCTAssertEqual(quads.count, 1)
        XCTAssertLessThan(errs[0], 4.0)
        print("300 dpi detection: \(Int(ms)) ms")
    }

    func testEmptyBedFindsNothing() {
        let (_, quads, _, _) = runScene("empty-bed-fibre")
        XCTAssertTrue(quads.isEmpty, "found \(quads)")
    }

    func testPerspectiveCorrectSize() {
        let sc = Synthetic.scenes().first { $0.name == "page-rotated" }!
        let img = Synthetic.render(sc)
        var o = FlatbedDetect.Options(); o.method = .fallbackOnly
        guard let q = FlatbedDetect.detectBest(img, options: o), let out = FlatbedDetect.perspectiveCorrect(img, q) else { return XCTFail("no quad") }
        // Output size ≈ the true page's longest top/bottom and left/right sides (1000×1400 nominal plus perspective jitter).
        let t = Synthetic.truth(sc.objects[0], sc)
        func d(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }
        let wantW = max(d(t[0], t[1]), d(t[3], t[2])), wantH = max(d(t[0], t[3]), d(t[1], t[2]))
        XCTAssertEqual(Double(out.width), wantW, accuracy: wantW * 0.02)
        XCTAssertEqual(Double(out.height), wantH, accuracy: wantH * 0.02)
        Synthetic.save(out, Synthetic.evidenceDir().appendingPathComponent("page-rotated-corrected.png"))
    }

    func testSnapMapFindsCornersAndEdges() {
        let sc = Synthetic.scenes().first { $0.name == "page-rotated" }!
        let img = Synthetic.render(sc)
        guard let map = SnapMap(image: img) else { return XCTFail("no map") }
        let t = Synthetic.truth(sc.objects[0], sc)
        // 12 px off the true top-right corner → snaps back to within 3 px.
        let off = CGPoint(x: (t[1].x - 9) / CGFloat(sc.w), y: 1 - (t[1].y + 8) / CGFloat(sc.h))
        let s = map.snap(off, radius: 20)
        XCTAssertNotNil(s)
        if let s {
            let p = CGPoint(x: s.point.x * CGFloat(sc.w), y: (1 - s.point.y) * CGFloat(sc.h))
            XCTAssertLessThan(hypot(p.x - t[1].x, p.y - t[1].y), 4, "snap kind \(s.kind)")
        }
        // Midway along the left edge, 6 px inside → snaps onto the edge (within 2.5 px of the true line).
        let mid = CGPoint(x: (t[0].x + t[3].x) / 2 + 6, y: (t[0].y + t[3].y) / 2)
        let e = map.snap(CGPoint(x: mid.x / CGFloat(sc.w), y: 1 - mid.y / CGFloat(sc.h)), radius: 15)
        XCTAssertEqual(e?.kind, .edge)
        if let e {
            let p = CGPoint(x: e.point.x * CGFloat(sc.w), y: (1 - e.point.y) * CGFloat(sc.h))
            let l = Geometry.Line(through: t[0], t[3])
            XCTAssertLessThan(abs(l.distance(Double(p.x), Double(p.y))), 2.5)
        }
        // Query speed: 10 000 snaps.
        let t0 = Date()
        for i in 0..<10_000 { _ = map.snap(CGPoint(x: Double(i % 100) / 100, y: Double(i / 100) / 100), radius: 20) }
        // Loose bound: the machine may be busy (OCR, other builds); a real regression is far slower.
        XCTAssertLessThan(Date().timeIntervalSince(t0), 10.0)
    }

    /// Not a pass/fail test of Vision (it fails intermittently on this Mac): records its corner errors next to the
    /// fallback's in results.tsv for comparison, and skips when Vision is unavailable.
    func testVisionComparison() throws {
        try VisionProbe.skipUnlessAvailable()
        var lines = ""
        for sc in Synthetic.scenes() where sc.w <= 1275 {
            let img = Synthetic.render(sc)
            let t0 = Date()
            let quads: [FlatbedQuad]
            do { quads = try FlatbedDetect.visionQuads(img) } catch { throw XCTSkip("Vision unavailable: \(error)") }
            let ms = Date().timeIntervalSince(t0) * 1000
            let errs = sc.objects.isEmpty ? [] : errors(sc, quads)
            lines += "VISION \(sc.name)\tobjects=\(sc.objects.count)\tfound=\(quads.count)\tmaxCornerErrPx=" +
                errs.map { $0.isFinite ? String(format: "%.2f", $0) : "miss" }.joined(separator: ",") + String(format: "\tms=%.0f\n", ms)
        }
        let log = Synthetic.evidenceDir().appendingPathComponent("results.tsv")
        if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(lines.data(using: .utf8)!); try? h.close() }
        print(lines)
    }

    func testQuadOrdering() {
        let q = FlatbedQuad(points: [CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0.1, y: 0.9), CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.9)])
        XCTAssertEqual(q.topLeft, CGPoint(x: 0.1, y: 0.9))
        XCTAssertEqual(q.topRight, CGPoint(x: 0.9, y: 0.9))
        XCTAssertEqual(q.bottomRight, CGPoint(x: 0.9, y: 0.1))
        XCTAssertEqual(q.bottomLeft, CGPoint(x: 0.1, y: 0.1))
        XCTAssertTrue(q.isConvex)
    }
}
