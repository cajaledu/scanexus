import CoreGraphics
import CoreImage
import Foundation
import Vision

// Document / photo boundary detection for flatbed scans (white or light-grey lid, white paper, soft shadows at the edges).
//
// Two independent detectors:
//  • Non-Vision (always available, deterministic): pixel processing on a downscaled copy.
//      Stage 1 (objects): colour difference from the lid ∪ closed gradient edges → hole-filled object mask → connected
//      components → minimum-area rectangle → per-side line fit. Finds several photos at once.
//      Stage 2 (lines): gradient-orientation-gated Hough transform → long straight edge segments → best quad built from
//      lines plus image borders. Finds a white page pushed into a corner of the bed (only 2 of its edges are visible).
//      Both are refined on a high-resolution copy by locating the edge along each side's normal (sub-pixel).
//  • Apple Vision (VNDetectDocumentSegmentationRequest + VNDetectRectanglesRequest), used when it works. On this Mac Vision
//    fails intermittently (e5rt error 13), so `.auto` uses it only when the non-Vision detector finds nothing.
//
// Coordinates: corners are normalized (0…1), origin bottom-left, like Vision and CIPerspectiveCorrection.

public struct FlatbedQuad: Sendable, Equatable, Codable, CustomStringConvertible {
    public enum Source: String, Sendable, Codable { case objects, lines, vision, manual, full }
    public var topLeft: CGPoint
    public var topRight: CGPoint
    public var bottomRight: CGPoint
    public var bottomLeft: CGPoint
    /// 0…1: fraction of the (non-border) perimeter backed by a real edge, or Vision's confidence.
    public var score: Double
    public var source: Source

    public init(topLeft: CGPoint, topRight: CGPoint, bottomRight: CGPoint, bottomLeft: CGPoint, score: Double = 1, source: Source = .manual) {
        self.topLeft = topLeft; self.topRight = topRight; self.bottomRight = bottomRight; self.bottomLeft = bottomLeft
        self.score = score; self.source = source
    }
    /// From four normalized points in any order (they are sorted to TL, TR, BR, BL as seen on screen).
    public init(points: [CGPoint], score: Double = 1, source: Source = .manual) {
        let o = FlatbedQuad.ordered(points)
        self.init(topLeft: o[0], topRight: o[1], bottomRight: o[2], bottomLeft: o[3], score: score, source: source)
    }

    public static let full = FlatbedQuad(topLeft: CGPoint(x: 0, y: 1), topRight: CGPoint(x: 1, y: 1),
                                         bottomRight: CGPoint(x: 1, y: 0), bottomLeft: CGPoint(x: 0, y: 0), score: 1, source: .full)

    /// TL, TR, BR, BL.
    public var corners: [CGPoint] {
        get { [topLeft, topRight, bottomRight, bottomLeft] }
        set { topLeft = newValue[0]; topRight = newValue[1]; bottomRight = newValue[2]; bottomLeft = newValue[3] }
    }

    /// Area as a fraction of the image.
    public var area: Double {
        let p = corners; var a = 0.0
        for i in 0..<4 { let u = p[i], v = p[(i + 1) % 4]; a += Double(u.x * v.y - v.x * u.y) }
        return abs(a) / 2
    }

    /// Corners in pixels with origin top-left (for drawing / error measurement).
    public func pixelCorners(width: Int, height: Int) -> [CGPoint] {
        corners.map { CGPoint(x: $0.x * CGFloat(width), y: (1 - $0.y) * CGFloat(height)) }
    }

    /// Four real corners turning the same way. A corner on top of another, or three in a line, is not a quad: the
    /// perspective correction then gives nothing, or a sliver a few pixels wide.
    public var isConvex: Bool {
        let p = corners; var sign = 0.0
        guard p.count == 4 else { return false }
        for i in 0..<4 {
            let a = p[i], b = p[(i + 1) % 4], c = p[(i + 2) % 4]
            let z = Double((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x))
            if abs(z) < 1e-9 { return false }
            if sign == 0 { sign = z } else if (z > 0) != (sign > 0) { return false }
        }
        return true
    }

    /// Shortest side, in the normalized unit square.
    public var shortestSide: Double {
        let p = corners
        guard p.count == 4 else { return 0 }
        var shortest = Double.infinity
        for i in 0..<4 {
            let a = p[i], b = p[(i + 1) % 4]
            let dx = Double(a.x - b.x), dy = Double(a.y - b.y)
            shortest = min(shortest, (dx * dx + dy * dy).squareRoot())
        }
        return shortest
    }

    /// A quad the page can be cut from: convex, with some area and no side collapsed.
    public var isUsable: Bool { isConvex && area > 0.0005 && shortestSide > 0.01 }

    public var description: String {
        String(format: "%@ score=%.2f TL(%.4f,%.4f) TR(%.4f,%.4f) BR(%.4f,%.4f) BL(%.4f,%.4f)", source.rawValue, score,
               topLeft.x, topLeft.y, topRight.x, topRight.y, bottomRight.x, bottomRight.y, bottomLeft.x, bottomLeft.y)
    }

    /// Sorts normalized (bottom-left origin) points into TL, TR, BR, BL as seen on screen.
    static func ordered(_ pts: [CGPoint]) -> [CGPoint] {
        precondition(pts.count == 4)
        let cx = pts.map(\.x).reduce(0, +) / 4, cy = pts.map(\.y).reduce(0, +) / 4
        // Clockwise on screen = decreasing angle in y-up coordinates.
        let s = pts.sorted { atan2($0.y - cy, $0.x - cx) > atan2($1.y - cy, $1.x - cx) }
        let tl = s.indices.min { (s[$0].x - s[$0].y) < (s[$1].x - s[$1].y) }!
        return (0..<4).map { s[(tl + $0) % 4] }
    }

    var tuple: PageProcessor.Quad { (topLeft, topRight, bottomRight, bottomLeft) }
}

public enum FlatbedDetect {
    public enum Method: String, Sendable { case auto, fallbackOnly, visionOnly }

    public struct Options: Sendable {
        public var method: Method = .auto
        /// Maximum number of objects returned (several photos on the glass).
        public var maxQuads = 8
        /// Smallest object, as a fraction of the image area.
        public var minAreaFraction = 0.01
        /// Long side of the analysis copy, in pixels.
        public var workingSize = 1000
        /// Long side of the copy used for sub-pixel edge refinement (0 = skip refinement).
        public var refineSize = 3000
        public init() {}
    }

