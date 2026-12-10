import CoreGraphics
import XCTest
@testable import ScanCore

/// What the file name reads from the page: dates, the issuer's tax ID and the document number.
/// Each test is a case that used to give a wrong name (or a crash) on ordinary receipts and invoices.
final class DocumentReadingTests: XCTestCase {
    let now: Date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
    func ymd(_ d: Date?) -> String? { d.map { Naming.date($0, "yyyy-MM-dd") } }
    func dates(_ text: String) -> [String] { DocAnalyzer.dateCandidates(text, now: now).compactMap { ymd($0.date) } }

    // MARK: Dates

    func testDigitsFromOtherScriptsDoNotCrash() {
        // Full-width and Arabic-Indic digits are "digits" for a regular expression but not for Int(): this trapped.
        XCTAssertEqual(dates("Fecha: １２/１１/２０２６"), [])
        XCTAssertEqual(dates("٢٠٢٦/١١/١٢"), [])
        XCTAssertEqual(dates("１２ de noviembre del ２０２６"), [])
        XCTAssertEqual(dates("Fecha: 12/11/2026 y １２/１１/２０２６"), ["2026-11-12"])
    }

    func testDatesThatDoNotExistAreRejected() {
        // They used to roll into the next month: 31/11 became 1 December.
        XCTAssertEqual(dates("Fecha: 31/11/2026"), [])
        XCTAssertEqual(dates("30/02/2026"), [])
        XCTAssertEqual(dates("Fecha 29-02-2025"), [])
        // The day is impossible, the month and year are still useful: reported as month-only (the UI says so).
        let april = DocAnalyzer.dateCandidates("31 de abril de 2026", now: now)
        XCTAssertEqual(april.map { ymd($0.date) }, ["2026-04-01"])
        XCTAssertEqual(april.first?.monthOnly, true)
        XCTAssertEqual(dates("Fecha: 29/02/2024"), ["2024-02-29"], "a real leap day is kept")
        XCTAssertEqual(dates("Fecha: 31/10/2026"), ["2026-10-31"])
    }

    func testItemLinesOnAReceiptAreNotDates() {
        for line in ["2 mayonesa 12", "10 sets 24", "3 marcadores 25.00", "12 may 10:45", "1 Marlboro 20", "4 Marcadores 12 und",
                     "6 Novillo 22", "2 Juegos 15", "5 Octanos 20", "8 Decoraciones 12", "3 Marzipan 24"] {
            XCTAssertEqual(dates(line), [], "“\(line)” is an item or a time, not a date")
        }
    }

    func testRealMonthNamesAndAbbreviationsAreStillRead() {
        XCTAssertEqual(dates("16 nov 26"), ["2026-11-16"])
        XCTAssertEqual(dates("16 nov. 2026"), ["2026-11-16"])
        XCTAssertEqual(dates("10 set. 2024"), ["2024-09-10"])
        XCTAssertEqual(dates("3 de marzo de 2025"), ["2025-03-03"])
        XCTAssertEqual(dates("12 may 2026"), ["2026-05-12"])
        XCTAssertEqual(dates("12 de mayo del 2026"), ["2026-05-12"])
        XCTAssertEqual(dates("5 March 2025"), ["2025-03-05"])
        XCTAssertEqual(dates("1 sept 2026"), ["2026-09-01"])
        XCTAssertEqual(dates("16 nor 2026"), ["2026-11-16"], "a common misread of a handwritten “nov”")
        XCTAssertEqual(dates("16\nde\nnov.\ndel\n2026"), ["2026-11-16"])
        XCTAssertEqual(DocAnalyzer.dateCandidates("de noviembre del 2026", now: now).first?.monthOnly, true)
        XCTAssertEqual(dates("mayonesa 2026"), [], "month-and-year needs a real month too")
    }

    // MARK: Tax ID

    func testIssuerTaxIDWithDotsAndTheCustomersOnTheSameLine() {
        // The issuer printed "R.N.C." and was missed; the customer's "RNC:" was returned instead.
        XCTAssertEqual(DocAnalyzer.issuerTaxID("FERRETERIA EJEMPLO SRL\nR.N.C.: 130000001\nCliente: ACME SRL RNC: 101000001"), "130000001")
        XCTAssertEqual(DocAnalyzer.issuerTaxID("FERRETERIA EJEMPLO SRL\nR.N.C. 130-00000-1"), "130000001")
    }

    func testTheCustomersTaxIDIsNeverReturnedAsTheIssuers() {
        XCTAssertEqual(DocAnalyzer.issuerTaxID("Cliente: ACME SRL RNC: 101000001\nEmisor: FERRETERIA EJEMPLO RNC: 130000001"), "130000001")
        XCTAssertEqual(DocAnalyzer.issuerTaxID("Cliente\nACME SRL\nRNC: 101000001"), "", "only the customer's is printed: better none than the wrong one")
        XCTAssertEqual(DocAnalyzer.issuerTaxID("Razón social del comprador: ACME SRL\nRNC 101000001"), "")
        XCTAssertEqual(DocAnalyzer.issuerTaxID("RNC: 130000001\nDirección: Calle Ficticia 123\nTel. 809-555-0100\nCliente: ACME"), "130000001")
    }

