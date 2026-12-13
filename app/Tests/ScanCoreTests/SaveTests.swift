import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import ScanCore

/// Saving: same-name PDFs get a numbered copy by default, or receive the new pages when "combine" is on.
final class SaveTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("folio-save-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func page(_ text: String) -> ScannedPage {
        var s = ScanSettings(); s.dpi = 100; s.duplex = false
        let frame = SimulatedScanner.synthetic(sheets: 1, settings: s)[0]
        var p = ScannedPage(image: frame.image, dpi: 100, side: 0)
        p.text = [TextLine(text: text, x: 0.1, y: 0.8, w: 0.5, h: 0.03)]
        return p
    }

    func output(append: Bool) -> OutputSettings {
        var o = OutputSettings()
        o.folder = dir.path
        o.subfolder = ""
        o.format = .pdf
        o.naming = NamingTemplate(segments: ["{title}"])
        o.appendToExistingPDF = append
        return o
    }

    func context() -> NamingContext { NamingContext(title: "Ventas Tienda Ejemplo") }

    func pdfText(_ url: URL) -> String { PDFDocument(url: url)?.string ?? "" }

    func testDefaultWritesNumberedCopy() throws {
        let o = output(append: false)
        let a = try OutputWriter.save([page("ALPHA")], output: o, context: context(), firstSequence: 1)
        let b = try OutputWriter.save([page("BRAVO")], output: o, context: context(), firstSequence: 1)
        XCTAssertEqual(a.urls.first?.lastPathComponent, "Ventas Tienda Ejemplo.pdf")
        XCTAssertEqual(b.urls.first?.lastPathComponent, "Ventas Tienda Ejemplo (2).pdf")
        XCTAssertTrue(b.appended.isEmpty)
        XCTAssertEqual(PDFDocument(url: a.urls[0])?.pageCount, 1, "the original is untouched")
    }

    func testAppendAddsPagesToExistingPDF() throws {
        let o = output(append: true)
        let a = try OutputWriter.save([page("ALPHA")], output: o, context: context(), firstSequence: 1)
        let b = try OutputWriter.save([page("BRAVO"), page("CHARLIE")], output: o, context: context(), firstSequence: 1)
        XCTAssertEqual(b.urls, a.urls)
        XCTAssertEqual(b.appended, a.urls)
        let doc = try XCTUnwrap(PDFDocument(url: a.urls[0]))
        XCTAssertEqual(doc.pageCount, 3)
        // Page order and the searchable text layer are kept for old and new pages.
        XCTAssertTrue(doc.page(at: 0)?.string?.contains("ALPHA") == true)
        XCTAssertTrue(doc.page(at: 1)?.string?.contains("BRAVO") == true)
        XCTAssertTrue(doc.page(at: 2)?.string?.contains("CHARLIE") == true)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".pdf") }
        XCTAssertEqual(files, ["Ventas Tienda Ejemplo.pdf"], "no extra copies or temporary files are left")
    }

    func testAppendWithNoExistingFileWritesNewFile() throws {
        let r = try OutputWriter.save([page("ALPHA")], output: output(append: true), context: context(), firstSequence: 1)
        XCTAssertEqual(r.urls.first?.lastPathComponent, "Ventas Tienda Ejemplo.pdf")
        XCTAssertTrue(r.appended.isEmpty)
    }

    func testDamagedExistingFileFallsBackToNewCopy() throws {
        let bad = dir.appendingPathComponent("Ventas Tienda Ejemplo.pdf")
        try Data("not a pdf".utf8).write(to: bad)
        let r = try OutputWriter.save([page("ALPHA")], output: output(append: true), context: context(), firstSequence: 1)
        XCTAssertEqual(r.appendFailed, [bad])
        XCTAssertEqual(r.urls.first?.lastPathComponent, "Ventas Tienda Ejemplo (2).pdf")
        XCTAssertEqual(try Data(contentsOf: bad), Data("not a pdf".utf8), "the damaged file is left as it was")
    }

    func testSettingIsSavedWithPresetsAndOldPresetsDecode() throws {
        var o = OutputSettings(); o.appendToExistingPDF = true
        let back = try JSONDecoder().decode(OutputSettings.self, from: JSONEncoder().encode(o))
        XCTAssertTrue(back.appendToExistingPDF)
        let old = try JSONDecoder().decode(OutputSettings.self, from: Data(#"{"format":"pdf"}"#.utf8))
        XCTAssertFalse(old.appendToExistingPDF, "off by default for presets saved before the option existed")
    }
}

final class PresetStoreTests: XCTestCase {
    func testADamagedPresetFileIsKeptBeforeTheFactoryPresetsReplaceIt() throws {
        try FileManager.default.createDirectory(at: PresetStore.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: PresetStore.url)
        XCTAssertEqual(PresetStore.load().count, Preset.starters.count)
        let kept = try FileManager.default.contentsOfDirectory(atPath: PresetStore.url.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("presets.damaged-") }
        XCTAssertFalse(kept.isEmpty, "the damaged file must be copied aside")
        try? FileManager.default.removeItem(at: PresetStore.url)
    }
}