    /// Last Vision failure seen by `visionQuads` (nil when Vision worked).
    nonisolated(unsafe) public static var lastVisionError: String?

    /// All objects found (largest first).
    public static func detect(_ img: CGImage, options o: Options = Options()) -> [FlatbedQuad] {
        if o.method == .visionOnly { return (try? visionQuads(img, maxQuads: o.maxQuads)) ?? [] }
        let quads = fallbackQuads(img, options: o)
        if !quads.isEmpty || o.method == .fallbackOnly { return quads }
        return (try? visionQuads(img, maxQuads: o.maxQuads)) ?? []
    }

    /// The single best document / photo, or nil (e.g. an empty bed).
    public static func detectBest(_ img: CGImage, options: Options = Options()) -> FlatbedQuad? {
        detect(img, options: options).first
    }

    /// Crops and straightens `quad` (perspective correction).
    public static func perspectiveCorrect(_ img: CGImage, _ quad: FlatbedQuad) -> CGImage? {
        if quad.source == .full || quad == .full { return img }
        return PageProcessor.perspectiveCorrect(img, quad.tuple)
    }

    /// One corrected image per quad (several photos on the glass → several images).
    public static func split(_ img: CGImage, _ quads: [FlatbedQuad]) -> [CGImage] {
        quads.compactMap { perspectiveCorrect(img, $0) }
    }

    // MARK: Non-Vision detector

    public static func fallbackQuads(_ img: CGImage, options o: Options = Options()) -> [FlatbedQuad] {
        guard let an = Analysis(img, workingSize: o.workingSize) else { return [] }
        let refiner = o.refineSize > 0 ? Refiner(img, maxSide: o.refineSize) : nil
        var quads = objectQuads(an, minArea: o.minAreaFraction).prefix(o.maxQuads * 2).map { refine($0, an, refiner) }
        quads = quads.filter { $0.score >= 0.45 }
        if let l = lineQuad(an) {
            let lq = refine(l, an, refiner)
            if lq.score >= 0.6 { quads.append(lq) }
        }
        return Array(merge(quads).prefix(o.maxQuads))
    }

    /// Merges the two stages. Two quads covering the same object (each centre inside the other, similar area) keep the
    /// object-stage one unless it is weak; anything lying inside a larger quad is content (a title block or a picture
    /// printed on a page), not a separate object. Largest first.
    static func merge(_ quads: [FlatbedQuad]) -> [FlatbedQuad] {
        func centre(_ q: FlatbedQuad) -> CGPoint { CGPoint(x: q.corners.map(\.x).reduce(0, +) / 4, y: q.corners.map(\.y).reduce(0, +) / 4) }
        func better(_ a: FlatbedQuad, _ b: FlatbedQuad) -> Bool {   // is a better than b for the same object
            if a.source == .objects && b.source != .objects { return a.score >= 0.8 || a.score >= b.score }
            if b.source == .objects && a.source != .objects { return !(b.score >= 0.8 || b.score >= a.score) }
            return a.score > b.score
        }
        var out: [FlatbedQuad] = []
        for q in quads.sorted(by: { $0.area > $1.area }) {
            if let k = out.firstIndex(where: { contains($0, centre(q)) && contains(q, centre($0)) && $0.area < q.area * 1.35 }) {
                if better(q, out[k]) { out[k] = q }
                continue
            }
            if out.contains(where: { contains($0, centre(q)) }) { continue }
            out.append(q)
        }
        return out.sorted { $0.area > $1.area }
    }

    static func contains(_ q: FlatbedQuad, _ p: CGPoint) -> Bool {
        let c = q.corners; var sign = 0.0
        for i in 0..<4 {
            let a = c[i], b = c[(i + 1) % 4]
            let z = Double((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x))
            if sign == 0 { sign = z } else if (z > 0) != (sign > 0) { return false }
        }
        return true
    }

    /// Quad in working pixels (top-left origin, clockwise) plus which sides lie on the image border.
    struct WorkQuad {
        var p: [CGPoint]
        var border: [Bool]       // side i = p[i] → p[i+1]
        var score: Double
        var source: FlatbedQuad.Source
    }

