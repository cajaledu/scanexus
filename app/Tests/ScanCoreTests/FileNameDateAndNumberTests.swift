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
        d.origin = .user; d.number = "MANUAL-9"; d.numberTyped = true; c.doc = d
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

final class DateBlockSpecTests: XCTestCase {
    func d(_ y: Int, _ m: Int, _ dd: Int) -> Date { Calendar(identifier: .gregorian).date(from: DateComponents(year: y, month: m, day: dd, hour: 12))! }

    func testSpecBuildsFormats() {
        var s = DateBlockSpec(kind: .docdate); s.separator = "."
        XCTAssertEqual(s.segment, "{docdate:yyyy.MM.dd}")
        s.order = .dmy; s.separator = "-"; XCTAssertEqual(s.format, "dd-MM-yyyy")
        s.order = .mdy; s.separator = "_"; s.monthStyle = .name; XCTAssertEqual(s.format, "MMMM_dd_yyyy")
        s.year = false; s.separator = " "; s.order = .ymd; XCTAssertEqual(s.format, "MMMM dd")
        s.month = false; s.day = false; s.year = true; s.shortYear = true; XCTAssertEqual(s.format, "yy")
        var n = DateBlockSpec(); n.separator = ""; XCTAssertEqual(n.format, "yyyyMMdd")
    }

    func testSpecReadsExistingBlocks() throws {
        let a = try XCTUnwrap(DateBlockSpec(segment: "{docdate:yyyy.MM.dd}"))
        XCTAssertEqual(a.kind, .docdate); XCTAssertEqual(a.separator, "."); XCTAssertEqual(a.order, .ymd)
        XCTAssertTrue(a.year && a.month && a.day)
    }

    func testSpecRoundTrips() throws {
        for seg in ["{docdate:yyyy.MM.dd}", "{date:dd-MM-yyyy}", "{scandate:yyyyMMdd}", "{date:MMMM yyyy}", "{date:yyyy-MM}", "{date:MMM_dd}"] {
            XCTAssertEqual(DateBlockSpec(segment: seg)?.segment, seg, seg)
        }
        XCTAssertEqual(DateBlockSpec(segment: "{docdate}")?.segment, "{docdate:yyyy-MM-dd}")
        XCTAssertEqual(DateBlockSpec(segment: "{year}.{month}.{day}")?.segment, "{date:yyyy.MM.dd}")
        XCTAssertEqual(DateBlockSpec(segment: "{day}-{month:MMMM}-{year}")?.segment, "{date:dd-MMMM-yyyy}")
        XCTAssertNil(DateBlockSpec(segment: "Invoice {date:dd-MM-yyyy}"))   // free text stays in the advanced field
        XCTAssertNil(DateBlockSpec(segment: "{date:yyyy.MM-dd}"))           // mixed separators
        XCTAssertNil(DateBlockSpec(segment: "{title}"))
        XCTAssertNil(DateBlockSpec(segment: "{date:HH:mm}"))
    }

    func testPreviewMatchesRender() {
        var s = DateBlockSpec(kind: .date); s.order = .dmy; s.separator = "_"; s.monthStyle = .name
        let c = NamingContext(date: d(2026, 11, 20))
        XCTAssertEqual(NamingTemplate(segments: [s.segment]).render(c), Naming.date(c.date, s.format))
        XCTAssertEqual(NamingTemplate(segments: ["{date:yyyy.MM.dd}"]).render(c), "2026.11.20")
    }

