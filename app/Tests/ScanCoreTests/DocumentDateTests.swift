import XCTest
@testable import ScanCore

final class DocumentDateTests: XCTestCase {
    let now: Date = { var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 2; c.hour = 12
                      return Calendar(identifier: .gregorian).date(from: c)! }()
    func ymd(_ d: Date) -> String { Naming.date(d, "yyyy-MM-dd") }

    func testSpanishFullDates() {
        XCTAssertEqual(DocAnalyzer.dateCandidates("Santo Domingo, 2 de noviembre del 2026", now: now).first.map { ymd($0.date) }, "2026-11-02")
        XCTAssertEqual(DocAnalyzer.dateCandidates("Fecha: 29/11/2026", now: now).first.map { ymd($0.date) }, "2026-11-29")
        XCTAssertEqual(DocAnalyzer.dateCandidates("29 nov. 2026", now: now).first.map { ymd($0.date) }, "2026-11-29")
    }

    func testMonthAndYearOnlyFromHandwriting() throws {
        // Carlos's receipt: "...de noviembre del 2026" with no day.
        let c = try XCTUnwrap(DocAnalyzer.dateCandidates("Recibí de Anis la suma de mil pesos\nde noviembre del 2026", now: now).first)
        XCTAssertTrue(c.monthOnly)
        XCTAssertEqual(ymd(c.date), "2026-11-01")
        XCTAssertEqual(DocAnalyzer.dateCandidates("nov. 2026", now: now).first?.monthOnly, true)
    }

    func testFullDateBeatsMonthOnly() {
        let c = DocAnalyzer.dateCandidates("noviembre 2026 · pagado el 29 de noviembre del 2026", now: now)
        XCTAssertEqual(c.first.map { ymd($0.date) }, "2026-11-29")
        XCTAssertEqual(c.first?.monthOnly, false)
    }

    func testDocDateOverrideWins() {
        var d = DocDetails(); d.date = now
        var custom = DateComponents(); custom.year = 2026; custom.month = 11; custom.day = 29; custom.hour = 12
        var c = NamingContext(date: now, title: "Recibo", doc: d)
        c.docDateOverride = Calendar(identifier: .gregorian).date(from: custom)
        XCTAssertEqual(NamingTemplate(segments: ["{docdate:yyyy-MM-dd}", "{title}"]).render(c), "2026-11-29 – Recibo")
        c.docDateOverride = nil
        XCTAssertEqual(NamingTemplate(segments: ["{docdate:yyyy-MM-dd}", "{title}"]).render(c), "2026-12-02 – Recibo")
    }

    func testOldSavedDetailsStillDecode() throws {
        let old = #"{"supplier":"X","customer":"","docType":"","number":"","total":"","taxID":"","origin":"detected","usedModel":false}"#
        XCTAssertEqual(try JSONDecoder().decode(DocDetails.self, from: Data(old.utf8)).supplier, "X")
    }
}