    // Stage 1: objects.
    static func objectQuads(_ an: Analysis, minArea: Double) -> [WorkQuad] {
        let w = an.w, h = an.h, m = an.margin
        // Barrier = clearly not lid colour, or a (closed) edge.
        var barrier = Morph.close(an.edges, w, h, r: 2)
        for i in 0..<(w * h) where an.colorDist[i] > an.tColor { barrier[i] = true }
        // Flood the lid from the image border; whatever it cannot reach is an object.
        var reached = [Bool](repeating: false, count: w * h)
        var stack: [Int] = []
        for y in 0..<h { for x in 0..<w where x < m || y < m || x >= w - m || y >= h - m {
            let i = y * w + x; reached[i] = true; stack.append(i)
        } }
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            if x > 0 { let j = i - 1; if !reached[j] && !barrier[j] { reached[j] = true; stack.append(j) } }
            if x < w - 1 { let j = i + 1; if !reached[j] && !barrier[j] { reached[j] = true; stack.append(j) } }
            if y > 0 { let j = i - w; if !reached[j] && !barrier[j] { reached[j] = true; stack.append(j) } }
            if y < h - 1 { let j = i + w; if !reached[j] && !barrier[j] { reached[j] = true; stack.append(j) } }
        }
        var obj = reached.map { !$0 }
        obj = Morph.open(obj, w, h, r: 3)   // drops hairs, fibres, dust and thin lines
        let comps = Components.label(obj, w, h)
        let minPx = Int(minArea * Double(w * h))
        var out: [WorkQuad] = []
        for c in comps where c.area >= minPx {
            let hull = PageProcessor.convexHull(c.boundary)
            guard hull.count >= 4, let rect = Geometry.minAreaRect(hull) else { continue }
            let fill = Double(c.area) / max(rect.area, 1)
            guard fill > 0.6 else { continue }   // not a rectangle (or several touching photos)
            var corners = rect.corners
            // Per-side line fit on the boundary (handles slight perspective and rounded corners).
            if let fitted = Geometry.fitSides(corners, points: c.boundary) { corners = fitted }
            let q = WorkQuad(p: Geometry.clockwise(corners), border: [false, false, false, false], score: min(1, fill), source: .objects)
            out.append(markBorders(q, an))
        }
        return out.sorted { Geometry.area($0.p) > Geometry.area($1.p) }
    }

    /// Sides lying along the image border (an object pushed into a corner) are snapped exactly onto the border.
    static func markBorders(_ q: WorkQuad, _ an: Analysis) -> WorkQuad {
        var q = q
        let tol = CGFloat(an.margin + 3), W = CGFloat(an.w), H = CGFloat(an.h)
        for i in 0..<4 {
            let a = q.p[i], b = q.p[(i + 1) % 4]
            if a.x < tol && b.x < tol { q.p[i].x = 0; q.p[(i + 1) % 4].x = 0; q.border[i] = true }
            else if a.x > W - tol && b.x > W - tol { q.p[i].x = W; q.p[(i + 1) % 4].x = W; q.border[i] = true }
            else if a.y < tol && b.y < tol { q.p[i].y = 0; q.p[(i + 1) % 4].y = 0; q.border[i] = true }
            else if a.y > H - tol && b.y > H - tol { q.p[i].y = H; q.p[(i + 1) % 4].y = H; q.border[i] = true }
        }
        return q
    }

    // Stage 2: long straight edges (Hough) + image borders.
    static func lineQuad(_ an: Analysis) -> WorkQuad? {
        let w = an.w, h = an.h
        let lines = Hough.lines(an)
        guard !lines.isEmpty else { return nil }
        let support = Morph.dilate(an.edges, w, h, r: 1)
        /// Edge support along a side, overall and in a short window at each end: a page edge extended past the page's
        /// corner to the image border has good overall support but an empty end. Ends on the border skip the margin.
        let m = Double(an.margin)
        func onBorder(_ p: CGPoint) -> Bool { Double(p.x) < m + 3 || Double(p.y) < m + 3 || Double(p.x) > Double(w) - m - 3 || Double(p.y) > Double(h) - m - 3 }
        func supported(_ a: CGPoint, _ b: CGPoint) -> Double {
            let len = Double(hypot(b.x - a.x, b.y - a.y)); guard len > 30 else { return 0 }
            func on(_ d: Double) -> Bool? {   // d = distance from a along the side
                let t = d / len
                let x = Int(Double(a.x) + Double(b.x - a.x) * t), y = Int(Double(a.y) + Double(b.y - a.y) * t)
                guard x >= 0, y >= 0, x < w, y < h else { return nil }
                return support[y * w + x]
            }
            var hit = 0, tot = 0
            for k in 0...Int(len) { if let v = on(Double(k)) { tot += 1; if v { hit += 1 } } }
            func endSupport(fromStart: Bool, border: Bool) -> Double {
                let d0 = border ? m + 2 : 3, d1 = d0 + 10
                var hh = 0, tt = 0
                for d in stride(from: d0, through: d1, by: 1) {
                    if let v = on(fromStart ? d : len - d) { tt += 1; if v { hh += 1 } }
                }
                return tt == 0 ? 0 : Double(hh) / Double(tt)
            }
            guard tot > 0, endSupport(fromStart: true, border: onBorder(a)) >= 0.6,
                  endSupport(fromStart: false, border: onBorder(b)) >= 0.6 else { return 0 }
            return Double(hit) / Double(tot)
        }
        // Families: normals near 0° → vertical lines; near 90° → horizontal lines. Borders join their family.
        typealias L = (line: Geometry.Line, border: Bool)
        var vert: [L] = [(Geometry.Line(nx: 1, ny: 0, c: 0), true), (Geometry.Line(nx: 1, ny: 0, c: Double(w)), true)]
        var horz: [L] = [(Geometry.Line(nx: 0, ny: 1, c: 0), true), (Geometry.Line(nx: 0, ny: 1, c: Double(h)), true)]
        for l in lines {
            if abs(l.nx) > abs(l.ny) { vert.append((l, false)) } else { horz.append((l, false)) }
        }
        func xAt(_ l: Geometry.Line, _ y: Double) -> Double { abs(l.nx) < 1e-9 ? .infinity : (l.c - l.ny * y) / l.nx }
        func yAt(_ l: Geometry.Line, _ x: Double) -> Double { abs(l.ny) < 1e-9 ? .infinity : (l.c - l.nx * x) / l.ny }
        var best: (WorkQuad, Double)?
        let total = Double(w * h)
        for i in 0..<vert.count { for j in 0..<vert.count where i != j {
            let left = vert[i], right = vert[j]
            guard xAt(left.line, Double(h) / 2) + 20 < xAt(right.line, Double(h) / 2) else { continue }
            for k in 0..<horz.count { for l in 0..<horz.count where k != l {
                let top = horz[k], bottom = horz[l]
                guard yAt(top.line, Double(w) / 2) + 20 < yAt(bottom.line, Double(w) / 2) else { continue }
                let borders = [top.border, right.border, bottom.border, left.border]
                let nBorder = borders.filter { $0 }.count
                guard nBorder <= 3 else { continue }
                guard let tl = Geometry.intersect(top.line, left.line), let tr = Geometry.intersect(top.line, right.line),
                      let br = Geometry.intersect(bottom.line, right.line), let bl = Geometry.intersect(bottom.line, left.line) else { continue }
                let p = [tl, tr, br, bl]
                guard p.allSatisfy({ $0.x > -3 && $0.y > -3 && $0.x < CGFloat(w) + 3 && $0.y < CGFloat(h) + 3 }) else { continue }
                let a = Geometry.area(p) / total
                guard a > 0.04, a < 0.97 else { continue }
                var sup: [Double] = []
                var ok = true
                for s in 0..<4 where !borders[s] {
                    let v = supported(p[s], p[(s + 1) % 4]); sup.append(v)
                    if v < 0.85 { ok = false; break }
                }
                guard ok, !sup.isEmpty else { continue }
                let mean = sup.reduce(0, +) / Double(sup.count)
                // Prefer more real sides, then stronger support, then the smaller region.
                let rank = Double(4 - nBorder) * 10 + mean * 5 - a
                if best == nil || rank > best!.1 {
                    best = (WorkQuad(p: p, border: [top.border, right.border, bottom.border, left.border], score: mean, source: .lines), rank)
                }
            } }
        } }
        guard var q = best?.0 else { return nil }
        q = markBorders(q, an)
        return q
    }

    /// Sub-pixel refinement of each non-border side on the high-resolution copy, then conversion to normalized corners.
    static func refine(_ q: WorkQuad, _ an: Analysis, _ refiner: Refiner?) -> FlatbedQuad {
        let W = Double(an.imgW), H = Double(an.imgH)
        // Working px → original px (pixel centres).
        var pts = q.p.map { CGPoint(x: $0.x * an.scale, y: $0.y * an.scale) }
        var score = q.score
        if let r = refiner {
            let res = r.refine(pts, border: q.border, searchRadius: 6 * an.scale + 3, threshold: an.tStep)
            pts = res.points
            if res.samples > 0 { score = q.source == .objects ? min(score, res.support + 0.1) : res.support }
        }
        let n = pts.map { CGPoint(x: min(max($0.x / W, 0), 1), y: min(max(1 - $0.y / H, 0), 1)) }
        return FlatbedQuad(points: n, score: min(1, max(0, score)), source: q.source)
    }

    // MARK: Vision

    /// Vision rectangles (several objects) plus document segmentation (one page). Throws when Vision fails.
    public static func visionQuads(_ img: CGImage, maxQuads: Int = 8) throws -> [FlatbedQuad] {
        let seg = VNDetectDocumentSegmentationRequest()
        let rect = VNDetectRectanglesRequest()
        rect.maximumObservations = maxQuads
        rect.minimumAspectRatio = 0.15
        rect.maximumAspectRatio = 1.0
        rect.minimumSize = 0.1
        rect.quadratureTolerance = 20
        rect.minimumConfidence = 0.5
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                try VNImageRequestHandler(cgImage: img, orientation: .up).perform([seg, rect])
                lastError = nil; break
            } catch { lastError = error; Thread.sleep(forTimeInterval: 0.3 * Double(attempt + 1)) }
        }
        if let lastError { lastVisionError = "\(lastError)"; throw lastError }
        lastVisionError = nil
        var out: [FlatbedQuad] = []
        let obs: [VNRectangleObservation] = (rect.results ?? []) + (seg.results ?? []).filter { $0.confidence > 0.5 }
        for o in obs {
            let q = FlatbedQuad(points: [o.topLeft, o.topRight, o.bottomRight, o.bottomLeft], score: Double(o.confidence), source: .vision)
            guard q.area > 0.01, q.area < 0.98, q.isConvex else { continue }
            // Drop duplicates (segmentation and rectangles often agree).
            if out.contains(where: { zip($0.corners, q.corners).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 0.02 } }) { continue }
            out.append(q)
        }
        return out.sorted { $0.area > $1.area }
    }
}

