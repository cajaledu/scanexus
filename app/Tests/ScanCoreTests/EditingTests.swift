import XCTest
import CoreGraphics
@testable import ScanCore

final class EditingTests: XCTestCase {
    /// A grey "scanned page" with dark text-like bars on a slightly grey, uneven paper.
    func samplePage() -> CGImage {
        let w = 600, h = 800
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ctx.setFillColor(gray: 0.78, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 0.15, alpha: 1)
        for i in 0..<12 { ctx.fill(CGRect(x: 60, y: 80 + i * 50, width: 420, height: 14)) }
        return ctx.makeImage()!
    }

    func mean(_ img: CGImage) -> Double {
        var px = [UInt8](repeating: 0, count: 100 * 100)
        let c = CGContext(data: &px, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 100,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        c.draw(img, in: CGRect(x: 0, y: 0, width: 100, height: 100))
        return Double(px.reduce(0) { $0 + Int($1) }) / Double(px.count)
    }

    func testRerenderSwitchesEffectsFromBase() {
        var s = ScanSettings(); s.autoCrop = false; s.autoRotate = false; s.ocr = false; s.feed = .topFirst; s.docEnhance = .none
        let p = PageProcessor.process(ScanFrame(image: samplePage(), side: 0, dpi: 300), settings: s)
        XCTAssertNotNil(p.baseData)
        XCTAssertNotNil(p.original)
        let clean = PageProcessor.rerender(p, docEnhance: .clean)
        XCTAssertEqual(clean.appliedDoc, .clean)
        XCTAssertGreaterThan(mean(clean.image), mean(p.image) + 5, "clean background whitens the paper")
        let back = PageProcessor.rerender(clean, docEnhance: DocEnhance.none)
        XCTAssertEqual(abs(mean(back.image) - mean(p.image)) < 1.5, true, "switching back restores the original look")
    }

    func testTiltKeepsSizeAndIsReversible() {
        var s = ScanSettings(); s.autoCrop = false; s.autoRotate = false; s.ocr = false; s.feed = .topFirst
        let p = PageProcessor.process(ScanFrame(image: samplePage(), side: 0, dpi: 300), settings: s)
        let t = PageProcessor.rerender(p, tilt: 4)
        XCTAssertEqual(t.image.width, p.image.width); XCTAssertEqual(t.image.height, p.image.height)
        XCTAssertEqual(t.tilt, 4)
        let z = PageProcessor.rerender(t, tilt: 0)
        XCTAssertEqual(abs(mean(z.image) - mean(p.image)) < 1.5, true)
    }

    func testMirroredBackHintSwapsCorners() {
        let q = [CGPoint(x: 0.1, y: 0.9), CGPoint(x: 0.4, y: 0.9), CGPoint(x: 0.4, y: 0.5), CGPoint(x: 0.1, y: 0.5)]
        let m = PageProcessor.mirroredForBack(q)
        XCTAssertEqual(m[0].x, 0.6, accuracy: 1e-9); XCTAssertEqual(m[1].x, 0.9, accuracy: 1e-9)
        XCTAssertEqual(m[0].y, 0.9, accuracy: 1e-9); XCTAssertEqual(m[2].y, 0.5, accuracy: 1e-9)
    }
}
