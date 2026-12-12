import CoreGraphics
import XCTest
@testable import DRScan
@testable import ScanCore

/// Several documents scanned from the glass at once, and Adjust Edges on a page already in the batch.
@MainActor
final class FlatbedSheetTests: ModelTestCase {
    private func receipt() throws -> CGImage {
        let ctx = CGContext(data: nil, width: 200, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        ctx.setFillColor(gray: 0.1, alpha: 1)
        for i in 0..<6 { ctx.fill(CGRect(x: 20, y: 30 + i * 40, width: 150, height: 10)) }
        return ctx.makeImage()!
    }

    private var unitQuad: FlatbedQuad { .full }

    func testEachDocumentFromOneScanOfTheGlassIsItsOwnSheet() async throws {
        let model = makeModel()
        let img = try receipt()
        for _ in 0..<4 {
            model.addFlatbedPage(corrected: img, original: img, quad: unitQuad, dpi: 100, settings: model.scan, replace: nil)
        }
        await wait("four pages", until: { model.pages.count == 4 })
        XCTAssertEqual(model.pages.map(\.page.sheet).sorted(), [0, 1, 2, 3], "one file per sheet must give four files")
    }

    func testAdjustingEdgesKeepsTheSheetAndTheTypedDetails() async throws {
        let model = makeModel()
        let img = try receipt()
        model.addFlatbedPage(corrected: img, original: img, quad: unitQuad, dpi: 100, settings: model.scan, replace: nil)
        await wait("the page", until: { model.pages.count == 1 })
        let id = model.pages[0].id
        var d = DocDetails(); d.supplier = "Colmado Test"
        model.pages[0].page.details = d
        model.addFlatbedPage(corrected: img, original: img, quad: unitQuad, dpi: 100, settings: model.scan, replace: id)
        await wait("the edit", until: { model.message == "Corners updated." })
        XCTAssertEqual(model.pages.count, 1)
        XCTAssertEqual(model.pages[0].id, id)
        XCTAssertEqual(model.pages[0].page.details?.supplier, "Colmado Test")
    }
}