// MARK: - Analysis (shared by the detector and the snap map)

final class Analysis {
    let w: Int, h: Int, imgW: Int, imgH: Int
    /// Original pixels per working pixel.
    let scale: Double
    let margin: Int
    var lum: [Float]
    var gx: [Float], gy: [Float], mag: [Float]
    var colorDist: [Float]
    /// Thin (non-maximum suppressed) strong edges.
    var edges: [Bool]
    let tColor: Float, tEdge: Float
    /// Minimum luminance step (per pixel) that counts as an edge in the refinement.
    let tStep: Float

    init?(_ img: CGImage, workingSize: Int) {
        imgW = img.width; imgH = img.height
        let s = min(1.0, Double(workingSize) / Double(max(img.width, img.height)))
        // One scale serves both axes, so both sides must survive the reduction: a 3 x 5000 strip would be stretched
        // to 16 px across and every corner would come back in the wrong place. Such an image has no page to find.
        guard Double(min(img.width, img.height)) * s >= 16 else { return nil }
        w = max(16, Int((Double(img.width) * s).rounded())); h = max(16, Int((Double(img.height) * s).rounded()))
        scale = Double(img.width) / Double(w)
        margin = max(2, Int(0.006 * Double(max(w, h))))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))   // memory row 0 = top of the image
        let n = w * h
        var r = [Float](repeating: 0, count: n), g = r, b = r
        for i in 0..<n { r[i] = Float(px[i * 4]); g[i] = Float(px[i * 4 + 1]); b[i] = Float(px[i * 4 + 2]) }
        r = Filters.boxBlur(r, w, h, r: 1); g = Filters.boxBlur(g, w, h, r: 1); b = Filters.boxBlur(b, w, h, r: 1)
        lum = (0..<n).map { 0.299 * r[$0] + 0.587 * g[$0] + 0.114 * b[$0] }
        (gx, gy, mag) = Filters.sobel(lum, w, h)

        // Lid model from a band just inside the border (robust medians).
        let m = margin, band = max(4, Int(0.025 * Double(max(w, h))))
        var br: [Float] = [], bgc: [Float] = [], bb: [Float] = [], bl: [Float] = [], bm: [Float] = []
        for y in m..<(h - m) { for x in m..<(w - m) where x < m + band || y < m + band || x >= w - m - band || y >= h - m - band {
            let i = y * w + x; br.append(r[i]); bgc.append(g[i]); bb.append(b[i]); bl.append(lum[i]); bm.append(mag[i])
        } }
        let mr = Stats.median(br), mg = Stats.median(bgc), mb = Stats.median(bb), ml = Stats.median(bl)
        let sigma = max(1, 1.4826 * Stats.median(bl.map { abs($0 - ml) }))
        let magNoise = Stats.percentile(bm, 0.9)
        tColor = max(16, 5 * sigma)
        tEdge = max(24, 3 * magNoise)
        tStep = max(3, 1.5 * sigma)
        colorDist = (0..<n).map { i in
            let dr = r[i] - mr, dg = g[i] - mg, db = b[i] - mb
            return (dr * dr + dg * dg + db * db).squareRoot()
        }
        // Ignore the outer margin (bed frame, scanner edge artefacts).
        for y in 0..<h { for x in 0..<w where x < m || y < m || x >= w - m || y >= h - m { colorDist[y * w + x] = 0; mag[y * w + x] = 0 } }
        edges = Filters.nms(gx, gy, mag, w, h, threshold: tEdge)
    }
}

// MARK: - High-resolution edge refinement

final class Refiner {
    let w: Int, h: Int
    /// Original pixels per refinement pixel.
    let scale: Double
    var lum: [Float]

    init?(_ img: CGImage, maxSide: Int) {
        let s = min(1.0, Double(maxSide) / Double(max(img.width, img.height)))
        guard Double(min(img.width, img.height)) * s >= 8 else { return nil }   // see Analysis.init
        w = max(8, Int((Double(img.width) * s).rounded())); h = max(8, Int((Double(img.height) * s).rounded()))
        scale = Double(img.width) / Double(w)
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        lum = px.map(Float.init)
    }

