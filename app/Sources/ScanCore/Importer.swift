import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Loads files dropped or chosen by the user as if they had been scanned: every PDF page and every image becomes a
/// page in the batch (same review, edges, effects, naming and saving as scans).
public enum Importer {
    public struct Source: Sendable {
        public var image: CGImage
        public var dpi: Int
        public var fromPDF: Bool
        public var name: String
    }

    /// File types the importer accepts: PDF plus everything ImageIO can read (JPEG, PNG, HEIC, TIFF, WEBP, GIF, BMP, RAW…).
    public static var contentTypes: [UTType] { [.pdf, .image] }

    public static func canImport(_ url: URL) -> Bool {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return t.conforms(to: .pdf) || t.conforms(to: .image)
    }

    /// One open file, read a page at a time. A long PDF is never rendered whole: each page is decoded when asked
    /// for, so the caller decides how many wait in memory at once.
    public final class Reader {
        public let name: String
        /// PDF pages, the images of a multi-page TIFF, or 1 for any other image.
        public let count: Int
        private let pdf: PDFDocument?
        private let source: CGImageSource?
        private let pdfDPI: Int

        /// Nil when the file cannot be read as a PDF or an image.
        public init?(_ url: URL, pdfDPI: Int = 300) {
            name = url.deletingPathExtension().lastPathComponent
            self.pdfDPI = pdfDPI
            let type = UTType(filenameExtension: url.pathExtension.lowercased())
            if type?.conforms(to: .pdf) == true {
                guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { return nil }
                pdf = doc; source = nil; count = doc.pageCount
            } else {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else { return nil }
                pdf = nil; source = src
                count = type?.conforms(to: .tiff) == true ? CGImageSourceGetCount(src) : 1
            }
        }

        /// Page `index` (0-based); nil when it cannot be decoded. PDFs are rendered at `pdfDPI` (capped so a page
        /// side stays ≤ 6000 px).
        public func page(_ index: Int) -> Source? {
            guard index >= 0, index < count else { return nil }
            if let pdf {
                guard let page = pdf.page(at: index), let r = Importer.renderPDFPage(page, dpi: pdfDPI) else { return nil }
                return Source(image: r.0, dpi: r.1, fromPDF: true, name: name)
            }
            guard let source, let img = Importer.uprightImage(source, index: index) else { return nil }
            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let dpi = (props?[kCGImagePropertyDPIWidth] as? NSNumber)?.intValue ?? 0
            // Phone photos report 72 dpi: use an estimate that keeps a page about letter-sized in the PDF.
            let est = max(150, min(600, Int(Double(max(img.width, img.height)) / 11.0)))
            return Source(image: Importer.flattenOnWhite(img), dpi: dpi >= 150 ? dpi : est, fromPDF: false, name: name)
        }
    }

    /// Every page of one file at once (small files, tests and the command-line tool; the app reads page by page).
    public static func load(_ url: URL, pdfDPI: Int = 300) -> [Source] {
        guard let r = Reader(url, pdfDPI: pdfDPI) else { return [] }
        return (0..<r.count).compactMap { r.page($0) }
    }

    /// The image with its EXIF/TIFF orientation applied (photos taken sideways come out upright).
    static func uprightImage(_ src: CGImageSource, index: Int) -> CGImage? {
        let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any]
        let w = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true,
                                     kCGImageSourceThumbnailMaxPixelSize: max(w, h, 1)]
        return CGImageSourceCreateThumbnailAtIndex(src, index, opts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, index, nil)
    }

    /// Transparent areas (PNG/HEIC with alpha) become white paper instead of black.
    static func flattenOnWhite(_ img: CGImage) -> CGImage {
        let alpha = img.alphaInfo
        guard alpha != .none && alpha != .noneSkipLast && alpha != .noneSkipFirst else { return img }
        let w = img.width, h = img.height
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return img }
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage() ?? img
    }

    static func renderPDFPage(_ page: PDFPage, dpi: Int) -> (CGImage, Int)? {
        let box = page.bounds(for: .cropBox)
        let rotated = page.rotation % 180 != 0
        let wPt = rotated ? box.height : box.width, hPt = rotated ? box.width : box.height
        guard wPt > 0, hPt > 0 else { return nil }
        var scale = Double(dpi) / 72
        let maxSide = 6000.0
        if max(wPt, hPt) * scale > maxSide { scale = maxSide / max(wPt, hPt) }
        let w = Int((wPt * scale).rounded()), h = Int((hPt * scale).rounded())
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.interpolationQuality = .high
        c.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: c)   // applies the page's own rotation
        guard let img = c.makeImage() else { return nil }
        return (img, Int((scale * 72).rounded()))
    }
}

extension PageProcessor {
    /// An imported page: no scanner-specific steps (no feed turn, no padding trim, no backing-based crop). Edges are
    /// found with the flatbed/photo detector when `detectEdges` is on (photos of documents); PDFs are kept whole.
    /// The full image is kept as the original, so Adjust Edges can always move the corners afterwards.
    public static func processImported(_ src: Importer.Source, settings s: ScanSettings, detectEdges: Bool,
                                       control: OCRControl = .none) -> ScannedPage {
        var ps = s
        ps.feed = .topFirst          // baseRotation 0
        ps.autoCrop = false
        ps.skipBlankPages = false    // never hide an imported page; blank ones are only pre-unselected
        var quad: FlatbedQuad?
        var input = src.image
        // Only trust a detected outline that covers a good part of the photo: on an image that already is the page
        // (a scan, a screenshot) the detector would otherwise pick an inner box such as a sticker or a table.
        // Edges are found on a ~1000 px copy (2–3× faster, same normalized corners) and applied to the full image.
        let probe = downscale(src.image, maxSide: 1000, gray: false) ?? src.image
        if detectEdges, !src.fromPDF, let q = FlatbedDetect.detectBest(probe), q.source != .full, quadArea(q.tuple) >= 0.3,
           let cut = FlatbedDetect.perspectiveCorrect(src.image, q), cut.width > 150, cut.height > 150 {
            quad = q; input = cut
        }
        var p = process(ScanFrame(image: input, side: 0, dpi: src.dpi), settings: ps, imported: true, control: control)
        p.original = jpegData(src.image, quality: 0.9)
        p.cropQuad = quad?.corners
        p.info = (p.info.isEmpty ? "" : p.info + " · ") + String(localized: "Imported", bundle: .main)
        return p
    }
}
