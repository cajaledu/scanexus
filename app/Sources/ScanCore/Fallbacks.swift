import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Orientation and OCR without Apple Vision, using the Tesseract command-line tool when it is installed
/// (Homebrew: tesseract with osd, eng, spa). Used only when Vision fails, so scans stay upright and searchable.
public enum Tesseract {
    public static var executable: String? {
        ["/opt/homebrew/bin/tesseract", "/usr/local/bin/tesseract"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    public static var available: Bool { executable != nil }

    /// Writes a grey PNG (long side ≤ maxSide) to a temp file.
    static func tempPNG(_ img: CGImage, maxSide: Int) -> URL? {
        guard let small = PageProcessor.downscale(img, maxSide: maxSide, gray: true) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drscan-\(UUID().uuidString).png")
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, small, [kCGImagePropertyDPIWidth: 150, kCGImagePropertyDPIHeight: 150] as CFDictionary)
        return CGImageDestinationFinalize(d) ? url : nil
    }

    static func run(_ args: [String]) -> String? {
        guard let exe = executable else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"; env["OMP_THREAD_LIMIT"] = "2"
        p.environment = env
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    /// Clockwise degrees to make the page upright (0/90/180/270), or nil if Tesseract isn't confident.
    public static func orientation(_ img: CGImage) -> Int? {
        guard let url = tempPNG(img, maxSide: 1700) else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let out = run([url.path, "-", "--psm", "0"]) else { return nil }
        var rotate: Int?, conf = 0.0
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            if parts[0] == "Rotate" { rotate = Int(parts[1]) }
            if parts[0] == "Orientation confidence" { conf = Double(parts[1]) ?? 0 }
        }
        // Confident answer: trust it.
        if let r = rotate, conf >= 6 { return ((r % 360) + 360) % 360 }
        // Weak answer (handwriting, small slips): settle the axis Tesseract suggests by reading the page both ways
        // (r and r+180) and keeping the one with clearly more confidently recognised words. A two-way choice on the
        // suggested axis is far more reliable than a four-way guess (tested on the flatbed receipts).
        if let r0 = rotate, conf >= 0.3 {
            let r = ((r0 % 360) + 360) % 360, opp = (r + 180) % 360
            let a = readingScore(img, rotated: r), b = readingScore(img, rotated: opp)
            if a >= 10 && a > b * 1.5 { return r }
            if b >= 10 && b > a * 1.5 { return opp }
        }
        return nil
    }

    /// Letters in confidently recognised words (conf ≥ 60, 3+ letters) after rotating the page `rotated` degrees.
    static func readingScore(_ img: CGImage, rotated deg: Int) -> Double {
        guard let r = deg == 0 ? img : PageProcessor.rotate(img, degrees: deg),
              let url = tempPNG(r, maxSide: 1600), let tsv = run([url.path, "-", "-l", "spa+eng", "--psm", "3", "tsv"]) else { return 0 }
        try? FileManager.default.removeItem(at: url)
        var score = 0.0
        for row in tsv.split(separator: "\n").dropFirst() {
            let c = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard c.count >= 12, c[0] == "5", let conf = Double(c[10]), conf >= 60 else { continue }
            let letters = c[11].filter(\.isLetter).count
            if letters >= 3 { score += Double(letters) * conf / 100 }
        }
        return score
    }

    /// Text lines with normalised boxes (origin bottom-left), for the searchable PDF layer.
    public static func lines(_ img: CGImage, languages: [String]) -> [TextLine] {
        let maxSide = 2400
        guard let url = tempPNG(img, maxSide: maxSide) else { return [] }
        defer { try? FileManager.default.removeItem(at: url) }
        let langs = languages.compactMap { $0.hasPrefix("es") ? "spa" : ($0.hasPrefix("en") ? "eng" : nil) }
        let l = langs.isEmpty ? "eng" : Array(Set(langs)).sorted().joined(separator: "+")
        guard let tsv = run([url.path, "-", "-l", l, "--psm", "3", "tsv"]) else { return [] }
        let scale = min(1.0, Double(maxSide) / Double(max(img.width, img.height)))
        let W = Double(img.width) * scale, H = Double(img.height) * scale
        struct Acc { var words: [String] = []; var x0 = Double.infinity, y0 = Double.infinity, x1 = 0.0, y1 = 0.0 }
        var groups: [String: Acc] = [:]; var order: [String] = []
        for row in tsv.split(separator: "\n").dropFirst() {
            let c = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard c.count >= 12, c[0] == "5", let conf = Double(c[10]), conf >= 40 else { continue }
            let word = c[11].trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty, let x = Double(c[6]), let y = Double(c[7]), let w = Double(c[8]), let h = Double(c[9]) else { continue }
            let key = "\(c[2])-\(c[3])-\(c[4])"
            if groups[key] == nil { groups[key] = Acc(); order.append(key) }
            groups[key]!.words.append(word)
            groups[key]!.x0 = min(groups[key]!.x0, x); groups[key]!.y0 = min(groups[key]!.y0, y)
            groups[key]!.x1 = max(groups[key]!.x1, x + w); groups[key]!.y1 = max(groups[key]!.y1, y + h)
        }
        return order.compactMap { k in
            guard let a = groups[k], a.x1 > a.x0 else { return nil }
            return TextLine(text: a.words.joined(separator: " "), x: a.x0 / W, y: 1 - a.y1 / H, w: (a.x1 - a.x0) / W, h: (a.y1 - a.y0) / H)
        }
    }
}

/// Deskew by projection profile: the angle at which the rows of ink are sharpest. No Vision needed.
public enum ProjectionDeskew {
    /// Degrees the text rises to the right (same convention as PageProcessor.textSkewDegrees), 0 if unsure.
    public static func skewDegrees(_ img: CGImage) -> Double {
        let flat = Enhance.render(Enhance.flatten(CIImage(cgImage: img)), gray: true) ?? img
        let w = 900, h = max(8, Int(Double(flat.height) / Double(flat.width) * 900))
        var px = [UInt8](repeating: 255, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return 0 }
        ctx.draw(flat, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Ink points (memory row 0 = top), skipping a 4% border.
        var pts: [(Double, Double)] = []
        let mx = w * 4 / 100, my = h * 4 / 100
        for y in my..<(h - my) { for x in mx..<(w - mx) where px[y * w + x] < 140 { pts.append((Double(x), Double(y))) } }
        guard pts.count > 400 else { return 0 }
        if pts.count > 60000 { pts = stride(from: 0, to: pts.count, by: pts.count / 60000 + 1).map { pts[$0] } }
        func score(_ deg: Double) -> Double {
            let a = deg * .pi / 180, s = sin(a), c = cos(a)
            var bins = [Int](repeating: 0, count: h * 2 + 2)
            for (x, y) in pts {
                let r = Int(y * c + x * s) + h / 2
                if r >= 0 && r < bins.count { bins[r] += 1 }
            }
            return bins.reduce(0.0) { $0 + Double($1 * $1) }
        }
        var best = 0.0, bestScore = score(0)
        let base = bestScore
        for d in stride(from: -8.0, through: 8.0, by: 0.25) where d != 0 {
            let sc = score(d); if sc > bestScore { bestScore = sc; best = d }
        }
        for d in stride(from: best - 0.25, through: best + 0.25, by: 0.05) {
            let sc = score(d); if sc > bestScore { bestScore = sc; best = d }
        }
        // Require a clear gain over 0° so blank-ish or photo pages are left alone.
        return bestScore > base * 1.03 ? best : 0
    }
}