    @inline(__always) func sample(_ x: Double, _ y: Double) -> Float {
        let fx = min(max(x - 0.5, 0), Double(w - 1)), fy = min(max(y - 0.5, 0), Double(h - 1))
        let x0 = Int(fx), y0 = Int(fy), x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        let ax = Float(fx - Double(x0)), ay = Float(fy - Double(y0))
        let a = lum[y0 * w + x0] * (1 - ax) + lum[y0 * w + x1] * ax
        let b = lum[y1 * w + x0] * (1 - ax) + lum[y1 * w + x1] * ax
        return a * (1 - ay) + b * ay
    }

    /// `pts` in original pixels (top-left origin, clockwise). For each non-border side, finds the outermost strong
    /// luminance step along the outward normal within ±radius and re-fits the side; corners = intersections.
    func refine(_ ptsOrig: [CGPoint], border: [Bool], searchRadius: Double, threshold: Float) -> (points: [CGPoint], support: Double, samples: Int) {
        let pts = ptsOrig.map { CGPoint(x: $0.x / scale, y: $0.y / scale) }
        let R = max(4, searchRadius / scale)
        let cx = pts.map(\.x).reduce(0, +) / 4, cy = pts.map(\.y).reduce(0, +) / 4
        var lines: [Geometry.Line?] = []
        var hits = 0, total = 0
        for i in 0..<4 {
            let a = pts[i], b = pts[(i + 1) % 4]
            let len = Double(hypot(b.x - a.x, b.y - a.y))
            guard !border[i], len > 10 else { lines.append(nil); continue }
            let dx = Double(b.x - a.x) / len, dy = Double(b.y - a.y) / len
            var nx = -dy, ny = dx
            if nx * (Double(a.x + b.x) / 2 - Double(cx)) + ny * (Double(a.y + b.y) / 2 - Double(cy)) < 0 { nx = -nx; ny = -ny }
            let count = max(12, min(400, Int(len / 3)))
            var found: [(Double, Double)] = []
            let steps = Int(R.rounded(.up))
            var prof = [Float](repeating: 0, count: 2 * steps + 1)
            for k in 0..<count {
                let t = 0.07 + 0.86 * Double(k) / Double(count - 1)
                let px = Double(a.x) + dx * len * t, py = Double(a.y) + dy * len * t
                for s in -steps...steps { prof[s + steps] = sample(px + nx * Double(s), py + ny * Double(s)) }
                // Smoothed derivative; outermost local maximum that is strong enough.
                var d = [Float](repeating: 0, count: prof.count)
                for j in 2..<(prof.count - 2) { d[j] = abs((prof[j + 1] + prof[j + 2]) - (prof[j - 1] + prof[j - 2])) / 4 }
                let dmax = d.max() ?? 0
                total += 1
                guard dmax >= threshold else { continue }
                // The strongest step, unless an outer one is nearly as strong (the paper edge, not a shadow's soft falloff
                // or the photo's content just inside it).
                var pick = d.firstIndex(of: dmax) ?? -1
                for j in stride(from: d.count - 3, to: pick, by: -1) where d[j] >= 0.75 * dmax && d[j] >= d[j - 1] && d[j] >= d[j + 1] { pick = j; break }
                guard pick > 0 else { continue }
                // Parabolic sub-pixel peak.
                let y0 = Double(d[pick - 1]), y1 = Double(d[pick]), y2 = Double(d[pick + 1])
                let den = y0 - 2 * y1 + y2
                let off = abs(den) > 1e-6 ? 0.5 * (y0 - y2) / den : 0
                let sOff = Double(pick - steps) + max(-0.5, min(0.5, off))
                found.append((px + nx * sOff, py + ny * sOff))
                hits += 1
            }
            if found.count >= max(8, count / 4), let l = Geometry.robustLine(found) { lines.append(l) } else { lines.append(nil) }
        }
        // Lines for sides without refinement come from the original corners.
        var full: [Geometry.Line] = []
        for i in 0..<4 {
            if let l = lines[i] { full.append(l) } else { full.append(Geometry.Line(through: pts[i], pts[(i + 1) % 4])) }
        }
        var out = pts
        for i in 0..<4 {
            if let p = Geometry.intersect(full[(i + 3) % 4], full[i]), hypot(p.x - pts[i].x, p.y - pts[i].y) < 3 * R { out[i] = p }
        }
        // Border sides stay exactly on the border.
        for i in 0..<4 where border[i] {
            let j = (i + 1) % 4
            if pts[i].x == pts[j].x { out[i].x = pts[i].x; out[j].x = pts[j].x }
            if pts[i].y == pts[j].y { out[i].y = pts[i].y; out[j].y = pts[j].y }
        }
        return (out.map { CGPoint(x: $0.x * scale, y: $0.y * scale) }, total == 0 ? 0 : Double(hits) / Double(total), total)
    }
}

// MARK: - Snapping

/// Precomputed edge and corner map for snapping a dragged corner handle (O(1) per query, safe to call on every drag event).
public final class SnapMap: @unchecked Sendable {
    public enum Kind: String, Sendable { case detectedCorner, corner, edge }
    public struct Snap: Sendable {
        public let point: CGPoint      // normalized, origin bottom-left
        public let kind: Kind
        public let distance: Double    // in original image pixels
    }

    public let imageWidth: Int, imageHeight: Int
    let w: Int, h: Int, scale: Double
    let nearestEdge: [Int32]
    let corners: [CGPoint]           // working px
    let detected: [CGPoint]          // working px (corners of detected quads: highest priority)