    func testMoveAndInsertBlocks() {
        var t = NamingTemplate(segments: ["a", "b", "c", "d"])
        t.moveSegment(from: 0, before: 3); XCTAssertEqual(t.segments, ["b", "c", "a", "d"])
        t.moveSegment(from: 3, before: 0); XCTAssertEqual(t.segments, ["d", "b", "c", "a"])
        t.moveSegment(from: 1, before: 2); XCTAssertEqual(t.segments, ["d", "b", "c", "a"])   // dropped on itself: no change
        t.moveSegment(from: 1, before: 4); XCTAssertEqual(t.segments, ["d", "c", "a", "b"])   // to the end
        t.insertSegment("{date}", at: 1); XCTAssertEqual(t.segments, ["d", "{date}", "c", "a", "b"])
        t.insertSegment("{title}"); XCTAssertEqual(t.segments.last, "{title}")
        t.moveSegment(from: 9, before: 0); XCTAssertEqual(t.segments.count, 6)                   // out of range ignored
    }

    func testPlaceholdersBeforeAnyDocument() {
        var c = NamingContext(date: d(2026, 12, 4), title: "PASTELITOS")
        c.placeholders = true; c.dateFollowsDocument = true
        let t = NamingTemplate(segments: ["{docdate:yyyy.MM.dd}", "{title}", "{docnumber:NCF}"], separator: " – ")
        XCTAssertEqual(t.render(c), "‹Doc. date (yyyy.MM.dd)› – PASTELITOS – ‹Doc. number (NCF)›")
        XCTAssertEqual(NamingTemplate(segments: ["{year}.{month}"]).render(c), "‹Doc. date (yyyy)›.‹Doc. date (MM)›")
        XCTAssertEqual(NamingTemplate.renderPath("{docdate:MM}/{docdate:dd}", c), "‹Doc. date (MM)›/‹Doc. date (dd)›")
        XCTAssertEqual(NamingTemplate(segments: ["{docdate}", "{docnumber}", "{doctype}"]).render(c), "‹Doc. date (yyyy-MM-dd)› – ‹Doc. number› – ‹Doc. type›")
        // With a scanned document the real values show, not markers.
        var d = DocDetails(); d.date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12)); d.number = "E31"
        var real = c; real.doc = d; real.date = d.date!
        XCTAssertEqual(NamingTemplate.renderPath("{docdate:MM}/{docdate:dd}", real), "11/30")
        XCTAssertEqual(NamingTemplate(segments: ["{docnumber:NCF}"]).render(real), "E31")
        c.dateFollowsDocument = false
        XCTAssertEqual(NamingTemplate(segments: ["{year}"]).render(c), "2026")   // Today: a real date, no marker
        c.placeholders = false
        XCTAssertEqual(t.render(c), "PASTELITOS")                                  // real saves still drop missing details
    }
}

final class SubfolderBlocksTests: XCTestCase {
    func d(_ y: Int, _ m: Int, _ dd: Int) -> Date { Calendar(identifier: .gregorian).date(from: DateComponents(year: y, month: m, day: dd, hour: 12))! }

    func testPlainWordFormatsGiveTheRightPart() {
        let day = d(2026, 11, 30)
        for (fmt, want) in [("month", "11"), ("Month", "11"), ("year", "2026"), ("day", "30"), ("mes", "11"), ("monthname", Naming.date(day, "MMMM")), ("MM", "11")] {
            XCTAssertEqual(Naming.date(day, fmt), want, fmt)
        }
        var c = NamingContext(date: day); c.docDateOverride = day
        XCTAssertEqual(NamingTemplate.renderPath("Facturas 2026/{docdate:month}", c), "Facturas 2026/11")
        XCTAssertEqual(NamingTemplate.renderPath("{docdate:year}/{docdate:month}/{docdate:day}", c), "2026/11/30")
        XCTAssertEqual(DateBlockSpec(segment: "{docdate:month}")?.segment, "{docdate:MM}")
    }

