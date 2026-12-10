import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import ScanCore

/// A save is all or nothing: a destination that fills up or drops must give an error and leave nothing half-written,
/// so the app keeps the pages. (Before, a PDF cut short by a full disk was reported as saved and the batch was cleared.)
final class SafeSaveTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("scanexus-safesave-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let v = volume { _ = Self.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", v.path]) }
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Helpers

    var volume: URL?

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit(); return p.terminationStatus
    }

    /// A 4 MB disk image mounted inside the test folder: the smallest real "disk that fills up".
    func tinyVolume() throws -> URL {
        let dmg = dir.appendingPathComponent("tiny.dmg"), mount = dir.appendingPathComponent("tinyvol", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        guard Self.run("/usr/bin/hdiutil", ["create", "-size", "4m", "-fs", "HFS+", "-volname", "scanexus_tiny", "-quiet", dmg.path]) == 0,
              Self.run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, dmg.path]) == 0 else {
            throw XCTSkip("could not create a small test volume with hdiutil")
        }
        volume = mount
        return mount
    }

    /// A page of random colour noise: it barely compresses, so a few of them outgrow the small volume.
    func noisePage(sheet: Int = 0, width: Int = 1200, height: Int = 1500) -> ScannedPage {
        var px = [UInt8](repeating: 0, count: width * height * 3)
        px.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        let img = try! SaneDevice.cgImagePublic(Data(px), width: width, height: height, bpl: width * 3, components: 3)
        var p = ScannedPage(image: img, dpi: 200, side: 0); p.sheet = sheet
        return p
    }

    func smallPage(_ text: String, sheet: Int = 0) -> ScannedPage {
        var s = ScanSettings(); s.dpi = 100; s.duplex = false
        var p = ScannedPage(image: SimulatedScanner.synthetic(sheets: 1, settings: s)[0].image, dpi: 100, side: 0)
        p.text = [TextLine(text: text, x: 0.1, y: 0.8, w: 0.5, h: 0.03)]; p.sheet = sheet
        return p
    }

    func output(_ folder: URL, format: OutputFormat = .pdf, append: Bool = false, name: String = "{title}") -> OutputSettings {
        var o = OutputSettings(); o.folder = folder.path; o.subfolder = ""; o.format = format
        o.naming = NamingTemplate(segments: [name]); o.appendToExistingPDF = append
        return o
    }

    func files(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    // MARK: A full disk

    func testWritingAPDFToAFullVolumeThrowsAndLeavesNoFile() throws {
        let vol = try tinyVolume()
        let pages = (0..<6).map { _ in noisePage() }
        let complete = try PDFWriter.pdfData(pages, title: "big")
        XCTAssertGreaterThan(complete.count, 6_000_000, "the document must be larger than the 4 MB volume for this test to mean anything")
        let url = vol.appendingPathComponent("big.pdf")
        XCTAssertThrowsError(try PDFWriter.write(pages, to: url, title: "big"), "a PDF that does not fit must be an error")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "no truncated file is left behind")
    }

    func testSaveToAFullVolumeThrowsAndWritesNothing() throws {
        let vol = try tinyVolume()
        let dest = vol.appendingPathComponent("Scans", isDirectory: true)
        // One file per sheet: the first would fit, the batch as a whole does not.
        let pages = (0..<6).map { noisePage(sheet: $0) }
        XCTAssertThrowsError(try OutputWriter.save(pages, output: output(dest, format: .pdfPerSheet, name: "{seq}"),
                                                   context: NamingContext(title: "x"), firstSequence: 1)) { error in
            XCTAssertFalse(error is PartialSaveError, "nothing was put in place, so this is a plain failure")
        }
        XCTAssertEqual(files(dest), [], "a save that fails while writing leaves the destination as it was")
    }

    func testImagesToAFullVolumeThrow() throws {
        let vol = try tinyVolume()
        let pages = (0..<3).map { noisePage(sheet: $0) }
        XCTAssertThrowsError(try OutputWriter.save(pages, output: output(vol, format: .png, name: "{seq}"),
                                                   context: NamingContext(title: "x"), firstSequence: 1))
        XCTAssertEqual(files(vol).filter { $0.hasSuffix(".png") }, [])
    }

    func testAppendingOnAFullVolumeKeepsTheOriginal() throws {
        let vol = try tinyVolume()
        let o = output(vol, append: true)
        let first = try OutputWriter.save([smallPage("ALPHA")], output: o, context: NamingContext(title: "Doc"), firstSequence: 1)
        let before = try Data(contentsOf: first.urls[0])
        let big = (0..<6).map { _ in noisePage() }
        XCTAssertThrowsError(try OutputWriter.save(big, output: o, context: NamingContext(title: "Doc"), firstSequence: 1))
        XCTAssertEqual(try Data(contentsOf: first.urls[0]), before, "the existing PDF is untouched")
        XCTAssertEqual(files(vol).filter { $0.hasSuffix(".pdf") }, ["Doc.pdf"], "and no numbered copy appears")
    }

    // MARK: What a save reports

    func testResultListsThePagesThatWereSaved() throws {
        let pages = [smallPage("A", sheet: 0), smallPage("B", sheet: 1)]
        let r = try OutputWriter.save(pages, output: output(dir, format: .pdfPerSheet, name: "{seq}"), context: NamingContext(title: "x"), firstSequence: 5)
        XCTAssertEqual(r.savedPageIDs, Set(pages.map(\.id)))
        XCTAssertEqual(r.urls.map(\.lastPathComponent), ["005.pdf", "006.pdf"])
        XCTAssertEqual(r.lastSequence, 6)
    }

    func testAFailureWhilePuttingFilesInPlaceReportsWhatWasSaved() throws {
        // The second file's subfolder cannot be created (a plain file is in the way), so the save stops after the first.
        try Data("x".utf8).write(to: dir.appendingPathComponent("B"))
        var o = output(dir, format: .pdfPerSheet, name: "{seq}"); o.subfolder = "{supplier}"
        var a = smallPage("A", sheet: 0), b = smallPage("B", sheet: 1)
        var da = DocDetails(); da.supplier = "A"; a.details = da
        var db = DocDetails(); db.supplier = "B"; b.details = db
        XCTAssertThrowsError(try OutputWriter.save([a, b], output: o, context: NamingContext(title: "x"), firstSequence: 1)) { error in
            guard let partial = error as? PartialSaveError else { return XCTFail("expected a partial save, got \(error)") }
            XCTAssertEqual(partial.partial.savedPageIDs, [a.id], "only the first page is in a file")
            XCTAssertEqual(partial.partial.urls.map(\.lastPathComponent), ["001.pdf"])
        }
        XCTAssertEqual(files(dir.appendingPathComponent("A")), ["001.pdf"])
    }

    // MARK: One file per sheet with "combine"

    func testOneFilePerSheetWithTheSameNameWritesOneFilePerSheet() throws {
        // "Combine with an existing PDF" must only add to files that were there before this save.
        let pages = (0..<3).map { smallPage("S\($0)", sheet: $0) }
        let r = try OutputWriter.save(pages, output: output(dir, format: .pdfPerSheet, append: true), context: NamingContext(title: "Recibos"), firstSequence: 1)
        XCTAssertEqual(r.urls.map(\.lastPathComponent), ["Recibos.pdf", "Recibos (2).pdf", "Recibos (3).pdf"])
        XCTAssertTrue(r.appended.isEmpty)
        XCTAssertEqual(r.urls.map { PDFDocument(url: $0)?.pageCount }, [1, 1, 1])
    }

    func testSeveralSheetsAddedToAnExistingPDFAllArrive() throws {
        let o = output(dir, format: .pdfPerSheet, append: true)
        let first = try OutputWriter.save([smallPage("OLD")], output: o, context: NamingContext(title: "Recibos"), firstSequence: 1)
        let r = try OutputWriter.save((0..<3).map { smallPage("NEW\($0)", sheet: $0) }, output: o, context: NamingContext(title: "Recibos"), firstSequence: 1)
        XCTAssertEqual(r.urls, first.urls)
        XCTAssertEqual(r.appended, first.urls)
        let doc = try XCTUnwrap(PDFDocument(url: first.urls[0]))
        XCTAssertEqual(doc.pageCount, 4)
        XCTAssertEqual((0..<4).map { doc.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }, ["OLD", "NEW0", "NEW1", "NEW2"])
        XCTAssertEqual(files(dir), ["Recibos.pdf"])
    }

    // MARK: Signed PDFs and metadata

    func testASignedPDFIsNeverRewritten() throws {
        // Adding pages rewrites the file, which would silently invalidate a digital signature.
        let signed = dir.appendingPathComponent("Contrato.pdf")
        var data = try PDFWriter.pdfData([smallPage("SIGNED")], title: "Contrato")
        data.append(Data("\n% << /Type /Sig /ByteRange [0 100 200 300] >>\n".utf8))
        try data.write(to: signed)
        let r = try OutputWriter.save([smallPage("NEW")], output: output(dir, append: true), context: NamingContext(title: "Contrato"), firstSequence: 1)
        XCTAssertEqual(r.appendFailed, [signed])
        XCTAssertEqual(r.urls.map(\.lastPathComponent), ["Contrato (2).pdf"])
        XCTAssertEqual(try Data(contentsOf: signed), data, "the signed file is byte for byte the same")
    }

    func testImageFilesCarryTheirOwnDateAndTheAppName() throws {
        var o = output(dir, format: .jpeg, name: "{seq}")
        o.jpegQuality = 0.8
        var early = smallPage("A", sheet: 0), late = smallPage("B", sheet: 1)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        var d1 = DocDetails(); d1.date = cal.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 12)); early.details = d1
        var d2 = DocDetails(); d2.date = cal.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12)); late.details = d2
        var c = NamingContext(title: "x"); c.dateFollowsDocument = true
        let r = try OutputWriter.save([early, late], output: o, context: c, firstSequence: 1)
        func exif(_ url: URL) -> (date: String?, software: String?) {
            let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let e = props?[kCGImagePropertyExifDictionary] as? [CFString: Any], t = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            return (e?[kCGImagePropertyExifDateTimeOriginal] as? String, t?[kCGImagePropertyTIFFSoftware] as? String)
        }
        XCTAssertEqual(exif(r.urls[0]).date?.prefix(10), "2026:10:03")
        XCTAssertEqual(exif(r.urls[1]).date?.prefix(10), "2026:11:20", "each file carries the date of its own document")
        XCTAssertEqual(exif(r.urls[0]).software, "Scanexus")
    }

    func testFileNamesNeverCarryControlCharacters() {
        let name = PDFWriter.filename(template: "Scan\r\nSet-Cookie: x\u{7f}")
        XCTAssertFalse(name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f })
    }
}
