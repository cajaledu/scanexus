import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

/// Optional per-stage timing (FOLIO_TIMING=1), printed to stderr; used to profile long pages.
final class StageTimer {
    let on = ProcessInfo.processInfo.environment["FOLIO_TIMING"] != nil
    let label: String; var last = Date(); let start = Date(); var parts: [String] = []
    init(_ label: String) { self.label = label }
    func mark(_ name: String) { guard on else { return }; parts.append(String(format: "%@ %.1fs", name, Date().timeIntervalSince(last))); last = Date() }
    func done() { guard on else { return }; FileHandle.standardError.write("timing \(label): \(parts.joined(separator: ", ")) | total \(String(format: "%.1fs", Date().timeIntervalSince(start)))\n".data(using: .utf8)!) }
}

public struct TextLine: Sendable, Codable {
    public let text: String
    /// Normalized bounding box, origin bottom-left (Vision/PDF convention), relative to the final (rotated) page.
    public let x, y, w, h: Double
}

public struct ScannedPage: Sendable, Identifiable {
    public let id = UUID()
    public var image: CGImage
    public var dpi: Int
    public var side: Int
    public var rotation: Int          // degrees clockwise applied (0/90/180/270)
    public var text: [TextLine]
    public var inkCoverage: Double    // fraction of dark pixels, 0...1
    public var isBlank: Bool
    /// Physical sheet index within the batch (front and back share it).
    public var sheet: Int = 0
    /// Diagnostics shown in Quick Look (ink coverage, OCR letters, rotation, blank decision).
    public var info: String = ""
    /// The crop used on the (turned) frame, normalized TL TR BR BL; lets the back of a sheet reuse its front's position.
    public var cropQuad: [CGPoint]?
    // Editing after the scan (no rescanning): the page before enhancement (cropped and straightened, NOT yet turned:
    // `rotation` is applied when the page is rendered, so turning a page by hand survives a change of effect), the
    // original frame as JPEG (to re-crop), what was applied, and an extra free tilt.
    // The base is kept compressed: a batch must not hold two full bitmaps for every page.
    public var baseData: Data?
    public var original: Data?
    /// True for a page that looked blank when it arrived: enhancement, text recognition and auto-rotation were
    /// skipped. `PageProcessor.finish` does them if the user includes the page after all.
    public var unfinished = false
    public var kind: ScanKind = .document
    public var appliedDoc: DocEnhance = .none
    public var appliedPhoto = PhotoEnhance()
    public var tilt: Double = 0
    /// Details read from this page's document for the name builder (set on the first page of a file).
    public var details: DocDetails?
    public init(image: CGImage, dpi: Int, side: Int, rotation: Int = 0, text: [TextLine] = [], inkCoverage: Double = 1, isBlank: Bool = false) {
        self.image = image; self.dpi = dpi; self.side = side; self.rotation = rotation
        self.text = text; self.inkCoverage = inkCoverage; self.isBlank = isBlank
    }
}

public enum PageProcessor {
    public static var ocrLanguages = ["es-ES", "en-US"]

    /// JPEG quality of the stored base (the page before enhancement).
    static let baseQuality = 0.92

    /// Full per-page pipeline. Document: crop → blank check → enhancement → OCR (+ text orientation).
    /// Photo: crop → face orientation → photo enhancement (no blank logic, no OCR).
    /// Vision reads text in any orientation and returns observations in reading order, so the page orientation
    /// is inferred from the reading-order geometry; boxes are then mapped to the rotated page.
    /// `imported` and `flatbed` frames carry no scanner padding and are never trimmed.
    public static func process(_ frame: ScanFrame, settings s: ScanSettings, pairHint: [CGPoint]? = nil, imported: Bool = false,
                               flatbed: Bool = false, control: OCRControl = .none) -> ScannedPage {
        var cropped: CGImage?
        var original: Data?
        var p = processCore(frame, settings: s, pairHint: pairHint, trimPadding: !(imported || flatbed), imported: imported,
                            control: control, cropped: &cropped, original: &original)
        p.original = original
        if let c = cropped { p.baseData = jpegData(c, quality: baseQuality) }
        p.kind = s.kind
        // A page left unfinished has no effect applied yet: saying otherwise made the effect picker do nothing.
        if !p.unfinished { p.appliedDoc = s.docEnhance; p.appliedPhoto = s.photo }
        return p
    }

    static func processCore(_ frame: ScanFrame, settings s: ScanSettings, pairHint: [CGPoint]?, trimPadding: Bool, imported: Bool,
                            control: OCRControl, cropped croppedOut: inout CGImage?, original originalOut: inout Data?) -> ScannedPage {
        let tm = StageTimer("\(frame.image.width)x\(frame.image.height)")
        defer { tm.done() }
        var page = ScannedPage(image: trimPadding ? trimScannerPadding(frame.image) : frame.image, dpi: frame.dpi, side: frame.side)
        tm.mark("trim")
        // The scanner reads pages bottom edge first: turn every frame to the way the pages were loaded before anything
        // else, so orientation is right even without OCR. Auto-rotate then only fixes pages that were put in differently.
        if s.feed.baseRotation != 0, let r = rotate(page.image, degrees: s.feed.baseRotation) { page.image = r }
        tm.mark("rotate")
        originalOut = jpegData(page.image, quality: 0.85)
        tm.mark("jpeg")
        var deskewNote = ""
        if s.autoCrop, let c = cropToDocumentWithQuad(page.image, pairHint: frame.side == 1 ? pairHint : nil) {
            page.image = c.image
            page.cropQuad = c.quad
        } else if s.autoCrop && s.deskew && s.kind == .document && paperSpansFullWidth(page.image) {
            // Full-width page (not cropped): straighten small tilts using the slope of the text lines.
            let a = ProjectionDeskew.skewDegrees(page.image)
            if abs(a) >= 0.15 && abs(a) <= 10, let r = rotateSmall(page.image, degrees: a) {
                page.image = r; deskewNote = String(format: " · deskew %.2f°", a)
            }
        }
        tm.mark("crop")
        page.inkCoverage = inkCoverage(page.image)
        croppedOut = page.image
        if s.kind == .photo {
            page.isBlank = page.inkCoverage < 0.002 && s.skipBlankPages   // only truly empty frames (photo backs)
            if page.isBlank { page.unfinished = true; return page }
            finishPhoto(&page, cropped: page.image, settings: s)
            return page
        }
        // Conservative by design (Carlos: never risk hiding a back with real content). Ink is measured relative to the
        // paper, so show-through and colour casts don't count. Measured on real scans: show-through-only backs ≤ 0.0011,
        // backs with handwriting or stamps ≥ 0.0027. Only clearly empty pages are marked blank (and only unselected).
        page.isBlank = page.inkCoverage < 0.0015
        page.info = String(format: "ink %.4f", page.inkCoverage) + deskewNote + (page.isBlank ? " · blank" : "")
        tm.mark("ink")
        if page.isBlank && s.skipBlankPages { page.unfinished = true; return page }
        finishDocument(&page, cropped: page.image, settings: s, imported: imported, control: control)
        tm.mark("finish")
        return page
    }