    func testPathBlocksRoundTrip() {
        XCTAssertEqual(NamingTemplate.pathBlocks("Facturas 2026/{docdate:yyyyMM}/{docdate:dd}"),
                       ["Facturas 2026", "/", "{docdate:yyyyMM}", "/", "{docdate:dd}"])
        XCTAssertEqual(NamingTemplate.pathBlocks("{year}/{month}"), ["{year}", "/", "{month}"])
        XCTAssertEqual(NamingTemplate.pathBlocks("{a}{b}x"), ["{a}", "{b}", "x"])
        XCTAssertEqual(NamingTemplate.pathBlocks(""), [])
        for p in ["", "a", "/a/", "{year}/{month}", "Facturas 2026/{docdate:yyyyMM}/{docdate:dd}", "pre{supplier}post/x"] {
            XCTAssertEqual(NamingTemplate.pathString(NamingTemplate.pathBlocks(p)), p)
        }
    }

    func testFolderBlocksRenderAsLevels() {
        var c = NamingContext(date: d(2026, 11, 30))
        c.docDateOverride = d(2026, 11, 30)
        let blocks = ["Facturas 2026", "/", "{docdate:yyyyMM}", "/", "{docdate:dd}"]
        XCTAssertEqual(NamingTemplate.renderPath(NamingTemplate.pathString(blocks), c), "Facturas 2026/202611/30")
    }

    func testDropIndexFromPointerPosition() {
        let f: [Int: CGRect] = [0: CGRect(x: 0, y: 0, width: 100, height: 30), 1: CGRect(x: 120, y: 0, width: 100, height: 30),
                                2: CGRect(x: 0, y: 40, width: 80, height: 30)]
        XCTAssertEqual(BlockDropIndex.at(CGPoint(x: 10, y: 10), frames: f, count: 3), 0)
        XCTAssertEqual(BlockDropIndex.at(CGPoint(x: 90, y: 10), frames: f, count: 3), 1)    // right half of the first: after it
        XCTAssertEqual(BlockDropIndex.at(CGPoint(x: 230, y: 10), frames: f, count: 3), 2)   // past the end of row one
        XCTAssertEqual(BlockDropIndex.at(CGPoint(x: 300, y: 55), frames: f, count: 3), 3)   // end of the last row
        XCTAssertEqual(BlockDropIndex.at(CGPoint(x: 5, y: 55), frames: f, count: 3), 2)
        XCTAssertEqual(BlockDropIndex.at(CGPoint(x: 5, y: 5), frames: [:], count: 0), 0)
    }

    func testArrayBlockHelpers() {
        var a = ["a", "b", "c"]
        a.moveBlock(from: 0, before: 3); XCTAssertEqual(a, ["b", "c", "a"])
        a.insertBlock("/", at: 1); XCTAssertEqual(a, ["b", "/", "c", "a"])
    }
}

final class DestinationTests: XCTestCase {
    func testRepeatedParentFolderIsDetected() {
        let folder = "/Volumes/Archive/Invoices/Facturas 2026"
        XCTAssertTrue(NamingTemplate.subfolderRepeatsParent(folder: folder, subfolder: "Facturas 2026/{docdate:yyyyMM}"))
        XCTAssertTrue(NamingTemplate.subfolderRepeatsParent(folder: folder + "/", subfolder: "facturas 2026"))
        XCTAssertFalse(NamingTemplate.subfolderRepeatsParent(folder: folder, subfolder: "{docdate:yyyyMM}/{docdate:dd}"))
        XCTAssertFalse(NamingTemplate.subfolderRepeatsParent(folder: folder, subfolder: ""))
        XCTAssertFalse(NamingTemplate.subfolderRepeatsParent(folder: folder, subfolder: "/Facturas 2026"))
        XCTAssertFalse(NamingTemplate.subfolderRepeatsParent(folder: folder, subfolder: "Otro/Facturas 2026"))
    }

    func testPresetKeepsCombineOptionAndSubfolder() throws {
        var o = OutputSettings(); o.appendToExistingPDF = true; o.subfolder = "{docdate:yyyyMM}/{docdate:dd}"
        let back = try JSONDecoder().decode(OutputSettings.self, from: JSONEncoder().encode(o))
        XCTAssertTrue(back.appendToExistingPDF)
        XCTAssertEqual(back.subfolder, "{docdate:yyyyMM}/{docdate:dd}")
    }
}