    func testTaxIDStopsAtNineOrElevenDigits() {
        XCTAssertEqual(DocAnalyzer.issuerTaxID("RNC: 130123456 809-555-1234"), "130123456", "a phone number after the RNC is not part of it")
        XCTAssertEqual(DocAnalyzer.issuerTaxID("RNC: 130123456 10/12/2026"), "130123456")
        XCTAssertEqual(DocAnalyzer.issuerTaxID("RNC: 001-1234567-8"), "00112345678", "a cédula has 11 digits")
        XCTAssertEqual(DocAnalyzer.issuerTaxID("RNC: 001 1234567 8"), "00112345678")
        XCTAssertEqual(DocAnalyzer.issuerTaxID("RNC emisor: 1-30-00000-1"), "130000001")
        XCTAssertEqual(DocAnalyzer.issuerTaxID("RNC: 1301234567"), "", "ten digits is neither")
    }

    // MARK: Names

    func testCorrectingAnotherDetailKeepsTheNumberReadFromItsField() {
        var c = NamingContext(date: now); c.docText = ["Factura", "NCF: B0100000123"]
        var d = DocDetails(); d.number = "0001"; d.supplier = "Fereteria"; c.doc = d
        let t = NamingTemplate(segments: ["{docnumber:NCF}"])
        XCTAssertEqual(t.render(c), "B0100000123")
        d.supplier = "Ferretería Ejemplo"; d.origin = .user; c.doc = d       // the user fixed a typo in the supplier
        XCTAssertEqual(t.render(c), "B0100000123", "the number in the name must not change")
        d.number = "B0100000999"; d.numberTyped = true; c.doc = d            // the user typed the number itself
        XCTAssertEqual(t.render(c), "B0100000999", "a number typed by hand wins")
    }

    func testAFileWithoutAReadableDateGetsTheFallbackAndTheOthersKeepTheirOwn() {
        func page(_ date: Date?) -> ScannedPage {
            let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            var p = ScannedPage(image: ctx.makeImage()!, dpi: 100, side: 0)
            var d = DocDetails(); d.date = date; d.supplier = "X"; p.details = d
            return p
        }
        let october = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 12))!
        var c = NamingContext(date: now); c.dateFollowsDocument = true; c.docDateFallback = now
        let t = NamingTemplate(segments: ["{date:yyyy-MM-dd}", "{docdate:yyyyMMdd}"], separator: " ")
        XCTAssertEqual(t.render(c.forFile([page(october)])), "2026-10-03 20261003")
        XCTAssertEqual(t.render(c.forFile([page(nil)])), "2026-12-10 20261210", "no date read: the scan day, not another file's date and not empty")
    }

    func testASlashInsideABlockDoesNotSplitTheFolder() {
        var c = NamingContext(date: now); var d = DocDetails(); d.date = now; d.supplier = "Colmado Ejemplo"; c.doc = d
        XCTAssertEqual(NamingTemplate.renderPath("{docdate:yyyy/MM}", c), "2026-12", "one block is one folder; its slash is part of the format")
        XCTAssertEqual(NamingTemplate.renderPath("{docdate:yyyy}/{docdate:MM}", c), "2026/12")
        XCTAssertEqual(NamingTemplate.renderPath("Facturas/{supplier}/{docdate:yyyy}", c), "Facturas/Colmado Ejemplo/2026")
        d.supplier = "../../../etc"; c.doc = d
        XCTAssertFalse(NamingTemplate.renderPath("{supplier}/x", c).split(separator: "/").contains(".."), "a value read from the page can never climb out of the folder")
    }

    func testNamesAreCutToWhatTheFileSystemAllows() {
        var c = NamingContext(date: now); var d = DocDetails()
        d.supplier = String(repeating: "Suplidor de Nombre Larguísimo ", count: 30); c.doc = d
        let name = NamingTemplate(segments: ["{supplier}"]).render(c)
        XCTAssertLessThanOrEqual(name.utf8.count, Naming.maxNameBytes)
        XCTAssertTrue(name.hasPrefix("Suplidor de Nombre Larguísimo"))
        XCTAssertFalse(name.hasSuffix(" "))
        XCTAssertLessThanOrEqual(NamingTemplate.renderPath("{supplier}", c).utf8.count, Naming.maxNameBytes)
        XCTAssertEqual(Naming.clamped("corto"), "corto")
    }

    func testSlashesBecomeHyphens() {
        XCTAssertEqual(Naming.sanitize("Compra/Venta"), "Compra-Venta")
        XCTAssertEqual(NamingTemplate(segments: ["{date:dd/MM/yyyy}"]).render(NamingContext(date: now)), "10-12-2026")
    }

    // MARK: Which page owns the details

    func testDetailsBelongToTheFirstIncludedPageOfTheFile() {
        func page(sheet: Int) -> ScannedPage {
            let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            var p = ScannedPage(image: ctx.makeImage()!, dpi: 100, side: 0); p.sheet = sheet
            return p
        }
        // Sheets fed face down: each front is blank (unselected), each back has the content.
        let pages = [page(sheet: 0), page(sheet: 0), page(sheet: 1), page(sheet: 1)]
        let included: Set<UUID> = [pages[1].id, pages[3].id]
        XCTAssertEqual(OutputWriter.detailsLead(for: pages[0].id, pages: pages, included: included, format: .pdfPerSheet), pages[1].id)
        XCTAssertEqual(OutputWriter.detailsLead(for: pages[3].id, pages: pages, included: included, format: .pdfPerSheet), pages[3].id)
        XCTAssertEqual(OutputWriter.detailsLead(for: pages[2].id, pages: pages, included: included, format: .pdf), pages[1].id, "one PDF: its first included page")
        XCTAssertNil(OutputWriter.detailsLead(for: pages[0].id, pages: pages, included: [], format: .pdf))
    }
}