    /// Finishes a page that was left as it arrived because it looked blank (see `ScannedPage.unfinished`): the user
    /// included it, so it gets the enhancement, the text and the rotation every other page has.
    public static func finish(_ p: ScannedPage, settings s: ScanSettings, imported: Bool = false, control: OCRControl = .none) -> ScannedPage {
        guard p.unfinished else { return p }
        var out = p
        let cropped = baseImage(p) ?? p.image
        out.image = cropped; out.rotation = 0; out.text = []; out.tilt = 0
        if p.kind == .photo {
            finishPhoto(&out, cropped: cropped, settings: s); out.appliedPhoto = s.photo
        } else {
            finishDocument(&out, cropped: cropped, settings: s, imported: imported, control: control); out.appliedDoc = s.docEnhance
        }
        out.unfinished = false
        return out
    }

    static func finishPhoto(_ page: inout ScannedPage, cropped: CGImage, settings s: ScanSettings) {
        var img = Enhance.photo(cropped, s.photo)
        if s.autoRotate {
            let deg = Enhance.photoRotation(cropped)
            if deg != 0, let r = rotate(img, degrees: deg) { img = r; page.rotation = deg }
        }
        page.image = img
    }

    /// Enhancement, text recognition and text-based rotation of a cropped document page.
    static func finishDocument(_ page: inout ScannedPage, cropped: CGImage, settings s: ScanSettings, imported: Bool, control: OCRControl) {
        page.image = Enhance.document(cropped, s.docEnhance)
        guard s.ocr || s.autoRotate else { return }
        // OCR and orientation read the cleaned grey page (best for Vision, even when the output is pure B&W).
        var textSource = s.docEnhance == .clean ? page.image : Enhance.document(cropped, .clean)
        // Imported photos are often 12 MP or more: read text on a copy of at most 2600 px (Vision boxes are
        // normalized, so they still fit the full page; Tesseract is several times faster).
        if imported, max(textSource.width, textSource.height) > 2600, let small = downscale(textSource, maxSide: 2600, gray: false) {
            textSource = small
        }
        var result = recognizePageResult(textSource, languages: s.ocrLanguages, control: control)
        if result.lines.isEmpty && result.error == nil && page.inkCoverage > 0.01 && !isTall(textSource) {
            // A page with real ink but no text read: retry once (Vision occasionally returns nothing on a first call).
            result = recognizeResult(textSource, fast: false, languages: s.ocrLanguages)
        }
        // Whether Vision failed is decided by THIS page's result, not by whatever another page saw at the same time.
        if (result.error != nil || ProcessInfo.processInfo.environment["DRSCAN_FORCE_TESSERACT"] != nil) && Tesseract.available {
            // Apple Vision is failing on this Mac: use Tesseract for orientation and for the searchable text layer.
            let tdeg = s.autoRotate ? Tesseract.orientation(textSource) : 0
            let deg = tdeg ?? 0
            if tdeg == nil { page.info += " · orientation unsure" }
            if deg != 0, let r = rotate(page.image, degrees: deg) { page.image = r; page.rotation = deg }
            if s.ocr {
                let src = deg == 0 ? textSource : (rotate(textSource, degrees: deg) ?? page.image)
                page.text = Tesseract.lines(src, languages: s.ocrLanguages)
            }
            page.info += " · Vision unavailable, used Tesseract"
            return
        }
        var lines = result.lines
        if s.autoRotate {
            let deg = result.rotationHint ?? inferRotation(lines)
            if deg != 0, let r = rotate(page.image, degrees: deg) {
                page.image = r; page.rotation = deg
                lines = lines.map { transform($0, degrees: deg) }
            }
        }
        if s.ocr { page.text = lines }
        if result.error != nil { page.info += " · OCR unavailable" }
    }

    /// Clockwise degrees needed to make the page upright, from reading-order geometry (0 if undecidable).
    public static func inferRotation(_ lines: [TextLine]) -> Int { rotationEvidence(lines).degrees }

    /// The same, saying whether the text was enough to decide (0° can mean "upright" or "can't tell").
    static func rotationEvidence(_ lines: [TextLine]) -> (degrees: Int, decided: Bool) {
        let ls = lines.filter { $0.text.filter(\.isLetter).count >= 3 }
        guard ls.count >= 3 else { return (0, false) }
        let vertical = ls.filter { $0.h > $0.w * 1.3 }.count * 2 > ls.count
        // Pairwise trend of the line position along the reading direction, weighted by text length.
        var inc = 0.0, dec = 0.0
        for i in 0..<ls.count { for j in (i + 1)..<ls.count {
            let a = vertical ? ls[i].x + ls[i].w / 2 : ls[i].y + ls[i].h / 2
            let b = vertical ? ls[j].x + ls[j].w / 2 : ls[j].y + ls[j].h / 2
            guard abs(a - b) > 0.005 else { continue }
            let wgt = Double(min(ls[i].text.count, ls[j].text.count))
            if b > a { inc += wgt } else { dec += wgt }
        } }
        let total = inc + dec
        guard total > 0 else { return (0, false) }
        if vertical {
            if inc / total > 0.65 { return (90, true) }    // reading order goes left→right: page top is at the left
            if dec / total > 0.65 { return (270, true) }   // page top is at the right
            return (0, false)
        }
        if inc / total > 0.65 { return (180, true) }       // reading order goes bottom→top: upside down
        return (0, dec / total > 0.65)
    }

