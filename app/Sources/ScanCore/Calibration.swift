import CoreGraphics
import Foundation

/// Software white calibration (shading correction). SANE's calibration for the DR-C225 is poor: in colour mode
/// white paper reads ~146/255, columns vary ±18 % (vertical stripes) and the back sensor has a colour cast.
/// Scanning one clean white sheet gives, for each sensor column and channel, the level of "white"; every later
/// frame is multiplied by target/white for its column. Front and back sensors are calibrated separately.
public struct CalibrationProfile: Codable, Sendable {
    /// [side][channel][column] mean level of white paper (0...255) at `width` columns.
    public var levels: [[[Float]]]
    public var width: Int
    public var date: Date

    /// At least one side, and on every side at least one channel, all with a level for every column. A file that
    /// was damaged or edited by hand can decode and still be unusable; applying it would trap on every scan.
    public var isUsable: Bool {
        !levels.isEmpty && levels.allSatisfy { side in !side.isEmpty && side.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isFinite) } }
    }
}

public enum Calibration {
    public static var enabled = true
    static let target: Float = 243

    static var url: URL {
        AppPaths.support.appendingPathComponent("calibration.json")
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: CalibrationProfile]?

    public static func all() -> [String: CalibrationProfile] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache { return c }
        let p = ((try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: CalibrationProfile].self, from: $0) } ?? [:])
            .filter { $0.value.isUsable }
        cache = p
        return p
    }

    public static func profile(for mode: ColorMode) -> CalibrationProfile? {
        all()[mode == .color ? "Color" : "Gray"]   // lineart is scanned as grey internally? keep grey profile
    }

    public static func save(_ p: CalibrationProfile, for mode: ColorMode) {
        var a = all()
        a[mode == .color ? "Color" : "Gray"] = p
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(a) { try? d.write(to: url, options: .atomic) }
        lock.lock(); cache = a; lock.unlock()
    }

    public static func remove(for mode: ColorMode) {
        var a = all(); a[mode == .color ? "Color" : "Gray"] = nil
        if let d = try? JSONEncoder().encode(a) { try? d.write(to: url, options: .atomic) }
        lock.lock(); cache = a; lock.unlock()
    }

    // MARK: Pixels

    /// Unpacks any CGImage into 8-bit RGB or gray rows.
    static func pixels(_ img: CGImage, gray: Bool) -> (buf: [UInt8], bpp: Int)? {
        let w = img.width, h = img.height, bpp = gray ? 1 : 4
        var buf = [UInt8](repeating: 0, count: w * h * bpp)
        let cs = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        let info = gray ? 0 : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * bpp, space: cs, bitmapInfo: info)
        else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (buf, bpp)
    }

    static func image(_ buf: [UInt8], w: Int, h: Int, gray: Bool) -> CGImage? {
        let bpp = gray ? 1 : 4
        let cs = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        let info = gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let provider = CGDataProvider(data: Data(buf) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8 * bpp, bytesPerRow: w * bpp, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Column levels of a white-sheet frame: per channel, the median over the middle 60 % of rows.
    public static func measure(_ img: CGImage) -> [[Float]]? {
        let gray = img.colorSpace?.model == .monochrome
        guard let (buf, bpp) = pixels(img, gray: gray) else { return nil }
        let w = img.width, h = img.height, ch = gray ? 1 : 3
        let rows = Array(stride(from: h / 5, to: h * 4 / 5, by: max(1, h / 300)))
        guard !rows.isEmpty, w > 0 else { return nil }   // a frame of one or two rows has no middle to measure
        var out = [[Float]](repeating: [Float](repeating: 0, count: w), count: ch)
        var col = [UInt8](repeating: 0, count: rows.count)
        for c in 0..<ch {
            for x in 0..<w {
                for (k, y) in rows.enumerated() { col[k] = buf[(y * w + x) * bpp + c] }
                col.sort()
                out[c][x] = Float(col[col.count / 2])
            }
        }
        // Columns not covered by paper (narrower sheet) read the darker backing: replace them by the nearest paper column.
        for c in 0..<ch {
            let med = out[c].sorted()[w / 2]
            let ok = out[c].map { $0 > med * 0.8 }
            guard let first = ok.firstIndex(of: true), let last = ok.lastIndex(of: true) else { continue }
            for x in 0..<first { out[c][x] = out[c][first] }
            for x in (last + 1)..<w { out[c][x] = out[c][last] }
        }
        return out
    }

    /// Builds and stores a profile from the front (and optional back) frames of a white sheet.
    @discardableResult
    public static func calibrate(front: CGImage, back: CGImage?, mode: ColorMode) -> CalibrationProfile? {
        guard let f = measure(front) else { return nil }
        let b = back.flatMap(measure) ?? f
        let p = CalibrationProfile(levels: [f, b], width: front.width, date: Date())
        save(p, for: mode)
        return p
    }

    /// Applies the shading correction for `side` to a raw frame.
    public static func apply(_ img: CGImage, side: Int, profile p: CalibrationProfile) -> CGImage {
        let gray = img.colorSpace?.model == .monochrome
        let ch = gray ? 1 : 3
        guard p.isUsable else { return img }
        let levels = p.levels[max(0, min(side, p.levels.count - 1))]
        guard levels.count >= ch, let unpacked = pixels(img, gray: gray) else { return img }
        var dst = unpacked.buf
        let bpp = unpacked.bpp
        let w = img.width, h = img.height
        // Per-column gain table (resampled to this frame's width), as a 256-entry LUT per column and channel.
        var lut = [UInt8](repeating: 0, count: w * ch * 256)
        for c in 0..<ch {
            let lv = levels[c], n = lv.count
            for x in 0..<w {
                let pos = (Float(x) + 0.5) / Float(w) * Float(n) - 0.5
                let i0 = max(0, min(n - 1, Int(pos.rounded(.down)))), i1 = min(n - 1, i0 + 1)
                let t = max(0, min(1, pos - Float(i0)))
                let white = max(40, lv[i0] * (1 - t) + lv[i1] * t)
                let gain = min(3.0, max(1.0, target / white))   // only brighten: a saturated (already white) profile changes nothing
                let base = (x * ch + c) * 256
                for v in 0..<256 { lut[base + v] = UInt8(min(255, Float(v) * gain + 0.5)) }
            }
        }
        dst.withUnsafeMutableBufferPointer { d in
            lut.withUnsafeBufferPointer { L in
                for y in 0..<h {
                    let row = y * w * bpp
                    for x in 0..<w {
                        let o = row + x * bpp
                        for c in 0..<ch { d[o + c] = L[(x * ch + c) * 256 + Int(d[o + c])] }
                    }
                }
            }
        }
        return image(dst, w: w, h: h, gray: gray) ?? img
    }

    public static func apply(_ f: ScanFrame, mode: ColorMode) -> ScanFrame {
        guard enabled, let p = profile(for: mode) else { return f }
        return ScanFrame(image: apply(f.image, side: f.side, profile: p), side: f.side, dpi: f.dpi)
    }
}
