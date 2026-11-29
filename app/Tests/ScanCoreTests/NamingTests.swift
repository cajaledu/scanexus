import XCTest
@testable import ScanCore

final class NamingTests: XCTestCase {
    let day = { () -> Date in var c = DateComponents(); c.year = 2026; c.month = 11; c.day = 17; c.hour = 9; c.minute = 5; c.second = 7
        return Calendar(identifier: .gregorian).date(from: c)! }()

    func testDocumentDefault() {
        let c = NamingContext(date: day, title: "Reporte de ventas")
        XCTAssertEqual(NamingTemplate.documentDefault.render(c), "2026-11-17 – Reporte de ventas")
    }

    func testEmptySegmentDropsWithSeparator() {
        let c = NamingContext(date: day, title: "")
        XCTAssertEqual(NamingTemplate.documentDefault.render(c), "2026-11-17")
    }

    func testImmiFlowPhotoStructure() {
        var c = NamingContext(date: day, title: "Álbum abuela", location: "", source: "DR-C225")
        c.sequence = 7
        XCTAssertEqual(NamingTemplate.photoDefault.render(c), "2026.11.17 – Álbum abuela – DR-C225_007")
        c.location = "Santiago"
        XCTAssertEqual(NamingTemplate.photoDefault.render(c), "2026.11.17 – Álbum abuela – Santiago – DR-C225_007")
    }

    func testMixedLiteralAndFormatsAndSanitize() {
        let t = NamingTemplate(segments: ["Invoice {date:dd-MM-yyyy}", "{title}", "{seq:4}"], separator: "_")
        var c = NamingContext(date: day, title: "Caja: turno/noche?")
        c.sequence = 12
        XCTAssertEqual(t.render(c), "Invoice 17-11-2026_Caja turno o noche_0012")
    }

    func testLongNamesAllowed() {
        let long = String(repeating: "Contrato de arrendamiento ", count: 6)
        let c = NamingContext(date: day, title: long)
        XCTAssertGreaterThan(NamingTemplate.documentDefault.render(c).count, 150)
    }

    func testSubfolderPath() {
        XCTAssertEqual(NamingTemplate.renderPath("{year}/{month}", NamingContext(date: day)), "2026/11")
    }

    func testSequenceScopes() {
        var p = Preset(name: "X", scan: ScanSettings(), output: OutputSettings())
        XCTAssertEqual(p.firstSequence(scope: .perDay, today: "2026-11-17"), 1)
        p.advance(lastUsed: 5, today: "2026-11-17")
        XCTAssertEqual(p.firstSequence(scope: .perDay, today: "2026-11-17"), 6)
        XCTAssertEqual(p.firstSequence(scope: .perDay, today: "2026-11-18"), 1)
        XCTAssertEqual(p.firstSequence(scope: .continuous, today: "2026-11-18"), 6)
        XCTAssertEqual(p.firstSequence(scope: .perSave, today: "2026-11-17"), 1)
    }

    func testTolerantDecodingOfOldSettings() throws {
        let old = #"{"duplex":false,"mode":"Color","dpi":200}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(ScanSettings.self, from: old)
        XCTAssertFalse(s.duplex); XCTAssertEqual(s.mode, .color); XCTAssertEqual(s.dpi, 200)
        XCTAssertEqual(s.kind, .document); XCTAssertTrue(s.autoCrop)
    }

    func testGroupsPerSheet() {
        let img = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()!
        var pages: [ScannedPage] = []
        for (sheet, side) in [(0, 0), (0, 1), (1, 0), (2, 0), (2, 1)] {
            var p = ScannedPage(image: img, dpi: 300, side: side); p.sheet = sheet; pages.append(p)
        }
        XCTAssertEqual(OutputWriter.groups(pages, format: .pdf).count, 1)
        XCTAssertEqual(OutputWriter.groups(pages, format: .pdfPerSheet).map(\.count), [2, 1, 2])
        XCTAssertEqual(OutputWriter.groups(pages, format: .jpeg).count, 5)
    }
}
