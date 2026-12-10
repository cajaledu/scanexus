import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct SaveResult: Sendable {
    public var urls: [URL]
    public var lastSequence: Int
    /// Files that already existed and received the new pages (append mode). Subset of `urls`.
    public var appended: [URL] = []
    /// Existing files that could not be appended to (unreadable, protected or signed); a new copy was written instead.
    public var appendFailed: [URL] = []
    /// The pages that are in the files of `urls`.
    public var savedPageIDs: Set<UUID> = []
}

/// A save that stopped while putting the finished files in place. The files in `partial.urls` are complete and hold
/// the pages in `partial.savedPageIDs`; the other pages were not saved and must stay in the batch.
public struct PartialSaveError: Error, LocalizedError {
    public var partial: SaveResult
    public var underlying: Error
    public var errorDescription: String? { underlying.localizedDescription }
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
            let c = context.forFile(g, sequence: firstSequence + i)
            return output.naming.render(c) + "." + output.format.fileExtension
        }
    }

    /// The document details of a file: those of its first page that has any.
    public static func details(of group: [ScannedPage]) -> DocDetails? { group.lazy.compactMap(\.details).first }

    /// The page that carries the details of the file containing page `id`: the first INCLUDED page of that file,
    /// because only included pages are saved and named. A blank, unselected first page never owns the details.
    public static func detailsLead(for id: UUID, pages: [ScannedPage], included: Set<UUID>, format: OutputFormat) -> UUID? {
        let group = groups(pages, format: format).first { $0.contains { $0.id == id } }
        return group?.first { included.contains($0.id) }?.id
    }

    public static func destination(_ output: OutputSettings, _ context: NamingContext) -> URL {
        var dir = output.folderURL
        let sub = NamingTemplate.renderPath(output.subfolder, context)
        if !sub.isEmpty { dir = dir.appendingPathComponent(sub, isDirectory: true) }
        return dir
    }

    /// Saves in two steps so a failure never leaves half a batch behind:
    /// 1. every file is written complete into a temporary folder on the destination volume (nothing in the
    ///    destination changes; a full disk or a dropped share fails here);
    /// 2. the finished files are moved into place.
    /// Throws the original error when nothing was put in place, or `PartialSaveError` when step 2 stopped part-way.
    public static func save(_ pages: [ScannedPage], output: OutputSettings, context: NamingContext,
                            firstSequence: Int, photoDate: Date? = nil) throws -> SaveResult {
        let fm = FileManager.default
        let ext = output.format.fileExtension
        struct Job { var pages: [ScannedPage]; var dir: URL; var base: String; var appendTo: URL?; var seq: Int; var staged: URL? }
        // Plan first: names, folders and which existing PDFs receive pages are decided before anything is written,
        // so a file made by this save is never mistaken for one that "already existed".
        var jobs: [Job] = []
        var seq = firstSequence
        for group in groups(pages, format: output.format) {
            let c = context.forFile(group, sequence: seq)
            // The subfolder may use document details ({supplier}, {docdate:yyyy}), so it is resolved per file.
            let dir = destination(output, c)
            let base = output.naming.render(c)
            let existing = dir.appendingPathComponent(base).appendingPathExtension(ext)
            let append = output.format.isPDF && output.appendToExistingPDF && fm.fileExists(atPath: existing.path)
            jobs.append(Job(pages: group, dir: dir, base: base, appendTo: append ? existing : nil, seq: seq))
            seq += 1
        }
        guard !jobs.isEmpty else { return SaveResult(urls: [], lastSequence: firstSequence - 1) }

        try fm.createDirectory(at: output.folderURL, withIntermediateDirectories: true)
        let stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: output.folderURL, create: true)
        defer { try? fm.removeItem(at: stage) }

        // Stage. Several files headed for the same existing PDF are added to it one after another.
        var merged: [URL: URL] = [:]          // existing PDF -> its staged, merged copy
        var appendFailed: [URL] = []
        for i in jobs.indices {
            let file = stage.appendingPathComponent("\(i).\(ext)")
            if let target = jobs[i].appendTo, !appendFailed.contains(target) {
                do {
                    let data = try PDFWriter.mergedData(appending: jobs[i].pages, to: merged[target] ?? target, jpegQuality: output.jpegQuality)
                    let out = merged[target] ?? file
                    try PDFWriter.writeChecked(data, to: out)
                    merged[target] = out
                    continue
                } catch where merged[target] == nil && !Self.isOutOfSpace(error) {
                    appendFailed.append(target)   // damaged, protected or signed: keep the scan as a new copy
                }
            }
            jobs[i].appendTo = nil
            if output.format.isPDF {
                try PDFWriter.write(jobs[i].pages, to: file, title: jobs[i].base, jpegQuality: output.jpegQuality)
            } else {
                let c = context.forFile(jobs[i].pages, sequence: jobs[i].seq)
                try PDFWriter.writeChecked(imageData(jobs[i].pages[0], format: output.format, quality: output.jpegQuality,
                                                     title: context.title, date: photoDate ?? c.date), to: file)
            }
            jobs[i].staged = file
        }

        // Put in place.
        var result = SaveResult(urls: [], lastSequence: firstSequence - 1, appendFailed: appendFailed)
        do {
            for (target, file) in merged.sorted(by: { $0.key.path < $1.key.path }) {
                _ = try fm.replaceItemAt(target, withItemAt: file)
                result.appended.append(target)
                for j in jobs where j.appendTo == target { result.savedPageIDs.formUnion(j.pages.map(\.id)); result.lastSequence = max(result.lastSequence, j.seq) }
            }
            for j in jobs {
                if let target = j.appendTo {
                    if !result.urls.contains(target) { result.urls.append(target) }
                    continue
                }
                guard let file = j.staged else { continue }
                try fm.createDirectory(at: j.dir, withIntermediateDirectories: true)
                let url = PDFWriter.uniqueURL(dir: j.dir, base: j.base, ext: ext)
                try fm.moveItem(at: file, to: url)
                result.urls.append(url)
                result.savedPageIDs.formUnion(j.pages.map(\.id)); result.lastSequence = max(result.lastSequence, j.seq)
            }
        } catch {
            if result.savedPageIDs.isEmpty { throw error }
            result.urls = result.urls.filter { fm.fileExists(atPath: $0.path) }
            throw PartialSaveError(partial: result, underlying: error)
        }
        return result
    }

    static func isOutOfSpace(_ error: Error) -> Bool {
        let e = error as NSError
        return (e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError) || (e.domain == NSPOSIXErrorDomain && e.code == Int(ENOSPC))
            || ((e.userInfo[NSUnderlyingErrorKey] as? NSError).map { $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC) } ?? false)
    }

    /// One page as an image file, complete in memory (written by the caller, so a failed write is always an error).
    static func imageData(_ p: ScannedPage, format: OutputFormat, quality: Double, title: String, date: Date) throws -> Data {
        let type: UTType = switch format { case .heic: .heic; case .png: .png; case .tiff: .tiff; default: .jpeg }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let stamp = f.string(from: date)
        var tiff: [CFString: Any] = [kCGImagePropertyTIFFSoftware: AppInfo.name, kCGImagePropertyTIFFDateTime: stamp]
        if !title.isEmpty { tiff[kCGImagePropertyTIFFImageDescription] = title }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyDPIWidth: p.dpi, kCGImagePropertyDPIHeight: p.dpi,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: stamp, kCGImagePropertyExifDateTimeDigitized: stamp],
            kCGImagePropertyTIFFDictionary: tiff,
        ]
        CGImageDestinationAddImage(dst, p.image, props as CFDictionary)
        guard CGImageDestinationFinalize(dst), out.length > 0 else { throw CocoaError(.fileWriteUnknown) }
        return out as Data
    }

    static func writeImage(_ p: ScannedPage, to url: URL, format: OutputFormat, quality: Double, title: String, date: Date) throws {
        try PDFWriter.writeChecked(imageData(p, format: format, quality: quality, title: title, date: date), to: url)
    }
}