    /// Maps a normalized box (origin bottom-left) through a clockwise page rotation.
    public static func transform(_ l: TextLine, degrees: Int) -> TextLine {
        switch degrees {
        case 90:  return TextLine(text: l.text, x: l.y, y: 1 - l.x - l.w, w: l.h, h: l.w)
        case 180: return TextLine(text: l.text, x: 1 - l.x - l.w, y: 1 - l.y - l.h, w: l.w, h: l.h)
        case 270: return TextLine(text: l.text, x: 1 - l.y - l.h, y: l.x, w: l.h, h: l.w)
        default:  return l
        }
    }

    /// Loads the Vision text model in the background so the first real page is fast.
    public static func warmUp() {
        guard let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0), let img = ctx.makeImage() else { return }
        _ = recognize(img, fast: false)
    }

    // MARK: Crop & straighten

    /// Finds the paper on the scanner background (Vision document segmentation) and returns it
    /// perspective-corrected: cropped tight and de-skewed (any angle). Returns nil if no clear document
    /// is found or it already fills the frame.
    public static func cropToDocument(_ img: CGImage) -> CGImage? { cropToDocumentWithQuad(img)?.image }

    /// Crop + the quad used (normalized, origin bottom-left, order TL TR BR BL).
    public static func cropToDocumentWithQuad(_ img: CGImage, pairHint: [CGPoint]? = nil) -> (image: CGImage, quad: [CGPoint])? {
        // A page as wide as the scanner (Letter/A4) has no backing at its sides: never warp it.
        if paperSpansFullWidth(img) { return nil }
        var candidates = [backingModelQuad(img)].compactMap({ $0 }) + candidateQuads(img)
        // Back of a duplex sheet: it sits in the mirror position of its front. Faint backs (paper barely differs from
        // the backing) are hard to detect on their own, so use the mirrored front unless our own quad agrees with it.
        if let h = pairHint, h.count == 4 {
            let hint: Quad = (h[0], h[1], h[2], h[3])
            if let own = candidates.first, abs(quadArea(own) / max(quadArea(hint), 1e-6) - 1) < 0.15 {
                candidates = [own]
            } else {
                candidates = [hint]
            }
        }
        for quad in candidates {
            if let out = perspectiveCorrect(img, quad), out.width <= Int(Double(img.width) * 1.02),
               out.height <= Int(Double(img.height) * 1.02), out.width > 150, out.height > 150 {
                return (out, [quad.tl, quad.tr, quad.br, quad.bl])
            }
        }
        return nil
    }

    static func quadArea(_ q: Quad) -> Double {
        let p = [q.tl, q.tr, q.br, q.bl]
        var a = 0.0
        for i in 0..<4 { let u = p[i], v = p[(i + 1) % 4]; a += Double(u.x * v.y - v.x * u.y) }
        return abs(a) / 2
    }

    /// The front's quad mirrored left↔right, as the hint for the back of the same sheet (corner order preserved).
    public static func mirroredForBack(_ q: [CGPoint]) -> [CGPoint] {
        guard q.count == 4 else { return q }
        let m = q.map { CGPoint(x: 1 - $0.x, y: $0.y) }
        // Mirroring swaps left and right: TL'=mirror(TR), TR'=mirror(TL), BR'=mirror(BL), BL'=mirror(BR).
        return [m[1], m[0], m[3], m[2]]
    }

    typealias Quad = (tl: CGPoint, tr: CGPoint, br: CGPoint, bl: CGPoint)

    /// The ADF backing is perfectly uniform down each column. If the columns near BOTH side edges are not
    /// (measured: backing 1.00 vs paper 0.16–0.75 share of pixels at the column's mode), paper covers the full width.
    public static func paperSpansFullWidth(_ img: CGImage) -> Bool {
        // Read real pixel columns at full resolution (resampling blends neighbouring columns and adds variance).
        guard let (px, _) = Calibration.pixels(img, gray: true) else { return false }
        let w = img.width, h = img.height
        let rows = Array(stride(from: 0, to: h, by: max(1, h / 800)))
        func uniform(_ x: Int) -> Double {
            var hist = [Int](repeating: 0, count: 256)
            for y in rows { hist[Int(px[y * w + x])] += 1 }
            let m = hist.indices.max { hist[$0] < hist[$1] }!
            var n = 0
            for d in -3...3 where m + d >= 0 && m + d < 256 { n += hist[m + d] }
            return Double(n) / Double(rows.count)
        }
        let lx = [0.012, 0.02, 0.03].map { Int(Double(w) * $0) }, rx = [0.97, 0.98, 0.988].map { Int(Double(w) * $0) }
        let left = lx.map(uniform).max()!, right = rx.map(uniform).max()!
        if ProcessInfo.processInfo.environment["DRSCAN_DEBUG"] != nil {
            FileHandle.standardError.write("fullWidth? left=\(left) right=\(right)\n".data(using: .utf8)!)
        }
        return left < 0.7 && right < 0.7   // measured: backing 0.89–0.94, full pages 0.21–0.45
    }

    /// Document segmentation first, then classic rectangle detection as a fallback.
    static func candidateQuads(_ img: CGImage) -> [Quad] {
        var out: [Quad] = []
        let seg = VNDetectDocumentSegmentationRequest()
        let rect = VNDetectRectanglesRequest()
        rect.maximumObservations = 3
        rect.minimumAspectRatio = 0.1
        rect.maximumAspectRatio = 1.0
        rect.minimumSize = 0.15
        rect.quadratureTolerance = 25
        rect.minimumConfidence = 0.4
        try? VNImageRequestHandler(cgImage: img, orientation: .up).perform([seg, rect])
        let obs: [VNRectangleObservation] = (seg.results ?? []).filter { $0.confidence > 0.5 }
            + (rect.results ?? []).sorted { area($0) > area($1) }
        for o in obs {
            let q: Quad = (o.topLeft, o.topRight, o.bottomRight, o.bottomLeft)
            let a = area(o)
            guard a > 0.02, a < 0.94, isConvexAndRectangular(q, img) else { continue }
            out.append(q)
        }
        return out
    }

    /// ADF-specific paper detector. The scanner's backing is constant down each column (vertical stripes come from
    /// per-pixel sensor differences), so the background of a column is its most frequent value. Paper and ink are
    /// whatever deviates from it. The minimum-area rotated rectangle around the paper gives the crop quad.
    static func backingModelQuad(_ img: CGImage) -> Quad? {
        let w = 500, h = max(8, Int(Double(img.height) / Double(img.width) * 500))
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))   // memory row 0 = top of image
        // Per-column background = histogram mode.
        var bg = [Int](repeating: 0, count: w)
        var hist = [Int](repeating: 0, count: 256)
        for x in 0..<w {
            for i in 0..<256 { hist[i] = 0 }
            for y in 0..<h { hist[Int(px[y * w + x])] += 1 }
            var m = 0
            for i in 1..<256 where hist[i] > hist[m] { m = i }
            bg[x] = m
        }
        // A page that runs the whole length of the frame (long receipts: the scan stops where the paper ends) covers
        // its columns top to bottom, so their most frequent value is the PAPER, not the backing; the paper then
        // vanishes from the mask and the crop cuts it. The frame edges are always backing (full-width pages never get
        // here), so estimate the backing level there and replace any column whose mode is far from it by the backing
        // interpolated from the nearest backing columns.
        let edge = max(4, w / 40)
        let edgeModes = (Array(bg[0..<edge]) + Array(bg[(w - edge)..<w])).sorted()
        let backing = edgeModes[edgeModes.count / 2]
        let spread = max(6, edgeModes[edgeModes.count * 9 / 10] - edgeModes[edgeModes.count / 10])
        let isBacking = bg.map { abs($0 - backing) <= spread + 12 }
        var fixed = bg
        for x in 0..<w where !isBacking[x] {
            var l = x - 1; while l >= 0 && !isBacking[l] { l -= 1 }
            var r = x + 1; while r < w && !isBacking[r] { r += 1 }
            let lv = l >= 0 ? bg[l] : backing, rv = r < w ? bg[r] : backing
            let t = (l >= 0 && r < w) ? Double(x - l) / Double(r - l) : 0.5
            fixed[x] = Int((Double(lv) * (1 - t) + Double(rv) * t).rounded())
        }
        if ProcessInfo.processInfo.environment["DRSCAN_DEBUG"] != nil {
            FileHandle.standardError.write("backing=\(backing) spread=\(spread) coveredColumns=\(isBacking.filter { !$0 }.count)/\(w)\n".data(using: .utf8)!)
        }
        bg = fixed
        // Mask of pixels deviating from the column background, cleaned with a 3x3 majority filter.
        // The backing's brightness drifts slowly along the scan (lamp/paper movement), the same for every column of a
        // row. Paper covers well under half of most rows, so the median deviation of a row is that drift: remove it.
        var rowOffset = [Int](repeating: 0, count: h)
        var dh = [Int](repeating: 0, count: 511)
        for y in 0..<h {
            for i in 0..<511 { dh[i] = 0 }
            for x in 0..<w { dh[Int(px[y * w + x]) - bg[x] + 255] += 1 }
            var acc = 0, med = 0
            for i in 0..<511 { acc += dh[i]; if acc * 2 >= w { med = i - 255; break } }
            rowOffset[y] = med
        }
        var raw = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w { raw[y * w + x] = abs(Int(px[y * w + x]) - bg[x] - rowOffset[y]) > 9 } }
        if let dbg = ProcessInfo.processInfo.environment["DRSCAN_DEBUG_MASK"] {
            var out = [UInt8](repeating: 0, count: w * h)
            for i in 0..<(w * h) { out[i] = raw[i] ? 255 : 0 }
            if let c = CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
               let im = c.makeImage(), let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dbg) as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(d, im, nil); CGImageDestinationFinalize(d)
            }
        }
        var mask = [Bool](repeating: false, count: w * h)
        for y in 1..<(h - 1) { for x in 1..<(w - 1) {
            var n = 0
            for dy in -1...1 { for dx in -1...1 where raw[(y + dy) * w + x + dx] { n += 1 } }
            mask[y * w + x] = n >= 5
        } }
        // Remove thin streaks: dust or a dead sensor pixel draws a 1–2 px line down the whole frame, which would
        // otherwise connect to the paper and stretch the crop. Paper is a solid area, so keep only pixels with enough
        // neighbours both horizontally and vertically.
        var opened = mask
        for y in 0..<h { for x in 0..<w where mask[y * w + x] {
            var hn = 0, vn = 0
            for d in -3...3 {
                let xx = x + d, yy = y + d
                if xx >= 0 && xx < w && mask[y * w + xx] { hn += 1 }
                if yy >= 0 && yy < h && mask[yy * w + x] { vn += 1 }
            }
            opened[y * w + x] = hn >= 3 && vn >= 3
        } }
        mask = opened
        // Connected components; keep the big ones (paper may be split by uniform regions).
        var label = [Int32](repeating: 0, count: w * h)
        var sizes: [Int] = [0]
        var stack: [Int] = []
        for start in 0..<(w * h) where mask[start] && label[start] == 0 {
            let id = Int32(sizes.count); var size = 0
            stack.append(start); label[start] = id
            while let i = stack.popLast() {
                size += 1
                let x = i % w, y = i / w
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                    let j = ny * w + nx
                    if mask[j] && label[j] == 0 { label[j] = id; stack.append(j) }
                }
            }
            sizes.append(size)
        }
        guard let biggest = sizes.max(), biggest > (w * h) / 100 else { return nil }
        let keep = Set(sizes.indices.filter { sizes[$0] >= max(biggest / 20, 30) }.map { Int32($0) })
        var pts: [(Double, Double)] = []
        for i in 0..<(w * h) where label[i] != 0 && keep.contains(label[i]) { pts.append((Double(i % w), Double(i / w))) }
        let covered = Double(pts.count) / Double(w * h)
        guard covered > 0.01 else { return nil }
        // Minimum-area rectangle, then trim sparse ends (streaks, specks, tails) and fit again on what remains.
        var work = pts
        var rect: [(Double, Double)] = []
        var bestArea = Double.infinity
        for pass in 0..<2 {
            let hull = convexHull(work)
            guard hull.count >= 3 else { return nil }
            bestArea = Double.infinity
            var best = (ux: 1.0, uy: 0.0, u0: 0.0, u1: 0.0, v0: 0.0, v1: 0.0)
            for i in 0..<hull.count {
                let a = hull[i], b = hull[(i + 1) % hull.count]
                let len = hypot(b.0 - a.0, b.1 - a.1); if len == 0 { continue }
                let ux = (b.0 - a.0) / len, uy = (b.1 - a.1) / len
                var u0 = Double.infinity, u1 = -Double.infinity, v0 = Double.infinity, v1 = -Double.infinity
                for p in hull {
                    let u = p.0 * ux + p.1 * uy, v = -p.0 * uy + p.1 * ux
                    u0 = min(u0, u); u1 = max(u1, u); v0 = min(v0, v); v1 = max(v1, v)
                }
                let ar = (u1 - u0) * (v1 - v0)
                if ar < bestArea { bestArea = ar; best = (ux, uy, u0, u1, v0, v1) }
            }
            var (u0, u1, v0, v1) = (best.u0, best.u1, best.v0, best.v1)
            if pass == 0 {
                // Density of mask points per slice along each axis; paper is dense, streaks/tails are sparse.
                func trim(_ lo: inout Double, _ hi: inout Double, along: (Double, Double) -> Double, across: Double) {
                    let n = max(1, Int(hi - lo) + 1)
                    var bins = [Int](repeating: 0, count: n)
                    for p in work {
                        let t = Int(along(p.0, p.1) - lo)
                        if t >= 0 && t < n { bins[t] += 1 }
                    }
                    let need = max(2.0, across * 0.18)
                    func dense(_ i: Int) -> Bool {   // 3-slice window to ignore single noisy slices
                        let s = (max(0, i - 1)...min(n - 1, i + 1)).reduce(0) { $0 + bins[$1] }
                        return Double(s) / 3.0 >= need
                    }
                    var a = 0, b = n - 1
                    while a < b && !dense(a) { a += 1 }
                    while b > a && !dense(b) { b -= 1 }
                    let oldLo = lo
                    lo = oldLo + Double(a); hi = oldLo + Double(b)
                }
                let ux = best.ux, uy = best.uy
                trim(&u0, &u1, along: { x, y in x * ux + y * uy }, across: v1 - v0)
                trim(&v0, &v1, along: { x, y in -x * uy + y * ux }, across: u1 - u0)
                let margin = 2.0
                work = work.filter { p in
                    let u = p.0 * ux + p.1 * uy, v = -p.0 * uy + p.1 * ux
                    return u >= u0 - margin && u <= u1 + margin && v >= v0 - margin && v <= v1 + margin
                }
                if work.count < 30 { return nil }
            } else {
                let ux = best.ux, uy = best.uy
                func back(_ u: Double, _ v: Double) -> (Double, Double) { (u * ux - v * uy, u * uy + v * ux) }
                rect = [back(u0, v0), back(u1, v0), back(u1, v1), back(u0, v1)]
            }
        }
        guard rect.count == 4, bestArea / Double(w * h) < 0.94 else { return nil }
        // To normalized Vision coordinates (origin bottom-left), clamped to the frame.
        var n = rect.map { CGPoint(x: min(max(($0.0 + 0.5) / Double(w), 0), 1), y: min(max(1 - ($0.1 + 0.5) / Double(h), 0), 1)) }
        // Ensure clockwise order on screen (negative signed area in y-up coordinates), else the output is mirrored.
        var signed = 0.0
        for i in 0..<4 { let p = n[i], q = n[(i + 1) % 4]; signed += Double(p.x * q.y - q.x * p.y) }
        if signed > 0 { n.reverse() }
        let tl = n.indices.max { (n[$0].y - n[$0].x) < (n[$1].y - n[$1].x) }!
        let r = (0..<4).map { n[(tl + $0) % 4] }
        return (r[0], r[1], r[2], r[3])
    }

    static func convexHull(_ p: [(Double, Double)]) -> [(Double, Double)] {
        let s = p.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        guard s.count > 2 else { return s }
        func cross(_ o: (Double, Double), _ a: (Double, Double), _ b: (Double, Double)) -> Double {
            (a.0 - o.0) * (b.1 - o.1) - (a.1 - o.1) * (b.0 - o.0)
        }
        var lo: [(Double, Double)] = [], up: [(Double, Double)] = []
        for q in s { while lo.count >= 2 && cross(lo[lo.count - 2], lo[lo.count - 1], q) <= 0 { lo.removeLast() }; lo.append(q) }
        for q in s.reversed() { while up.count >= 2 && cross(up[up.count - 2], up[up.count - 1], q) <= 0 { up.removeLast() }; up.append(q) }
        return Array(lo.dropLast() + up.dropLast())
    }

    static func area(_ o: VNRectangleObservation) -> Double {
        let pts = [o.topLeft, o.topRight, o.bottomRight, o.bottomLeft]
        var a = 0.0
        for i in 0..<4 { let p = pts[i], q = pts[(i + 1) % 4]; a += Double(p.x * q.y - q.x * p.y) }
        return abs(a) / 2
    }

    /// Rejects warped quads: opposite sides must be similar in length (paper is a rectangle on a flatbed path).
    static func isConvexAndRectangular(_ q: Quad, _ img: CGImage) -> Bool {
        let W = Double(img.width), H = Double(img.height)
        func d(_ a: CGPoint, _ b: CGPoint) -> Double { hypot((a.x - b.x) * W, (a.y - b.y) * H) }
        let top = d(q.tl, q.tr), bottom = d(q.bl, q.br), left = d(q.tl, q.bl), right = d(q.tr, q.br)
        guard min(top, bottom, left, right) > 100 else { return false }
        return max(top, bottom) / min(top, bottom) < 1.15 && max(left, right) / min(left, right) < 1.15
    }

    static func perspectiveCorrect(_ img: CGImage, _ q: Quad) -> CGImage? {
        let W = CGFloat(img.width), H = CGFloat(img.height)
        guard let f = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        f.setValue(CIImage(cgImage: img), forKey: kCIInputImageKey)
        f.setValue(CIVector(x: q.tl.x * W, y: q.tl.y * H), forKey: "inputTopLeft")
        f.setValue(CIVector(x: q.tr.x * W, y: q.tr.y * H), forKey: "inputTopRight")
        f.setValue(CIVector(x: q.br.x * W, y: q.br.y * H), forKey: "inputBottomRight")
        f.setValue(CIVector(x: q.bl.x * W, y: q.bl.y * H), forKey: "inputBottomLeft")
        guard let out = f.outputImage else { return nil }
        let ctx = CIContext()
        let ext = out.extent.integral
        return img.colorSpace?.model == .monochrome
            ? ctx.createCGImage(out, from: ext, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
            : ctx.createCGImage(out, from: ext, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    // MARK: Blank detection

    /// Fraction of ink pixels, measured relative to the paper: the page is flattened first (paper → white), so
    /// underexposure, colour casts, wrinkles and faint show-through do not count. Ignores a 3% border.
    nonisolated(unsafe) public static var inkThreshold: UInt8 = UInt8(ProcessInfo.processInfo.environment["INK_T"].flatMap(Int.init) ?? 150)
    public static func inkCoverage(_ img: CGImage) -> Double {
        let flat = Enhance.render(Enhance.flatten(CIImage(cgImage: img)), gray: true) ?? img
        let w = 400, h = max(1, Int(Double(flat.height) / Double(flat.width) * 400))
        var buf = [UInt8](repeating: 255, count: w * h)
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return 1 }
        ctx.interpolationQuality = .medium
        ctx.draw(flat, in: CGRect(x: 0, y: 0, width: w, height: h))
        let mx = w * 3 / 100, my = h * 3 / 100
        var dark = 0, total = 0
        for y in my..<(h - my) { for x in mx..<(w - mx) { total += 1; if buf[y * w + x] < inkThreshold { dark += 1 } } }
        return total == 0 ? 0 : Double(dark) / Double(total)
    }

    // MARK: Automatic length (ALD)

    /// With automatic length detection the scanner stops at the end of the paper and the driver pads the rest of the
    /// frame with one constant value. Real paper and the striped backing are never perfectly uniform, so in grey and
    /// colour the trailing rows where every pixel is identical are padding: cut them off.
    ///
    /// In black and white a blank margin is exactly as uniform as the padding, so cutting every uniform row also cut
    /// the page's own margin (the page ended at its last line of text). There:
    /// - when a band of the other colour (the backing, seen past the end of the page) sits between the page and the
    ///   padding, the page ends where that band starts and its margin is kept in full;
    /// - otherwise padding and margin cannot be told apart, and as much blank is kept at the end as the page has at
    ///   its start.
    /// Only feeder frames come here: flatbed scans and imported files have no padding.
    public static func trimScannerPadding(_ img: CGImage) -> CGImage {
        let gray = img.colorSpace?.model == .monochrome
        guard let (px, bpp) = Calibration.pixels(img, gray: gray) else { return img }
        let w = img.width, h = img.height, ch = gray ? 1 : 3
        guard w > 0, h > 0 else { return img }
        func uniform(_ y: Int) -> Bool {
            let row = y * w * bpp
            for c in 0..<ch {
                let v = px[row + c]
                var x = 0
                while x < w { if px[row + x * bpp + c] != v { return false }; x += 2 }
            }
            return true
        }
        var bottom = h
        while bottom > 64 && uniform(bottom - 1) { bottom -= 1 }
        guard bottom < h - 8 else { return img }
        if gray && isBilevel(px) {
            func value(_ y: Int) -> UInt8 { px[y * w] }
            let padding = value(h - 1)
            var a = h
            while a > bottom && value(a - 1) == padding { a -= 1 }           // [a, h): padding
            if a > bottom {
                var b = a
                while b > bottom && value(b - 1) != padding { b -= 1 }       // [b, a): the backing band
                bottom = b                                                    // above it: the page, margin included
            } else {
                var top = 0
                while top < bottom && uniform(top) { top += 1 }
                bottom = min(h, bottom + top)
            }
            guard bottom < h - 8 else { return img }
        }
        guard let cut = img.cropping(to: CGRect(x: 0, y: 0, width: w, height: bottom)) else { return img }
        return cut
    }

    /// Only pure black and pure white (a black-and-white scan expanded to 8 bits), judged on a sample.
    static func isBilevel(_ px: [UInt8]) -> Bool {
        var i = 0
        while i < px.count { if px[i] != 0 && px[i] != 255 { return false }; i += 97 }
        return !px.isEmpty
    }

    // MARK: Editing after the scan

    public static func jpegData(_ img: CGImage, quality: Double) -> Data? {
        let d = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? d as Data : nil
    }

    public static func decodeOriginal(_ p: ScannedPage) -> CGImage? {
        guard let d = p.original, let src = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// The stored base (the page before enhancement and before any turn), decoded.
    public static func baseImage(_ p: ScannedPage) -> CGImage? {
        guard let d = p.baseData, let src = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// The page re-rendered from its base with other effects and/or a free tilt (degrees, + = clockwise).
    /// The page's rotation is applied here, so a page turned by hand keeps its orientation, and the text boxes follow
    /// a change of tilt.
    public static func rerender(_ p: ScannedPage, docEnhance: DocEnhance? = nil, photo: PhotoEnhance? = nil, tilt: Double? = nil) -> ScannedPage {
        var out = p
        func enhanced(_ img: CGImage) -> CGImage {
            if p.kind == .photo {
                out.appliedPhoto = photo ?? p.appliedPhoto
                return Enhance.photo(img, out.appliedPhoto)
            }
            out.appliedDoc = docEnhance ?? p.appliedDoc
            return Enhance.document(img, out.appliedDoc)
        }
        if let base = baseImage(p) {
            out.image = enhanced(base)
            if p.rotation != 0, let r = rotate(out.image, degrees: p.rotation) { out.image = r }
        } else {
            out.image = enhanced(p.image)   // no base kept: work on the page as it is (already turned)
        }
        out.tilt = tilt ?? p.tilt
        if abs(out.tilt) > 0.01, let t = rotateSmall(out.image, degrees: out.tilt) { out.image = t }
        let delta = out.tilt - p.tilt
        if abs(delta) > 0.001 { out.text = p.text.map { tilted($0, by: delta, width: out.image.width, height: out.image.height) } }
        return out
    }

    /// A text box after the page is tilted `degrees` clockwise around its centre (what `rotateSmall` does to the image).
    /// The box keeps its size; its centre moves with the page.
    public static func tilted(_ l: TextLine, by degrees: Double, width: Int, height: Int) -> TextLine {
        let W = Double(max(width, 1)), H = Double(max(height, 1)), a = degrees * .pi / 180
        let x = (l.x + l.w / 2 - 0.5) * W, y = (l.y + l.h / 2 - 0.5) * H      // centre, pixels from the page centre, y up
        let xr = x * cos(a) + y * sin(a), yr = -x * sin(a) + y * cos(a)
        return TextLine(text: l.text, x: xr / W + 0.5 - l.w / 2, y: yr / H + 0.5 - l.h / 2, w: l.w, h: l.h)
    }

    /// The page turned by 90/180/270 degrees clockwise: image, text boxes and `rotation`. The base is not touched;
    /// `rerender` applies the rotation, so the turn survives a change of effect.
    public static func rotated(_ p: ScannedPage, by degrees: Int) -> ScannedPage? {
        let d = ((degrees % 360) + 360) % 360
        guard d != 0 else { return p }
        guard let r = rotate(p.image, degrees: d) else { return nil }
        var out = p
        out.image = r
        out.text = p.text.map { transform($0, degrees: d) }
        out.rotation = (p.rotation + d) % 360
        return out
    }

    /// Re-crops the page from its original frame with a new quad (normalized, TL TR BR BL), keeps its rotation and
    /// effects, and re-reads the text (Vision, or Tesseract when Vision is unavailable).
    public static func recrop(_ p: ScannedPage, quad: [CGPoint], languages: [String]) -> ScannedPage? {
        guard quad.count == 4, let orig = decodeOriginal(p) else { return nil }
        let q: Quad = (quad[0], quad[1], quad[2], quad[3])
        guard let cut = perspectiveCorrect(orig, q) else { return nil }
        return replacingBase(p, with: cut, quad: quad, languages: languages)
    }

    /// The page with a new crop as its base: same rotation, effects, tilt, details and identity; text read again.
    public static func replacingBase(_ p: ScannedPage, with cut: CGImage, quad: [CGPoint]?, languages: [String]) -> ScannedPage {
        var out = p
        out.cropQuad = quad
        out.baseData = jpegData(cut, quality: baseQuality)
        out.unfinished = false
        out = rerender(out)
        out.text = readText(out.image, languages: languages)
        return out
    }

    /// OCR with Vision, falling back to Tesseract.
    public static func readText(_ img: CGImage, languages: [String]) -> [TextLine] {
        let src = Enhance.document(img, .clean)
        let r = recognizeResult(src, fast: false, languages: languages)
        if r.error != nil && Tesseract.available { return Tesseract.lines(src, languages: languages) }
        return r.lines
    }

    // MARK: Deskew (full pages)

    /// Rotates by a small angle, clockwise for positive degrees (it undoes text that rises `degrees` to the right),
    /// around the centre, filling uncovered corners with white and keeping the original size.
    public static func rotateSmall(_ img: CGImage, degrees: Double) -> CGImage? {
        let ci = CIImage(cgImage: img)
        let ext = ci.extent
        let t = CGAffineTransform(translationX: ext.midX, y: ext.midY)
            .rotated(by: -degrees * .pi / 180)
            .translatedBy(x: -ext.midX, y: -ext.midY)
        let white = CIImage(color: .white).cropped(to: ext)
        let out = ci.transformed(by: t).composited(over: white).cropped(to: ext)
        return Enhance.render(out, gray: img.colorSpace?.model == .monochrome)
    }

    // MARK: Orientation

    /// Rotates clockwise by 90/180/270 degrees.
    public static func rotate(_ img: CGImage, degrees: Int) -> CGImage? {
        let d = ((degrees % 360) + 360) % 360
        guard d != 0 else { return img }
        let swap = d == 90 || d == 270
        let W = swap ? img.height : img.width, H = swap ? img.width : img.height
        let gray = img.colorSpace?.model == .monochrome
        // Always grey or sRGB: a bitmap context cannot be made in the image's own space when that is CMYK, indexed
        // or Lab (imported files), and the turn was then skipped without a word.
        let cs = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        let info = gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: info)
        else { return nil }
        ctx.translateBy(x: CGFloat(W) / 2, y: CGFloat(H) / 2)
        ctx.rotate(by: -CGFloat(d) * .pi / 180)   // CG rotates counter-clockwise for positive angles
        ctx.draw(img, in: CGRect(x: -CGFloat(img.width) / 2, y: -CGFloat(img.height) / 2,
                                 width: CGFloat(img.width), height: CGFloat(img.height)))
        return ctx.makeImage()
    }

    public static func downscale(_ img: CGImage, maxSide: Int, gray: Bool = true) -> CGImage? {
        let scale = min(1.0, Double(maxSide) / Double(max(img.width, img.height)))
        if scale >= 1 { return img }
        let w = Int(Double(img.width) * scale), h = Int(Double(img.height) * scale)
        let cs = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        let info = gray ? 0 : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: info) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    // MARK: OCR

    private static let ocrLock = NSLock()
    nonisolated(unsafe) private static var _visionError: String?
    nonisolated(unsafe) private static var _lastVisionFailure: Date?

    /// The last Vision failure anywhere in the app (nil when the last call worked). For diagnostics only: what to do
    /// with one page is decided by the error that comes back with its own result (`OCRResult.error`).
    public static var visionError: String? { ocrLock.lock(); defer { ocrLock.unlock() }; return _visionError }

    private static func noteVision(error: String?) {
        ocrLock.lock(); _visionError = error; _lastVisionFailure = error == nil ? nil : Date(); ocrLock.unlock()
    }

    /// Vision failed within the last two minutes (it breaks system-wide until a restart).
    private static var visionFailedRecently: Bool {
        ocrLock.lock(); defer { ocrLock.unlock() }
        return _lastVisionFailure.map { Date().timeIntervalSince($0) < 120 } ?? false
    }

    /// Pages much taller than wide (long receipts and invoices). Vision on one giant image waits a very long time and
    /// shrinks the text, so tall pages are read in strips.
    public static func isTall(_ img: CGImage) -> Bool { img.height > img.width * 2 }

    /// Text of a whole page (see `recognizePageResult`).
    public static func recognizePage(_ img: CGImage, languages: [String]? = nil, control: OCRControl = .none) -> [TextLine] {
        recognizePageResult(img, languages: languages, control: control).lines
    }

    /// Text of a whole page. Tall pages are read in horizontal strips (each about a letter page high, overlapping so
    /// no line is cut) and the lines are mapped back to the full page; `control.progress` gets (done, total) strips.
    ///
    /// Each strip is read on its own, so its lines come in its own reading order: every strip says which way up it
    /// is and they vote (`rotationHint`). Judging the whole page at once never worked for strips: across strips the
    /// order always looks upright, so a long page fed the other way round was left upside down.
    public static func recognizePageResult(_ img: CGImage, languages: [String]? = nil, control: OCRControl = .none) -> OCRResult {
        // About 200 dpi across a letter-width page is plenty for text and several times faster than 400 dpi.
        // Boxes are normalized, so they still fit the full-resolution page.
        var img = img
        if isTall(img), img.width > 1800, let small = downscale(img, maxSide: Int(Double(img.height) * 1800 / Double(img.width)), gray: true) {
            img = small
        }
        let W = img.width, H = img.height
        // Not tall, or too narrow to cut into strips (and for any text): one pass.
        guard let plan = stripPlan(width: W, height: H) else { return recognizeResult(img, fast: false, languages: languages) }
        let (tops, stripH, overlap) = plan
        var out = OCRResult()
        var votes: [Int: Double] = [:]
        for (k, top) in tops.enumerated() {
            if control.isCancelled?() == true { break }
            let h = min(stripH, H - top)
            // CGImage cropping uses a top-left origin.
            guard let strip = img.cropping(to: CGRect(x: 0, y: top, width: W, height: h)) else { continue }
            let read = recognizeResult(strip, fast: false, languages: languages)
            if let e = read.error { out.error = e }
            let evidence = rotationEvidence(read.lines)
            if evidence.decided { votes[evidence.degrees, default: 0] += Double(read.lines.reduce(0) { $0 + $1.text.count }) }
            // Keep a line only if its centre is in this strip's own part (not the overlap shared with the next strip).
            let coreTop = k == 0 ? 0 : overlap / 2, coreBottom = k == tops.count - 1 ? h : h - overlap / 2
            for l in read.lines {
                // Vision boxes: normalized, origin bottom-left of the strip. Convert to full-page normalized.
                let cy = (1 - (l.y + l.h / 2)) * Double(h)      // centre, pixels from the strip top
                guard cy >= Double(coreTop), cy < Double(coreBottom) else { continue }
                let yTopPx = Double(top) + (1 - l.y - l.h) * Double(h)
                out.lines.append(TextLine(text: l.text, x: l.x, y: 1 - (yTopPx + l.h * Double(h)) / Double(H), w: l.w, h: l.h * Double(h) / Double(H)))
            }
            control.progress?(k + 1, tops.count)
        }
        let decided = votes.values.reduce(0, +)
        if let best = votes.max(by: { $0.value < $1.value }), best.value > decided * 0.6 { out.rotationHint = best.key }
        return out
    }

    /// How a tall page is cut into strips: the top of each strip, the strip height and the overlap between
    /// neighbours. Nil when the image is read in one pass (not tall, or narrower than 200 px).
    /// The overlap is always smaller than the strip, so every step moves down the page. (With a fixed minimum of
    /// 64 px a very narrow image made the step zero or negative, and the loop that builds the strips never ended.)
    static func stripPlan(width W: Int, height H: Int) -> (tops: [Int], stripH: Int, overlap: Int)? {
        guard H > W * 2, W >= 200 else { return nil }
        let stripH = max(200, Int(Double(W) * 1.3))
        let overlap = min(max(64, stripH / 12), stripH / 2)
        let step = stripH - overlap
        var tops: [Int] = []
        var y = 0
        while true { tops.append(y); if y + stripH >= H { break }; y += step }
        return (tops, stripH, overlap)
    }

    /// Text of one image (see `recognizeResult`).
    public static func recognize(_ img: CGImage, fast: Bool, languages: [String]? = nil) -> [TextLine] {
        recognizeResult(img, fast: fast, languages: languages).lines
    }

    /// Text of one image, and the error when Apple Vision could not read it. The error belongs to this call: pages
    /// read at the same time on other threads do not change it.
    public static func recognizeResult(_ img: CGImage, fast: Bool, languages: [String]? = nil) -> OCRResult {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = fast ? .fast : .accurate
        req.usesLanguageCorrection = true
        req.recognitionLanguages = languages ?? ocrLanguages
        // Vision fails intermittently on an overloaded Mac (e5rt error 13): retry a few times before giving up.
        // When Vision has just failed (it breaks system-wide until a restart), try once only so a batch doesn't crawl
        // through retries on every page; Tesseract takes over.
        var failure: String?
        let recent = visionFailedRecently
        for attempt in 0..<(recent ? 1 : 4) {
            do {
                try VNImageRequestHandler(cgImage: img, orientation: .up).perform([req])
                failure = nil; noteVision(error: nil); break
            } catch {
                failure = "\(error)"; noteVision(error: failure)
                if !recent && attempt < 3 { Thread.sleep(forTimeInterval: 0.4 * Double(attempt + 1)) }
            }
        }
        if let failure { return OCRResult(error: failure) }
        let lines: [TextLine] = (req.results ?? []).compactMap { obs in
            guard let c = obs.topCandidates(1).first, !c.string.isEmpty else { return nil }
            let b = obs.boundingBox
            return TextLine(text: c.string, x: b.minX, y: b.minY, w: b.width, h: b.height)
        }
        return OCRResult(lines: lines)
    }
}

/// Progress and cancellation for the text recognition of ONE page. It travels with the call, so pages processed at
/// the same time (a scan, three imports, the detail reader) never see each other's progress or stop each other.
public struct OCRControl: Sendable {
    /// Strips done and total, for tall pages.
    public var progress: (@Sendable (Int, Int) -> Void)?
    /// Asked between strips; true stops the reading (the page keeps what was read so far).
    public var isCancelled: (@Sendable () -> Bool)?
    public init(progress: (@Sendable (Int, Int) -> Void)? = nil, isCancelled: (@Sendable () -> Bool)? = nil) {
        self.progress = progress; self.isCancelled = isCancelled
    }
    public static let none = OCRControl()
}

/// What reading the text of an image gave.
public struct OCRResult: Sendable {
    public var lines: [TextLine] = []
    /// Why Apple Vision could not read it (nil when it worked).
    public var error: String?
    /// Tall pages only: the clockwise turn the strips agree on; nil when they could not tell.
    public var rotationHint: Int?
    public init(lines: [TextLine] = [], error: String? = nil, rotationHint: Int? = nil) {
        self.lines = lines; self.error = error; self.rotationHint = rotationHint
    }
}