    /// Builds the map (≈ 0.1–0.3 s for a 300 dpi page). `quads` are corners that should win over generic corners.
    public init?(image: CGImage, quads: [FlatbedQuad] = [], workingSize: Int = 1000) {
        guard let an = Analysis(image, workingSize: workingSize) else { return nil }
        w = an.w; h = an.h; scale = an.scale; imageWidth = image.width; imageHeight = image.height
        nearestEdge = Filters.nearestFeature(an.edges, w, h)
        corners = Filters.shiTomasi(an.gx, an.gy, w, h, maxCorners: 1500)
        detected = quads.flatMap { $0.corners }.map { CGPoint(x: $0.x * CGFloat(an.w), y: (1 - $0.y) * CGFloat(an.h)) }
            + [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)]   // image corners
    }

    /// Nearest strong corner within `radius` (original pixels), else the nearest point on a strong edge within `radius`.
    public func snap(_ p: CGPoint, radius: Double) -> Snap? {
        let x = Double(p.x) * Double(w), y = (1 - Double(p.y)) * Double(h)
        let r = radius / scale
        func norm(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x / CGFloat(w), y: 1 - q.y / CGFloat(h)) }
        func best(_ list: [CGPoint], within rr: Double) -> (CGPoint, Double)? {
            var b: (CGPoint, Double)?
            for c in list {
                let d = hypot(Double(c.x) - x, Double(c.y) - y)
                if d <= rr && (b == nil || d < b!.1) { b = (c, d) }
            }
            return b
        }
        if let (c, d) = best(detected, within: r * 1.25) { return Snap(point: norm(c), kind: .detectedCorner, distance: d * scale) }
        if let (c, d) = best(corners, within: r) { return Snap(point: norm(c), kind: .corner, distance: d * scale) }
        let xi = min(max(Int(x), 0), w - 1), yi = min(max(Int(y), 0), h - 1)
        let e = nearestEdge[yi * w + xi]
        if e >= 0 {
            let ex = Double(Int(e) % w) + 0.5, ey = Double(Int(e) / w) + 0.5
            let d = hypot(ex - x, ey - y)
            if d <= r { return Snap(point: norm(CGPoint(x: ex, y: ey)), kind: .edge, distance: d * scale) }
        }
        return nil
    }
}

// MARK: - Pixel helpers

enum Filters {
    /// Separable box blur with clamped edges.
    static func boxBlur(_ p: [Float], _ w: Int, _ h: Int, r: Int) -> [Float] {
        guard r > 0 else { return p }
        var tmp = p, out = p
        let k = Float(2 * r + 1)
        for y in 0..<h {
            let row = y * w; var acc: Float = 0
            for dx in -r...r { acc += p[row + min(max(dx, 0), w - 1)] }
            for x in 0..<w {
                tmp[row + x] = acc / k
                acc += p[row + min(x + r + 1, w - 1)] - p[row + max(x - r, 0)]
            }
        }
        for x in 0..<w {
            var acc: Float = 0
            for dy in -r...r { acc += tmp[min(max(dy, 0), h - 1) * w + x] }
            for y in 0..<h {
                out[y * w + x] = acc / k
                acc += tmp[min(y + r + 1, h - 1) * w + x] - tmp[max(y - r, 0) * w + x]
            }
        }
        return out
    }

    static func sobel(_ p: [Float], _ w: Int, _ h: Int) -> ([Float], [Float], [Float]) {
        var gx = [Float](repeating: 0, count: w * h), gy = gx, mag = gx
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let a = p[i - w - 1], b = p[i - w], c = p[i - w + 1], d = p[i - 1], f = p[i + 1], g = p[i + w - 1], hh = p[i + w], k = p[i + w + 1]
                let sx = (c + 2 * f + k) - (a + 2 * d + g)
                let sy = (g + 2 * hh + k) - (a + 2 * b + c)
                gx[i] = sx; gy[i] = sy; mag[i] = (sx * sx + sy * sy).squareRoot()
            }
        }
        return (gx, gy, mag)
    }

    /// Non-maximum suppression along the gradient direction (thin edges).
    static func nms(_ gx: [Float], _ gy: [Float], _ mag: [Float], _ w: Int, _ h: Int, threshold: Float) -> [Bool] {
        var out = [Bool](repeating: false, count: w * h)
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x, m = mag[i]
                guard m >= threshold else { continue }
                let ax = abs(gx[i]), ay = abs(gy[i])
                let (o1, o2): (Int, Int)
                if ax > 2.414 * ay { (o1, o2) = (i - 1, i + 1) }
                else if ay > 2.414 * ax { (o1, o2) = (i - w, i + w) }
                else if (gx[i] > 0) == (gy[i] > 0) { (o1, o2) = (i - w - 1, i + w + 1) }
                else { (o1, o2) = (i - w + 1, i + w - 1) }
                out[i] = m >= mag[o1] && m >= mag[o2]
            }
        }
        return out
    }

    /// For each pixel, the index of the nearest feature pixel (two-pass 8-neighbour propagation), -1 if none.
    static func nearestFeature(_ f: [Bool], _ w: Int, _ h: Int) -> [Int32] {
        var near = [Int32](repeating: -1, count: w * h)
        for i in 0..<(w * h) where f[i] { near[i] = Int32(i) }
        @inline(__always) func d2(_ i: Int, _ j: Int32) -> Int {
            let a = Int(j); let dx = (i % w) - (a % w), dy = (i / w) - (a / w); return dx * dx + dy * dy
        }
        @inline(__always) func relax(_ i: Int, _ j: Int) {
            let c = near[j]; guard c >= 0 else { return }
            if near[i] < 0 || d2(i, c) < d2(i, near[i]) { near[i] = c }
        }
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            if x > 0 { relax(i, i - 1) }
            if y > 0 { relax(i, i - w); if x > 0 { relax(i, i - w - 1) }; if x < w - 1 { relax(i, i - w + 1) } }
        } }
        for y in stride(from: h - 1, through: 0, by: -1) { for x in stride(from: w - 1, through: 0, by: -1) {
            let i = y * w + x
            if x < w - 1 { relax(i, i + 1) }
            if y < h - 1 { relax(i, i + w); if x < w - 1 { relax(i, i + w + 1) }; if x > 0 { relax(i, i + w - 1) } }
        } }
        return near
    }

    /// Shi–Tomasi corners (minimum eigenvalue of the structure tensor), 7×7 non-maximum suppression.
    static func shiTomasi(_ gx: [Float], _ gy: [Float], _ w: Int, _ h: Int, maxCorners: Int) -> [CGPoint] {
        let n = w * h
        var xx = [Float](repeating: 0, count: n), yy = xx, xy = xx
        for i in 0..<n { xx[i] = gx[i] * gx[i]; yy[i] = gy[i] * gy[i]; xy[i] = gx[i] * gy[i] }
        xx = boxBlur(xx, w, h, r: 2); yy = boxBlur(yy, w, h, r: 2); xy = boxBlur(xy, w, h, r: 2)
        var lam = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let a = xx[i], c = yy[i], b = xy[i]
            lam[i] = (a + c) / 2 - (((a - c) / 2) * ((a - c) / 2) + b * b).squareRoot()
        }
        let top = lam.max() ?? 0
        guard top > 0 else { return [] }
        let t = top * 0.02
        var cands: [(Float, Int)] = []
        let r = 3
        for y in r..<(h - r) { for x in r..<(w - r) {
            let i = y * w + x, v = lam[i]
            guard v > t else { continue }
            var isMax = true
            outer: for dy in -r...r { for dx in -r...r where (dx != 0 || dy != 0) && lam[i + dy * w + dx] > v { isMax = false; break outer } }
            if isMax { cands.append((v, i)) }
        } }
        cands.sort { $0.0 > $1.0 }
        return cands.prefix(maxCorners).map { subPixelCorner($0.1, gx, gy, w, h) }
    }

    /// Corner position where the local edge lines meet (least squares, as in OpenCV's cornerSubPix): minimises
    /// Σ (g·(q − p))² over a 9×9 window. Removes the inward bias of the smoothed corner response.
    static func subPixelCorner(_ i: Int, _ gx: [Float], _ gy: [Float], _ w: Int, _ h: Int) -> CGPoint {
        let x0 = i % w, y0 = i / w, r = 4
        var a = 0.0, b = 0.0, c = 0.0, bx = 0.0, by = 0.0
        for y in max(1, y0 - r)...min(h - 2, y0 + r) { for x in max(1, x0 - r)...min(w - 2, x0 + r) {
            let j = y * w + x, u = Double(gx[j]), v = Double(gy[j])
            let px = Double(x) + 0.5, py = Double(y) + 0.5
            a += u * u; b += u * v; c += v * v
            bx += u * u * px + u * v * py; by += u * v * px + v * v * py
        } }
        let det = a * c - b * b
        let fallback = CGPoint(x: Double(x0) + 0.5, y: Double(y0) + 0.5)
        guard abs(det) > 1e-9 * max(1, a * c) else { return fallback }
        let qx = (c * bx - b * by) / det, qy = (a * by - b * bx) / det
        return hypot(qx - fallback.x, qy - fallback.y) <= Double(r) ? CGPoint(x: qx, y: qy) : fallback
    }
}

