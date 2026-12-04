import CoreGraphics
import XCTest
@testable import ScanCore

final class FileNameDateAndNumberTests: XCTestCase {
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }
    func page(_ lines: [String], date: Date? = nil) -> ScannedPage {
        var details = DocDetails(); details.date = date
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        var p = ScannedPage(image: ctx.makeImage()!, dpi: 300, side: 0)
        p.text = lines.map { TextLine(text: $0, x: 0, y: 0, w: 1, h: 1) }
        p.details = details
        return p
    }
    let tpl = NamingTemplate(segments: ["{year}.{month}.{day}", "{title}"], separator: " ")

    func testDateBlocksFollowTheChosenDate() {
        var c = NamingContext(date: day(2026, 11, 20), title: "X")   // chosen date (From document / Choose)
        c.scanDate = day(2026, 12, 4)
        XCTAssertEqual(tpl.render(c), "2026.11.20 X")
        XCTAssertEqual(NamingTemplate(segments: ["{date:yyyyMMdd}"]).render(c), "20261120")
        XCTAssertEqual(NamingTemplate.renderPath("{year}/{month}", c), "2026/11")
    }

    func testScanDateBlockAlwaysUsesTheScanDay() {
        var c = NamingContext(date: day(2026, 11, 20))
        c.scanDate = day(2026, 12, 4)
        XCTAssertEqual(NamingTemplate(segments: ["{scandate:yyyy.MM.dd}", "{date:yyyy.MM.dd}"], separator: "_").render(c), "2026.12.04_2026.11.20")
    }

    func testEachFileUsesItsOwnDocumentDate() {
        var base = NamingContext(date: day(2026, 12, 4), title: "F")
        base.dateFollowsDocument = true
        let a = base.forFile([page([], date: day(2026, 10, 3))], sequence: 1)
        let b = base.forFile([page([], date: day(2026, 11, 20))], sequence: 2)
        let none = base.forFile([page([])], sequence: 3)
        XCTAssertEqual(tpl.render(a), "2026.10.03 F")
        XCTAssertEqual(tpl.render(b), "2026.11.20 F")
        XCTAssertEqual(tpl.render(none), "2026.12.04 F")           // no date read: keeps the context date
        base.dateFollowsDocument = false                           // Today: the document date is ignored
        XCTAssertEqual(tpl.render(base.forFile([page([], date: day(2026, 10, 3))])), "2026.12.04 F")
        base.dateFollowsDocument = true; base.docDateOverride = day(2026, 1, 2); base.date = day(2026, 1, 2)   // Choose wins
        XCTAssertEqual(tpl.render(base.forFile([page([], date: day(2026, 10, 3))])), "2026.01.02 F")
    }

    func testLabelledValue() {
        let L = DocAnalyzer.labelledValue
        XCTAssertEqual(L("NCF", ["Factura de crédito fiscal", "NCF: B0100000123", "e-NCF: E310000000456"]), "B0100000123")
        XCTAssertEqual(L("e-NCF", ["NCF: B0100000123", "e-NCF: E310000000456"]), "E310000000456")
        XCTAssertEqual(L("no factura", ["No. Factura 004512 Fecha: 3/10/2026"]), "004512")
        XCTAssertEqual(L("Factura No.", ["FACTURA NO. 7788"]), "7788")
        XCTAssertEqual(L("Conduce", ["Conducé", "No. 1234"]), nil)          // value must sit next to the label
        XCTAssertEqual(L("Conduce", ["CONDUCE", "9001 Cliente"]), "9001")    // or start the next line
        XCTAssertEqual(L("NCF", ["Sin numero aquí"]), nil)
        XCTAssertEqual(L("NCF", ["e-NCF: E310000000456"]), nil)               // "e-NCF" is not "NCF"
    }

    func testDocNumberBlockUsesLabelAndFallsBack() {
        var d = DocDetails(); d.number = "AUTO-111"
        var c = NamingContext(date: day(2026, 12, 4), doc: d)
        c.docText = ["Factura", "NCF: B0100000123", "Conduce 555"]
        XCTAssertEqual(NamingTemplate(segments: ["{docnumber:NCF}"]).render(c), "B0100000123")
        XCTAssertEqual(NamingTemplate(segments: ["{docnumber:Conduce}"]).render(c), "555")
        XCTAssertEqual(NamingTemplate(segments: ["{docnumber:Pedido}"]).render(c), "AUTO-111")   // not found: current behaviour
        XCTAssertEqual(NamingTemplate(segments: ["{docnumber}"]).render(c), "AUTO-111")
        d.origin = .user; d.number = "MANUAL-9"; c.doc = d
        XCTAssertEqual(NamingTemplate(segments: ["{docnumber:NCF}"]).render(c), "MANUAL-9")      // hand-typed number wins
    }

    func testDocNumberLabelHelpers() {
        XCTAssertEqual(NamingTemplate.docNumberLabel(in: "{docnumber:No. Factura}"), "No. Factura")
        XCTAssertNil(NamingTemplate.docNumberLabel(in: "{docnumber}"))
        XCTAssertEqual(NamingTemplate.settingDocNumberLabel("NCF", in: "{docnumber}"), "{docnumber:NCF}")
        XCTAssertEqual(NamingTemplate.settingDocNumberLabel("e-NCF", in: "F {docnumber:NCF}-{date:yyyy}"), "F {docnumber:e-NCF}-{date:yyyy}")
        XCTAssertEqual(NamingTemplate.settingDocNumberLabel("", in: "{docnumber:NCF}"), "{docnumber}")
    }

    func testPreviewNamesPerFile() {
        var out = OutputSettings(); out.naming = tpl; out.format = .pdfPerSheet
        var a = page([], date: day(2026, 10, 3)); a.sheet = 1
        var b = page([], date: day(2026, 11, 20)); b.sheet = 2
        var c = NamingContext(date: day(2026, 12, 4), title: "F"); c.dateFollowsDocument = true
        let names = OutputWriter.previewNames(groups: OutputWriter.groups([a, b], format: .pdfPerSheet), output: out, context: c, firstSequence: 1)
        XCTAssertEqual(names, ["2026.10.03 F.pdf", "2026.11.20 F.pdf"])
    }
}
