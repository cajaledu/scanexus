import CoreGraphics
import CoreImage
import Foundation

/// Detects pages whose only marks are ink bleeding through from the other side of the sheet.
/// The back of a duplex sheet is the horizontal mirror of the front, so show-through marks line up with the
/// mirrored front's ink. Marks on the back that are NOT explained by the mirrored front (a stamp, a signature,
/// handwriting) count as real content. Conservative: any meaningful unexplained mark keeps the page.
public enum ShowThrough {
    public struct Result: Sendable { public let backMarks: Double; public let unexplained: Double; public let isShowThroughOnly: Bool }

    static let side = 600

    /// Binary "mark" mask (true = darker than the local paper) on a side×(aspect) grid, after flattening the paper.
    static func marks(_ img: CGImage, width: Int, height: Int, threshold: Double) -> [Bool]? {
        let flat = Enhance.flatten(CIImage(cgImage: img))
        guard let cg = Enhance.render(flat, gray: true) else { return nil }
        var px = [UInt8](repeating: 255, count: width * height)
        guard let ctx = CGContext(data: &px, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let t = UInt8(max(0, min(255, threshold * 255)))
        return px.map { $0 < t }
    }

    static func dilate(_ m: [Bool], _ w: Int, _ h: Int, r: Int) -> [Bool] {
        var out = m
        for y in 0..<h { for x in 0..<w where m[y * w + x] {
            for dy in -r...r { for dx in -r...r {
                let nx = x + dx, ny = y + dy
                if nx >= 0, ny >= 0, nx < w, ny < h { out[ny * w + nx] = true }
            } }
        } }
        return out
    }

    /// `front` and `back` are the cropped images of the same sheet (before rotation).
    public static var backThreshold = 0.88
    public static var mirrorAxis = 0   // 0 = horizontal, 1 = vertical, 2 = both (180°)

    public static func analyze(front: CGImage, back: CGImage) -> Result? {
        let w = side, h = max(1, Int(Double(front.height) / Double(front.width) * Double(side)))
        guard let f = marks(front, width: w, height: h, threshold: 0.55),
              let b = marks(back, width: w, height: h, threshold: backThreshold) else { return nil }
        var fm = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let tx = mirrorAxis == 1 ? x : w - 1 - x, ty = mirrorAxis == 0 ? y : h - 1 - y
            fm[ty * w + tx] = f[y * w + x]
        } }
        let explained = dilate(fm, w, h, r: max(3, w / 80))
        // Ignore a 3% border (crop edges, shadows).
        let mx = w * 3 / 100, my = h * 3 / 100
        var total = 0, backMarks = 0, unexplained = 0
        for y in my..<(h - my) { for x in mx..<(w - mx) {
            total += 1
            let i = y * w + x
            if b[i] { backMarks += 1; if !explained[i] { unexplained += 1 } }
        } }
        guard total > 0 else { return nil }
        let bm = Double(backMarks) / Double(total), un = Double(unexplained) / Double(total)
        return Result(backMarks: bm, unexplained: un, isShowThroughOnly: un < 0.002)
    }
}