enum Morph {
    /// Square dilation (separable running count).
    static func dilate(_ m: [Bool], _ w: Int, _ h: Int, r: Int) -> [Bool] {
        guard r > 0 else { return m }
        var tmp = [Bool](repeating: false, count: w * h), out = tmp
        for y in 0..<h {
            let row = y * w; var cnt = 0
            for x in 0...min(r, w - 1) where m[row + x] { cnt += 1 }
            for x in 0..<w {
                tmp[row + x] = cnt > 0
                if x + r + 1 < w, m[row + x + r + 1] { cnt += 1 }
                if x - r >= 0, m[row + x - r] { cnt -= 1 }
            }
        }
        for x in 0..<w {
            var cnt = 0
            for y in 0...min(r, h - 1) where tmp[y * w + x] { cnt += 1 }
            for y in 0..<h {
                out[y * w + x] = cnt > 0
                if y + r + 1 < h, tmp[(y + r + 1) * w + x] { cnt += 1 }
                if y - r >= 0, tmp[(y - r) * w + x] { cnt -= 1 }
            }
        }
        return out
    }
    static func erode(_ m: [Bool], _ w: Int, _ h: Int, r: Int) -> [Bool] { dilate(m.map { !$0 }, w, h, r: r).map { !$0 } }
    static func close(_ m: [Bool], _ w: Int, _ h: Int, r: Int) -> [Bool] { erode(dilate(m, w, h, r: r), w, h, r: r) }
    static func open(_ m: [Bool], _ w: Int, _ h: Int, r: Int) -> [Bool] { dilate(erode(m, w, h, r: r), w, h, r: r) }
}

enum Components {
    struct Component { var area: Int; var boundary: [(Double, Double)] }

    /// 4-connected components with their boundary pixels (pixel centres).
    static func label(_ m: [Bool], _ w: Int, _ h: Int) -> [Component] {
        var lab = [Int32](repeating: 0, count: w * h)
        var comps: [Component] = []
        var stack: [Int] = []
        for start in 0..<(w * h) where m[start] && lab[start] == 0 {
            let id = Int32(comps.count + 1)
            var c = Component(area: 0, boundary: [])
            lab[start] = id; stack.append(start)
            while let i = stack.popLast() {
                c.area += 1
                let x = i % w, y = i / w
                var edge = false
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { edge = true; continue }
                    let j = ny * w + nx
                    if !m[j] { edge = true } else if lab[j] == 0 { lab[j] = id; stack.append(j) }
                }
                if edge { c.boundary.append((Double(x) + 0.5, Double(y) + 0.5)) }
            }
            comps.append(c)
        }
        return comps
    }
}

enum Stats {
    static func median(_ v: [Float]) -> Float { percentile(v, 0.5) }
    static func percentile(_ v: [Float], _ q: Double) -> Float {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted(); return s[min(s.count - 1, max(0, Int(Double(s.count - 1) * q)))]
    }
}

