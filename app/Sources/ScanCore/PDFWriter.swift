import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Writes pages as a PDF with JPEG-compressed images and an invisible OCR text layer (searchable / selectable).
public enum PDFWriter {
    public static func write(_ pages: [ScannedPage], to url: URL, title: String, jpegQuality: Double = 0.75) throws {
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Scanexus"]
        guard let ctx = CGContext(url as CFURL, mediaBox: nil, info as CFDictionary) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for p in pages {
            let wPt = Double(p.image.width) / Double(p.dpi) * 72
            let hPt = Double(p.image.height) / Double(p.dpi) * 72
            var box = CGRect(x: 0, y: 0, width: wPt, height: hPt)
            ctx.beginPage(mediaBox: &box)
            let img = compressed(p.image, quality: jpegQuality) ?? p.image
            ctx.draw(img, in: box)
            drawInvisibleText(p.text, in: box, ctx: ctx)
            ctx.endPage()
        }
        ctx.closePDF()
    }

    /// Adds `pages` to the end of the existing PDF at `url`, keeping its pages, text layer and title. The result is
    /// written to a temporary file and swapped in only when complete, so a failure never damages the original.
    public static func append(_ pages: [ScannedPage], to url: URL, jpegQuality: Double = 0.75) throws {
        guard let doc = PDFDocument(url: url), !doc.isLocked, !doc.isEncrypted else { throw CocoaError(.fileReadCorruptFile) }
        let fm = FileManager.default
        let tmpDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: tmpDir) }
        let newPart = tmpDir.appendingPathComponent("new.pdf")
        let title = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String) ?? url.deletingPathExtension().lastPathComponent
        try write(pages, to: newPart, title: title, jpegQuality: jpegQuality)
        guard let add = PDFDocument(url: newPart) else { throw CocoaError(.fileReadCorruptFile) }
        let before = doc.pageCount
        for i in 0..<add.pageCount { if let p = add.page(at: i) { doc.insert(p, at: doc.pageCount) } }
        guard doc.pageCount == before + add.pageCount else { throw CocoaError(.fileWriteUnknown) }
        let merged = tmpDir.appendingPathComponent("merged.pdf")
        guard doc.write(to: merged) else { throw CocoaError(.fileWriteUnknown) }
        _ = try fm.replaceItemAt(url, withItemAt: merged)
    }

    /// Re-wraps the image as a JPEG-backed CGImage so Quartz embeds DCT data directly (small files).
    /// Pure black & white pages stay lossless (Flate), which is smaller and sharper for text.
    static func compressed(_ img: CGImage, quality: Double) -> CGImage? {
        if isBilevel(img) { return nil }
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dst), let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func isBilevel(_ img: CGImage) -> Bool {
        guard img.colorSpace?.model == .monochrome, let d = img.dataProvider?.data,
              let p = CFDataGetBytePtr(d) else { return false }
        let n = CFDataGetLength(d)
        var i = 0
        while i < n { if p[i] != 0 && p[i] != 255 { return false }; i += 97 }
        return true
    }

    static func drawInvisibleText(_ lines: [TextLine], in box: CGRect, ctx: CGContext) {
        guard !lines.isEmpty else { return }
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for l in lines {
            let r = CGRect(x: box.width * l.x, y: box.height * l.y, width: box.width * l.w, height: box.height * l.h)
            guard r.width > 1, r.height > 1 else { continue }
            let font = CTFontCreateWithName("Helvetica" as CFString, r.height * 0.85, nil)
            let attr = NSAttributedString(string: l.text, attributes: [.init(kCTFontAttributeName as String): font])
            let line = CTLineCreateWithAttributedString(attr)
            let natural = CTLineGetTypographicBounds(line, nil, nil, nil)
            guard natural > 0 else { continue }
            ctx.textMatrix = CGAffineTransform(scaleX: r.width / natural, y: 1)
            ctx.textPosition = CGPoint(x: r.minX, y: r.minY + r.height * 0.15)
            CTLineDraw(line, ctx)
        }
        ctx.restoreGState()
    }

    /// Expands a filename template: {date} {time} {n}
    public static func filename(template: String, date: Date = Date()) -> String {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        let tf = DateFormatter(); tf.dateFormat = "HHmmss"
        var s = template.replacingOccurrences(of: "{date}", with: df.string(from: date))
            .replacingOccurrences(of: "{time}", with: tf.string(from: date))
        s = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return s.isEmpty ? "Scan \(df.string(from: date)) \(tf.string(from: date))" : s
    }

    /// Returns a URL in `dir` that does not overwrite an existing file.
    public static func uniqueURL(dir: URL, base: String, ext: String = "pdf") -> URL {
        var url = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) (\(i))").appendingPathExtension(ext); i += 1
        }
        return url
    }
}
