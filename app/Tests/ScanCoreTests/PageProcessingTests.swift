import CoreGraphics
import PDFKit
import XCTest
@testable import ScanCore

/// Pages after the scan: turning, effects, blank pages that are rescued, scanner padding, and the image maths that
/// must not trap on odd input.
final class PageProcessingTests: XCTestCase {
    /// Uneven grey paper with dark text-like bars (portrait).
    func samplePage(width w: Int = 600, height h: Int = 800) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ctx.setFillColor(gray: 0.78, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 0.15, alpha: 1)
        for i in 0..<12 { ctx.fill(CGRect(x: 60, y: 80 + i * 50, width: w - 180, height: 14)) }
        return ctx.makeImage()!
    }

    func gray(_ rows: [[UInt8]]) -> CGImage {
        let h = rows.count, w = rows[0].count
        return try! SaneDevice.cgImagePublic(Data(rows.flatMap { $0 }), width: w, height: h, bpl: w, components: 1)
    }

    var plain: ScanSettings { var s = ScanSettings(); s.autoCrop = false; s.autoRotate = false; s.ocr = false; s.feed = .topFirst; return s }

    // MARK: Turning a page by hand

    func testAPageTurnedByHandKeepsItsTurnWhenTheEffectChanges() throws {
        let p = PageProcessor.process(ScanFrame(image: samplePage(), side: 0, dpi: 300), settings: plain, flatbed: true)
        XCTAssertEqual([p.image.width, p.image.height], [600, 800])
        let turned = try XCTUnwrap(PageProcessor.rotated(p, by: 90))
        XCTAssertEqual([turned.image.width, turned.image.height], [800, 600])
        XCTAssertEqual(turned.rotation, 90)
        // It used to snap back to 600 x 800 here, with the text layer still turned.
        let clean = PageProcessor.rerender(turned, docEnhance: .clean)
        XCTAssertEqual([clean.image.width, clean.image.height], [800, 600], "the turn survives a change of effect")
        XCTAssertEqual(clean.rotation, 90)
        let again = try XCTUnwrap(PageProcessor.rotated(clean, by: 270))
        XCTAssertEqual(again.rotation, 0)
        XCTAssertEqual([PageProcessor.rerender(again).image.width, PageProcessor.rerender(again).image.height], [600, 800])
    }

    func testTurningMovesTheTextBoxes() throws {
        var p = PageProcessor.process(ScanFrame(image: samplePage(), side: 0, dpi: 300), settings: plain, flatbed: true)
        p.text = [TextLine(text: "TOTAL", x: 0.1, y: 0.8, w: 0.3, h: 0.05)]
        let turned = try XCTUnwrap(PageProcessor.rotated(p, by: 180))
        XCTAssertEqual(turned.text[0].x, 0.6, accuracy: 1e-9)
        XCTAssertEqual(turned.text[0].y, 0.15, accuracy: 1e-9)
    }

    func testTheBaseIsKeptCompressed() throws {
        let p = PageProcessor.process(ScanFrame(image: samplePage(width: 1200, height: 1600), side: 0, dpi: 300), settings: plain, flatbed: true)
        let data = try XCTUnwrap(p.baseData)
        XCTAssertLessThan(data.count, 1200 * 1600 / 4, "a batch must not hold a second full bitmap for every page")
        let base = try XCTUnwrap(PageProcessor.baseImage(p))
        XCTAssertEqual([base.width, base.height], [1200, 1600])
    }

    // MARK: A straightened page takes its text with it

    func testTiltMovesTheTextBoxesWithThePage() throws {
        // A white page with one black square, and a text box exactly on the square.
        let w = 800, h = 600
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 600, y: 420, width: 80, height: 60))     // CG origin: bottom-left
        var p = ScannedPage(image: ctx.makeImage()!, dpi: 300, side: 0)
        p.baseData = PageProcessor.jpegData(p.image, quality: 0.95)
        p.text = [TextLine(text: "X", x: 600.0 / 800, y: 420.0 / 600, w: 80.0 / 800, h: 60.0 / 600)]
        let tilted = PageProcessor.rerender(p, tilt: 10)
        // Where the square is now: the centre of the dark pixels (memory row 0 is the top of the image).
        var px = [UInt8](repeating: 0, count: w * h)
        let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        c.draw(tilted.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sx = 0.0, sy = 0.0, n = 0.0
        for y in 0..<h { for x in 0..<w where px[y * w + x] < 80 { sx += Double(x); sy += Double(h - 1 - y); n += 1 } }
        XCTAssertGreaterThan(n, 1000)
        let box = tilted.text[0]
        XCTAssertEqual((box.x + box.w / 2) * Double(w), sx / n, accuracy: 6, "the box follows the square across")
        XCTAssertEqual((box.y + box.h / 2) * Double(h), sy / n, accuracy: 6, "and up or down")
        XCTAssertGreaterThan(abs((box.y + box.h / 2) - (p.text[0].y + p.text[0].h / 2)) * Double(h), 20, "and it really moved")
        // Back to no tilt: the box is where it started.
        let back = PageProcessor.rerender(tilted, tilt: 0).text[0]
        XCTAssertEqual(back.x, p.text[0].x, accuracy: 1e-6); XCTAssertEqual(back.y, p.text[0].y, accuracy: 1e-6)
    }

    // MARK: Blank pages that are rescued

    func testABlankLookingPageIsLeftUnfinishedAndFinishedWhenIncluded() throws {
        var s = plain; s.docEnhance = .clean; s.skipBlankPages = true
        // Uneven grey paper, no ink.
        var seed: UInt32 = 7
        let rows = (0..<500).map { _ in (0..<400).map { _ -> UInt8 in seed = seed &* 1664525 &+ 1013904223; return 196 + UInt8((seed >> 16) % 8) } }
        let p = PageProcessor.process(ScanFrame(image: gray(rows), side: 1, dpi: 300), settings: s, flatbed: true)
        XCTAssertTrue(p.isBlank)
        XCTAssertTrue(p.unfinished)
        XCTAssertEqual(p.appliedDoc, DocEnhance.none, "no effect was applied yet, so the page must not say one was")
        XCTAssertNotNil(p.baseData)
        let done = PageProcessor.finish(p, settings: s)
        XCTAssertFalse(done.unfinished)
        XCTAssertEqual(done.appliedDoc, .clean)
        XCTAssertEqual(done.id, p.id, "the same page")
        func mean(_ img: CGImage) -> Double {
            var px = [UInt8](repeating: 0, count: 50 * 50)
            let c = CGContext(data: &px, width: 50, height: 50, bitsPerComponent: 8, bytesPerRow: 50, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            c.draw(img, in: CGRect(x: 0, y: 0, width: 50, height: 50))
            return Double(px.reduce(0) { $0 + Int($1) }) / 2500
        }
        XCTAssertGreaterThan(mean(done.image), mean(p.image) + 10, "the clean-background effect was applied")
        XCTAssertFalse(PageProcessor.finish(done, settings: s).unfinished)
    }

    // MARK: Scanner padding

    /// A feeder frame: `paper` rows of the page, then `padding` rows of one constant value.
    func frame(page: [[UInt8]], then tail: [[UInt8]]) -> CGImage { gray(page + tail) }
    func row(_ v: UInt8, _ w: Int = 400) -> [UInt8] { [UInt8](repeating: v, count: w) }
    func textRow(_ w: Int = 400) -> [UInt8] { (0..<w).map { $0 > 60 && $0 < 340 ? 0 : 255 } }

    func testGreyPaddingIsCutOff() {
        var seed: UInt32 = 3
        let paper = (0..<300).map { _ in (0..<400).map { _ -> UInt8 in seed = seed &* 1664525 &+ 1013904223; return 230 + UInt8((seed >> 16) % 12) } }
        let img = frame(page: paper, then: [[UInt8]](repeating: row(238), count: 200))
        XCTAssertEqual(PageProcessor.trimScannerPadding(img).height, 300)
    }

    func testBlackAndWhitePageKeepsItsMarginWhenTheBackingShowsAfterIt() {
        // 60 rows of margin, text, 60 rows of margin; then the backing (black), then the padding (white).
        let page = [[UInt8]](repeating: row(255), count: 60) + (0..<180).map { $0 % 6 < 3 ? textRow() : row(255) } + [[UInt8]](repeating: row(255), count: 60)
        let img = frame(page: page, then: [[UInt8]](repeating: row(0), count: 20) + [[UInt8]](repeating: row(255), count: 300))
        XCTAssertEqual(PageProcessor.trimScannerPadding(img).height, 300, "the page ends where the backing starts; its margin is kept")
    }

    func testBlackAndWhitePageKeepsAMarginWhenPaddingAndPaperLookTheSame() {
        // The page used to end at its last line of text (row 240).
        let page = [[UInt8]](repeating: row(255), count: 60) + (0..<180).map { $0 % 6 < 3 ? textRow() : row(255) } + [[UInt8]](repeating: row(255), count: 60)
        let img = frame(page: page, then: [[UInt8]](repeating: row(255), count: 300))
        let cut = PageProcessor.trimScannerPadding(img).height
        XCTAssertGreaterThanOrEqual(cut, 290, "as much blank is kept at the end as the page has at its start")
        XCTAssertLessThanOrEqual(cut, 310)
    }

    func testFlatbedAndImportedPagesAreNeverTrimmed() {
        let page = [[UInt8]](repeating: row(255), count: 100) + (0..<200).map { $0 % 6 < 3 ? textRow() : row(255) } + [[UInt8]](repeating: row(255), count: 300)
        let img = gray(page)
        var s = plain; s.skipBlankPages = false
        XCTAssertEqual(PageProcessor.process(ScanFrame(image: img, side: 0, dpi: 300), settings: s, flatbed: true).image.height, 600)
        XCTAssertEqual(PageProcessor.process(ScanFrame(image: img, side: 0, dpi: 300), settings: s, imported: true).image.height, 600)
        XCTAssertLessThan(PageProcessor.process(ScanFrame(image: img, side: 0, dpi: 300), settings: s).image.height, 600, "a feeder frame is")
    }

    // MARK: Odd input must not trap

    func testRotateWorksForCMYKImages() throws {
        let w = 40, h = 20
        var px = [UInt8](repeating: 128, count: w * h * 4)
        let cmyk = try XCTUnwrap(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceCMYK(),
                                           bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage())
        let r = try XCTUnwrap(PageProcessor.rotate(cmyk, degrees: 90), "a CMYK image is turned like any other")
        XCTAssertEqual([r.width, r.height], [20, 40])
    }

    func testADamagedCalibrationProfileIsIgnored() {
        let img = samplePage(width: 60, height: 80)
        for levels: [[[Float]]] in [[], [[]], [[[]]], [[[.nan, 200]]]] {
            let bad = CalibrationProfile(levels: levels, width: 60, date: Date())
            XCTAssertFalse(bad.isUsable)
            XCTAssertEqual(Calibration.apply(img, side: 0, profile: bad).width, 60)   // returns the frame untouched instead of trapping
        }
        let good = CalibrationProfile(levels: [[[200, 210, 220]], [[200, 210, 220]]], width: 3, date: Date())
        XCTAssertTrue(good.isUsable)
        XCTAssertEqual(Calibration.apply(img, side: 1, profile: good).height, 80)
        XCTAssertEqual(Calibration.apply(img, side: 5, profile: good).height, 80, "an unknown side uses the last one")
    }

    func testMeasuringAFrameOfOneRowGivesNothing() {
        XCTAssertNil(Calibration.measure(gray([row(240, 50)])))
        XCTAssertNotNil(Calibration.measure(gray([[UInt8]](repeating: row(240, 50), count: 40))))
    }

    func testDegenerateOutlinesAreNotUsable() {
        let square = FlatbedQuad(points: [CGPoint(x: 0.1, y: 0.9), CGPoint(x: 0.9, y: 0.9), CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0.1, y: 0.1)], source: .manual)
        XCTAssertTrue(square.isUsable)
        // Two corners on the same point: it counted as convex, and the whole scan was added under this outline.
        let triangle = FlatbedQuad(points: [CGPoint(x: 0.1, y: 0.9), CGPoint(x: 0.9, y: 0.9), CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0.9, y: 0.1)], source: .manual)
        XCTAssertFalse(triangle.isConvex); XCTAssertFalse(triangle.isUsable)
        let nearly = FlatbedQuad(points: [CGPoint(x: 0.1, y: 0.9), CGPoint(x: 0.9, y: 0.9), CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0.899, y: 0.1)], source: .manual)
        XCTAssertFalse(nearly.isUsable, "a side of a thousandth of the page gives a sliver, not a page")
        let line = FlatbedQuad(points: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.4, y: 0.5), CGPoint(x: 0.7, y: 0.5), CGPoint(x: 0.9, y: 0.5)], source: .manual)
        XCTAssertFalse(line.isUsable)
    }

    func testVeryThinImagesHaveNoPageToFind() {
        for (w, h) in [(3, 5000), (5000, 3), (1, 300)] {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            ctx.setFillColor(gray: 0.5, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            var o = FlatbedDetect.Options(); o.method = .fallbackOnly
            XCTAssertTrue(FlatbedDetect.detect(ctx.makeImage()!, options: o).isEmpty, "\(w)x\(h)")
        }
    }

    // MARK: Importing page by page

    func testAFileIsReadOnePageAtATime() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scanexus-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("three.pdf")
        try PDFWriter.write((0..<3).map { _ in ScannedPage(image: samplePage(width: 200, height: 260), dpi: 100, side: 0) }, to: pdf, title: "three")
        let reader = try XCTUnwrap(Importer.Reader(pdf))
        XCTAssertEqual(reader.count, 3)
        XCTAssertEqual(reader.name, "three")
        let second = try XCTUnwrap(reader.page(1))
        XCTAssertTrue(second.fromPDF)
        XCTAssertGreaterThan(second.image.width, 200, "rendered at 300 dpi")
        XCTAssertNil(reader.page(3)); XCTAssertNil(reader.page(-1))
        XCTAssertEqual(Importer.load(pdf).count, 3)

        let png = dir.appendingPathComponent("one.png")
        let dst = try XCTUnwrap(CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dst, samplePage(width: 300, height: 400), nil); XCTAssertTrue(CGImageDestinationFinalize(dst))
        XCTAssertEqual(Importer.Reader(png)?.count, 1)
        try Data("not an image".utf8).write(to: dir.appendingPathComponent("bad.pdf"))
        XCTAssertNil(Importer.Reader(dir.appendingPathComponent("bad.pdf")))
        XCTAssertNil(Importer.Reader(dir.appendingPathComponent("missing.jpg")))
    }
}