enum Geometry {
    /// nx·x + ny·y = c with (nx, ny) unit.
    struct Line {
        var nx: Double, ny: Double, c: Double
        init(nx: Double, ny: Double, c: Double) { self.nx = nx; self.ny = ny; self.c = c }
        init(through a: CGPoint, _ b: CGPoint) {
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y), l = max(hypot(dx, dy), 1e-9)
            nx = -dy / l; ny = dx / l; c = nx * Double(a.x) + ny * Double(a.y)
        }
        func distance(_ x: Double, _ y: Double) -> Double { nx * x + ny * y - c }
    }

    static func intersect(_ a: Line, _ b: Line) -> CGPoint? {
        let det = a.nx * b.ny - b.nx * a.ny
        guard abs(det) > 1e-6 else { return nil }
        return CGPoint(x: (a.c * b.ny - b.c * a.ny) / det, y: (a.nx * b.c - b.nx * a.c) / det)
    }

    /// Total-least-squares line.
    static func fitLine(_ pts: [(Double, Double)]) -> Line? {
        guard pts.count >= 2 else { return nil }
        let n = Double(pts.count)
        let mx = pts.reduce(0) { $0 + $1.0 } / n, my = pts.reduce(0) { $0 + $1.1 } / n
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for p in pts { let dx = p.0 - mx, dy = p.1 - my; sxx += dx * dx; syy += dy * dy; sxy += dx * dy }
        let ang = 0.5 * atan2(2 * sxy, sxx - syy)          // direction of the line
        let nx = -sin(ang), ny = cos(ang)
        return Line(nx: nx, ny: ny, c: nx * mx + ny * my)
    }

    /// Fit, drop outliers (> 2.5 × median residual, at least 1 px), refit.
    static func robustLine(_ pts: [(Double, Double)]) -> Line? {
        guard var l = fitLine(pts) else { return nil }
        for _ in 0..<2 {
            let res = pts.map { abs(l.distance($0.0, $0.1)) }
            let med = res.sorted()[res.count / 2]
            let keep = zip(pts, res).filter { $0.1 <= max(1.0, 2.5 * med) }.map(\.0)
            guard keep.count >= 2, let k = fitLine(keep) else { break }
            l = k
        }
        return l
    }

    struct Rect { var corners: [CGPoint]; var area: Double }

    /// Rotating calipers over the hull edges.
    static func minAreaRect(_ hull: [(Double, Double)]) -> Rect? {
        var best: Rect?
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
            if best == nil || ar < best!.area {
                func back(_ u: Double, _ v: Double) -> CGPoint { CGPoint(x: u * ux - v * uy, y: u * uy + v * ux) }
                best = Rect(corners: [back(u0, v0), back(u1, v0), back(u1, v1), back(u0, v1)], area: ar)
            }
        }
        return best
    }

    /// Assigns boundary points to the nearest side of `quad` and re-fits each side; nil if a side has too few points.
    static func fitSides(_ quad: [CGPoint], points: [(Double, Double)]) -> [CGPoint]? {
        let sides = (0..<4).map { Line(through: quad[$0], quad[($0 + 1) % 4]) }
        let lens = (0..<4).map { Double(hypot(quad[($0 + 1) % 4].x - quad[$0].x, quad[($0 + 1) % 4].y - quad[$0].y)) }
        let tol = max(2.0, 0.05 * (lens.min() ?? 0))
        var buckets = [[(Double, Double)]](repeating: [], count: 4)
        for p in points {
            var bi = -1, bd = Double.infinity
            for s in 0..<4 { let d = abs(sides[s].distance(p.0, p.1)); if d < bd { bd = d; bi = s } }
            guard bd <= tol else { continue }
            // Ignore points near the corners (rounded corners, dog-ears).
            let a = quad[bi], b = quad[(bi + 1) % 4]
            let t = ((p.0 - Double(a.x)) * Double(b.x - a.x) + (p.1 - Double(a.y)) * Double(b.y - a.y)) / max(lens[bi] * lens[bi], 1e-9)
            if t > 0.08 && t < 0.92 { buckets[bi].append(p) }
        }
        var lines: [Line] = []
        for s in 0..<4 {
            guard buckets[s].count >= 6, let l = robustLine(buckets[s]) else { return nil }
            lines.append(l)
        }
        var out: [CGPoint] = []
        for i in 0..<4 {
            guard let p = intersect(lines[(i + 3) % 4], lines[i]) else { return nil }
            if hypot(p.x - quad[i].x, p.y - quad[i].y) > 0.25 * (lens.min() ?? 0) { return nil }
            out.append(p)
        }
        return out
    }

    static func area(_ p: [CGPoint]) -> Double {
        var a = 0.0
        for i in 0..<p.count { let u = p[i], v = p[(i + 1) % p.count]; a += Double(u.x * v.y - v.x * u.y) }
        return abs(a) / 2
    }

    /// Clockwise on screen (y down), starting top-left.
    static func clockwise(_ pts: [CGPoint]) -> [CGPoint] {
        let cx = pts.map(\.x).reduce(0, +) / CGFloat(pts.count), cy = pts.map(\.y).reduce(0, +) / CGFloat(pts.count)
        let s = pts.sorted { atan2($0.y - cy, $0.x - cx) < atan2($1.y - cy, $1.x - cx) }
        let tl = s.indices.min { (s[$0].x + s[$0].y) < (s[$1].x + s[$1].y) }!
        return (0..<s.count).map { s[(tl + $0) % s.count] }
    }
}

enum Hough {
    /// Long straight edges: each edge pixel votes only near its own gradient direction (text and texture vote weakly),
    /// peaks need ≥ 20 % of the short image side. Returns up to 12 lines in working pixels.
    static func lines(_ an: Analysis) -> [Geometry.Line] {
        let w = an.w, h = an.h
        let nT = 360                                   // 0.5° bins over 180°
        let rMax = Int(hypot(Double(w), Double(h))) + 1
        let nR = 2 * rMax + 1
        var acc = [Int32](repeating: 0, count: nT * nR)
        let cosT = (0..<nT).map { cos(Double($0) * .pi / Double(nT)) }, sinT = (0..<nT).map { sin(Double($0) * .pi / Double(nT)) }
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            guard an.edges[i] else { continue }
            var phi = atan2(Double(an.gy[i]), Double(an.gx[i]))
            if phi < 0 { phi += .pi }
            let tb = Int((phi / .pi * Double(nT)).rounded()) % nT
            for dt in -3...3 {
                let t = (tb + dt + nT) % nT
                let rho = Double(x) + 0.5
                let r = Int((rho * cosT[t] + (Double(y) + 0.5) * sinT[t]).rounded()) + rMax
                if r >= 0 && r < nR { acc[t * nR + r] += 1 }
            }
        } }
        let minVotes = Int32(0.2 * Double(min(w, h)))
        var peaks: [(Int32, Int, Int)] = []
        for t in 0..<nT { for r in 0..<nR where acc[t * nR + r] >= minVotes { peaks.append((acc[t * nR + r], t, r)) } }
        peaks.sort { $0.0 > $1.0 }
        var chosen: [(Int, Int)] = []
        for p in peaks {
            if chosen.count >= 12 { break }
            let clash = chosen.contains { c in
                let dt = min(abs(c.0 - p.1), nT - abs(c.0 - p.1))
                return dt <= 8 && abs(c.1 - p.2) <= 10
            }
            if !clash { chosen.append((p.1, p.2)) }
        }
        return chosen.map { Geometry.Line(nx: cosT[$0.0], ny: sinT[$0.0], c: Double($0.1 - rMax)) }
    }
}
