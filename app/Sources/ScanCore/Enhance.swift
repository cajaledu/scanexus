import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

/// Automatic image enhancement for documents and photos (Core Image, all on-device).
public enum Enhance {
    static let ctx = CIContext(options: [.cacheIntermediates: false])

    // MARK: Documents

    /// Paper background estimated by removing ink (morphological max) on a downscaled copy, then blurred.
    static func background(_ img: CIImage) -> CIImage {
        let ext = img.extent
        let s: CGFloat = 0.25
        let small = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        let r = max(3, min(ext.width, ext.height) * s / 60)
        let bg = small.clampedToExtent()
            .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: r])
            .applyingGaussianBlur(sigma: Double(r))
            .transformed(by: CGAffineTransform(scaleX: 1 / s, y: 1 / s))
        return bg.cropped(to: ext)
    }

    /// image / background: paper becomes uniform white (wrinkles, grey cast and show-through fade), ink keeps its darkness.
    static func flatten(_ img: CIImage) -> CIImage {
        let bg = background(img)
        // CIDivideBlendMode computes background / input, so the paper estimate is the input here.
        return bg.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: img]).cropped(to: img.extent)
    }

    public static func document(_ cg: CGImage, _ mode: DocEnhance) -> CGImage {
        guard mode != .none else { return cg }
        let gray = cg.colorSpace?.model == .monochrome
        if mode == .natural { return natural(cg, gray: gray) }
        let input = CIImage(cgImage: cg)
        var out = flatten(input)
        switch mode {
        case .none, .natural, .clean:
            // Gentle levels: push near-white to white, keep ink.
            // Levels: anything near paper-white becomes pure white (cleaner look, much smaller JPEGs); ink unchanged.
            out = out.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.3, y: 0.24),
                "inputPoint2": CIVector(x: 0.6, y: 0.62), "inputPoint3": CIVector(x: 0.86, y: 1), "inputPoint4": CIVector(x: 1, y: 1)])
        case .faded:
            out = out.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.9])
                .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.25, kCIInputSaturationKey: gray ? 0 : 1.1])
                .applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: 2.0, kCIInputIntensityKey: 0.7])
        case .bw:
            out = out.applyingFilter("CIPhotoEffectMono")
                .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.4])
                .applyingFilter("CIColorThresholdOtsu")
        }
        let toGray = gray || mode == .bw
        return render(out.cropped(to: input.extent), gray: toGray) ?? cg
    }

    /// Natural: true-to-paper look. One global brightness lift puts the typical paper at near-white and a gentle curve
    /// deepens the ink; then the colour cast is removed from near-neutral pixels only (paper, wrinkle shadows, black
    /// print), which carry the yellow/grey tint of the lamp or thermal paper. Clearly coloured marks (pen, logos,
    /// stamps, highlighter) keep their colour, and nothing is flattened, so shadows and stickers look real.
    static func natural(_ cg: CGImage, gray: Bool) -> CGImage {
        let input = CIImage(cgImage: cg)
        let ext = input.extent
        let paper = medianLuminance(background(input)) ?? 0.9
        let gain = min(1.6, max(1.0, 0.95 / max(paper, 0.3)))
        let img = input.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0)])
            .applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0.04, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.19),
                "inputPoint2": CIVector(x: 0.55, y: 0.51), "inputPoint3": CIVector(x: 0.85, y: 0.86), "inputPoint4": CIVector(x: 1, y: 1)])
            .cropped(to: ext)
        if gray { return render(img, gray: true) ?? cg }
        guard let lifted = render(img, gray: false) else { return cg }
        return neutralizeCast(lifted) ?? lifted
    }

    /// Pulls near-neutral pixels to pure grey: chroma below `lo` is removed, above `hi` kept, smooth in between.
    static func neutralizeCast(_ cg: CGImage, lo: Double = 0.07, hi: Double = 0.2) -> CGImage? {
        let w = cg.width, h = cg.height, bpr = w * 4
        var px = [UInt8](repeating: 0, count: bpr * h)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let loI = lo * 255, span = (hi - lo) * 255
        px.withUnsafeMutableBufferPointer { b in
            var i = 0
            while i < b.count {
                let r = Double(b[i]), g = Double(b[i + 1]), bl = Double(b[i + 2])
                let y = 0.299 * r + 0.587 * g + 0.114 * bl
                let m = max(abs(r - y), abs(g - y), abs(bl - y))
                if m < loI + span {
                    var t = max(0, (m - loI) / span); t = t * t * (3 - 2 * t)   // smoothstep
                    b[i] = UInt8(min(255, max(0, y + (r - y) * t)))
                    b[i + 1] = UInt8(min(255, max(0, y + (g - y) * t)))
                    b[i + 2] = UInt8(min(255, max(0, y + (bl - y) * t)))
                }
                i += 4
            }
        }
        return c.makeImage()
    }

    static func medianLuminance(_ img: CIImage) -> Double? {
        let s = 300 / max(img.extent.width, img.extent.height)
        let small = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        guard let cg = ctx.createCGImage(small, from: small.extent.integral, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray()),
              let data = cg.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return nil }
        var hist = [Int](repeating: 0, count: 256), n = 0
        for y in 0..<cg.height { for x in 0..<cg.width { hist[Int(p[y * cg.bytesPerRow + x])] += 1; n += 1 } }
        var acc = 0
        for i in 0..<256 { acc += hist[i]; if acc * 2 >= n { return Double(i) / 255 } }
        return nil
    }

    // MARK: Photos

    public static func photo(_ cg: CGImage, _ p: PhotoEnhance) -> CGImage {
        var img = CIImage(cgImage: cg)
        if p.autoFix || p.redEye || p.restoreColor {
            let filters = img.autoAdjustmentFilters(options: [.enhance: p.autoFix || p.restoreColor, .redEye: p.redEye])
            for f in filters { f.setValue(img, forKey: kCIInputImageKey); if let o = f.outputImage { img = o } }
        }
        if p.restoreColor {
            img = img.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.45])
                .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.06])
        }
        if p.denoise {
            img = img.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.015, "inputSharpness": 0.5])
        }
        if p.sharpen {
            img = img.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.35, kCIInputRadiusKey: 1.6])
        }
        return render(img.cropped(to: CGRect(x: 0, y: 0, width: cg.width, height: cg.height)), gray: false) ?? cg
    }

    /// Clockwise degrees to make a photo upright, judged by where Vision finds upright faces (0 if no faces).
    public static func photoRotation(_ cg: CGImage) -> Int {
        guard let small = PageProcessor.downscale(cg, maxSide: 1200, gray: false) else { return 0 }
        var best = (deg: 0, score: 0.0), up = 0.0
        for (o, deg) in [(CGImagePropertyOrientation.up, 0), (.right, 90), (.down, 180), (.left, 270)] {
            let r = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cgImage: small, orientation: o).perform([r])
            let score = (r.results ?? []).reduce(0.0) { $0 + Double($1.confidence) }
            if deg == 0 { up = score }
            if score > best.score { best = (deg, score) }
        }
        return best.deg != 0 && best.score > up + 0.5 ? best.deg : 0
    }

    // MARK: Rendering

    static func render(_ img: CIImage, gray: Bool) -> CGImage? {
        let ext = img.extent.integral
        return gray
            ? ctx.createCGImage(img, from: ext, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
            : ctx.createCGImage(img, from: ext, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
}
