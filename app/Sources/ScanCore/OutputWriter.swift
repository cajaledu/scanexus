import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct SaveResult: Sendable {
    public var urls: [URL]
    public var lastSequence: Int
    /// Files that already existed and received the new pages (append mode). Subset of `urls`.
    public var appended: [URL] = []
    /// Existing files that could not be appended to (unreadable or protected); a new copy was written instead.
    public var appendFailed: [URL] = []
}

/// Writes included pages according to the output settings and the name builder.
public enum OutputWriter {
    /// Groups pages into files: one PDF, one PDF per physical sheet, or one image per page.
    public static func groups(_ pages: [ScannedPage], format: OutputFormat) -> [[ScannedPage]] {
        switch format {
        case .pdf: return pages.isEmpty ? [] : [pages]
        case .pdfPerSheet:
            var out: [[ScannedPage]] = []; var last: Int?
            for p in pages {
                if p.sheet == last, !out.isEmpty { out[out.count - 1].append(p) } else { out.append([p]) }
                last = p.sheet
            }
            return out
        default: return pages.map { [$0] }
        }
    }

    /// The file names a save would produce (for the live preview), without writing anything.
    public static func previewNames(groups: [[ScannedPage]], output: OutputSettings, context: NamingContext, firstSequence: Int) -> [String] {
        let gs = groups.isEmpty ? [[]] : groups
        return gs.enumerated().map { i, g in
            var c = context; c.sequence = firstSequence + i; c.doc = details(of: g)
            if !g.isEmpty { c.pages = g.count }
            return output.naming.render(c) + "." + output.format.fileExtension
        }
    }

    /// The document details of a file: those of its first page that has any.
    public static func details(of group: [ScannedPage]) -> DocDetails? { group.lazy.compactMap(\.details).first }

    public static func destination(_ output: OutputSettings, _ context: NamingContext) -> URL {
        var dir = output.folderURL
        let sub = NamingTemplate.renderPath(output.subfolder, context)
        if !sub.isEmpty { dir = dir.appendingPathComponent(sub, isDirectory: true) }
        return dir
    }

    public static func save(_ pages: [ScannedPage], output: OutputSettings, context: NamingContext,
                            firstSequence: Int, photoDate: Date? = nil) throws -> SaveResult {
        var urls: [URL] = [], appended: [URL] = [], appendFailed: [URL] = []
        var seq = firstSequence
        for group in groups(pages, format: output.format) {
            var c = context; c.sequence = seq; c.pages = group.count; c.doc = details(of: group)
            // The subfolder may use document details ({supplier}, {docdate:yyyy}), so it is resolved per file.
            let dir = destination(output, c)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let base = output.naming.render(c)
            let existing = dir.appendingPathComponent(base).appendingPathExtension(output.format.fileExtension)
            if output.format.isPDF && output.appendToExistingPDF && FileManager.default.fileExists(atPath: existing.path) {
                do {
                    try PDFWriter.append(group, to: existing, jpegQuality: output.jpegQuality)
                    urls.append(existing); appended.append(existing); seq += 1
                    continue
                } catch {
                    appendFailed.append(existing)   // fall through: keep the scan as a new copy
                }
            }
            let url = PDFWriter.uniqueURL(dir: dir, base: base, ext: output.format.fileExtension)
            if output.format.isPDF {
                try PDFWriter.write(group, to: url, title: base, jpegQuality: output.jpegQuality)
            } else {
                try writeImage(group[0], to: url, format: output.format, quality: output.jpegQuality,
                               title: context.title, date: photoDate ?? context.date)
            }
            urls.append(url); seq += 1
        }
        return SaveResult(urls: urls, lastSequence: seq - 1, appended: appended, appendFailed: appendFailed)
    }

    static func writeImage(_ p: ScannedPage, to url: URL, format: OutputFormat, quality: Double, title: String, date: Date) throws {
        let type: UTType = switch format { case .heic: .heic; case .png: .png; case .tiff: .tiff; default: .jpeg }
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let stamp = f.string(from: date)
        var tiff: [CFString: Any] = [kCGImagePropertyTIFFSoftware: "DRScan", kCGImagePropertyTIFFDateTime: stamp]
        if !title.isEmpty { tiff[kCGImagePropertyTIFFImageDescription] = title }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyDPIWidth: p.dpi, kCGImagePropertyDPIHeight: p.dpi,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: stamp, kCGImagePropertyExifDateTimeDigitized: stamp],
            kCGImagePropertyTIFFDictionary: tiff,
        ]
        CGImageDestinationAddImage(dst, p.image, props as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw CocoaError(.fileWriteUnknown) }
    }
}
