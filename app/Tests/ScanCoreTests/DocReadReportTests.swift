import CoreGraphics
import XCTest
@testable import ScanCore

final class DocReadReportTests: XCTestCase {
    func page(_ lines: [String], details: DocDetails? = nil) -> ScannedPage {
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        var p = ScannedPage(image: ctx.makeImage()!, dpi: 300, side: 0)
        p.text = lines.map { TextLine(text: $0, x: 0, y: 0, w: 1, h: 1) }
        p.details = details
        return p
    }

    /// Carlos's name: date — title — e-NCF. The e-NCF is reported next to the date, not only the date.
    func testReportsEveryDocumentBlockOfTheName() {
        var d = DocDetails(); d.supplier = "FERRETERIA EJEMPLO"
        let p = page(["FERRETERIA EJEMPLO SRL", "Fecha: 07-12-2026", "e-NCF: E310000000789"], details: d)
        let ctx = NamingContext(title: "x").forFile([p])
        let items = DocReadReport.items(pattern: "{date:yyyy.MM.dd} — {title} — {docnumber:e-NCF} — {supplier} — {total}",
                                        subfolder: "{docdate:yyyy}", context: ctx)
        XCTAssertEqual(items.map(\.label), ["e-NCF", NamingToken.supplier.title, NamingToken.total.title])
        XCTAssertEqual(items[0].value, "E310000000789")
        XCTAssertEqual(items[1].value, "FERRETERIA EJEMPLO")
        XCTAssertFalse(items[2].found, "the total isn't on the page: reported as not found")
    }

    func testNoDocumentBlocksNothingToReport() {
        let ctx = NamingContext(title: "x").forFile([page(["hola"])])
        XCTAssertTrue(DocReadReport.items(pattern: "{date} — {title} — {seq}", subfolder: "", context: ctx).isEmpty)
    }

    func testSameBlockTwiceListedOnce() {
        let ctx = NamingContext().forFile([page(["NCF: B0100000001"])])
        XCTAssertEqual(DocReadReport.items(pattern: "{docnumber:NCF}", subfolder: "{docnumber:NCF}", context: ctx).count, 1)
    }
}
