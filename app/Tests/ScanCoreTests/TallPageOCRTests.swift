import AppKit
import XCTest
@testable import ScanCore

/// Tall pages (long receipts) are read in strips: every line must come back once, in page order, with boxes mapped
/// onto the full page.
final class TallPageOCRTests: XCTestCase {
    func makeTallPage(lines: Int) -> CGImage {
        let w = 1200, h = 4200   // tall enough for three strips
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let font = NSFont.monospacedSystemFont(ofSize: 44, weight: .bold)
        for i in 0..<lines {
            let y = Double(h) - 200 - Double(i) * (Double(h - 400) / Double(lines))
            NSAttributedString(string: String(format: "TOTAL LINE %02d", i + 1), attributes: [.font: font, .foregroundColor: NSColor.black])
                .draw(at: CGPoint(x: 120, y: y))
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    func testStripsFindEveryLineOnceInOrder() throws {
        try VisionProbe.skipUnlessAvailable()
        let img = makeTallPage(lines: 18)
        XCTAssertTrue(PageProcessor.isTall(img))
        let progress = Progress()
        let result = PageProcessor.recognizePageResult(img, languages: ["en-US"], control: OCRControl(progress: { done, _ in progress.add(done) }))
        try XCTSkipIf(result.error != nil, "Apple Vision unavailable on this machine")
        let lines = result.lines
        let numbers = lines.compactMap { l -> Int? in
            guard let r = l.text.range(of: #"\d{2}"#, options: .regularExpression) else { return nil }
            return Int(l.text[r])
        }
        XCTAssertEqual(Set(numbers).count, numbers.count, "a line was read twice (overlap not de-duplicated)")
        XCTAssertGreaterThanOrEqual(Set(numbers).count, 17, "most lines must be found")
        // Page order: higher on the page = larger y (origin bottom-left).
        let ys = lines.sorted { ($0.text) < ($1.text) }.map(\.y)
        XCTAssertEqual(ys, ys.sorted(by: >), "boxes must map back in page order")
        XCTAssertTrue(lines.allSatisfy { $0.y >= 0 && $0.y + $0.h <= 1.0001 })
        XCTAssertGreaterThan(progress.values.count, 1, "progress is reported per strip")
        XCTAssertEqual(result.rotationHint, 0, "every strip reads upright")
    }

    func testCancelStopsBetweenStrips() {
        let img = makeTallPage(lines: 10)
        XCTAssertTrue(PageProcessor.recognizePage(img, languages: ["en-US"], control: OCRControl(isCancelled: { true })).isEmpty)
    }

    /// Cancelling one page's reading must not stop another page read at the same time (it used to be one global switch).
    func testCancellingOnePageDoesNotStopAnother() throws {
        try VisionProbe.skipUnlessAvailable()
        let img = makeTallPage(lines: 10)
        let cancelled = PageProcessor.recognizePage(img, languages: ["en-US"], control: OCRControl(isCancelled: { true }))
        let other = PageProcessor.recognizePage(img, languages: ["en-US"])
        XCTAssertTrue(cancelled.isEmpty)
        XCTAssertFalse(other.isEmpty)
    }

    /// A long page fed the other way round: every strip says "upside down", so the page is turned.
    func testUpsideDownTallPageIsRecognisedAsSuch() throws {
        try VisionProbe.skipUnlessAvailable()
        let upsideDown = try XCTUnwrap(PageProcessor.rotate(makeTallPage(lines: 18), degrees: 180))
        let result = PageProcessor.recognizePageResult(upsideDown, languages: ["en-US"])
        try XCTSkipIf(result.error != nil, "Apple Vision unavailable on this machine")
        XCTAssertEqual(result.rotationHint, 180)
        XCTAssertEqual(PageProcessor.inferRotation(result.lines), 0, "judging the whole page at once cannot tell: that was the bug")
    }

    /// Narrow, tall images made the strip step zero or negative and the loop that builds the strips never ended:
    /// importing a 40 x 300 px image hung its worker for good.
    func testStripsAlwaysAdvanceAndCoverThePage() {
        for w in [1, 2, 40, 49, 50, 80, 199] {
            XCTAssertNil(PageProcessor.stripPlan(width: w, height: 5000)?.tops.count, "\(w) px wide: too narrow for strips, read in one pass")
        }
        XCTAssertNil(PageProcessor.stripPlan(width: 1000, height: 1500), "not tall: one pass")
        for w in [200, 201, 260, 500, 777, 1200, 1800] {
            for h in [w * 2 + 1, w * 3, w * 7 + 13, 20_000] {
                guard let plan = PageProcessor.stripPlan(width: w, height: h) else { XCTFail("\(w)x\(h) is tall"); continue }
                XCTAssertLessThan(plan.overlap, plan.stripH)
                XCTAssertEqual(plan.tops.first, 0)
                XCTAssertTrue(zip(plan.tops, plan.tops.dropFirst()).allSatisfy { $1 > $0 }, "every strip starts below the one before")
                XCTAssertTrue(zip(plan.tops, plan.tops.dropFirst()).allSatisfy { $1 - $0 <= plan.stripH - plan.overlap }, "no gap between strips")
                XCTAssertGreaterThanOrEqual(plan.tops.last! + plan.stripH, h, "the last strip reaches the bottom")
                XCTAssertLessThanOrEqual(plan.tops.count, h / 100 + 2)
            }
        }
    }

    private final class Progress: @unchecked Sendable {
        private let lock = NSLock(); private var _values: [Int] = []
        func add(_ v: Int) { lock.lock(); _values.append(v); lock.unlock() }
        var values: [Int] { lock.lock(); defer { lock.unlock() }; return _values }
    }
}
