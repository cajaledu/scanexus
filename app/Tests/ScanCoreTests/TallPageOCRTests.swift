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
        var progress: [Int] = []
        let lines = PageProcessor.recognizePage(img, languages: ["en-US"]) { done, _ in progress.append(done) }
        try XCTSkipIf(PageProcessor.visionError != nil, "Apple Vision unavailable on this machine")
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
        XCTAssertGreaterThan(progress.count, 1, "progress is reported per strip")
    }

    func testCancelStopsBetweenStrips() {
        let img = makeTallPage(lines: 10)
        PageProcessor.isCancelled = { true }
        defer { PageProcessor.isCancelled = nil }
        XCTAssertTrue(PageProcessor.recognizePage(img, languages: ["en-US"]).isEmpty)
    }
}
