import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import ScanCore

/// Whether Apple Vision reads text at a usable speed on this Mac. When Vision is unhealthy or the Mac is overloaded,
/// one accurate text request can take minutes, so tests that need OCR ask here first and skip instead of hanging the
/// whole run. The probe does the same kind of work as one strip of a long page and is worked out once.
enum VisionProbe {
    static let responds: Bool = {
        let w = 1200, h = 1500
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let font = NSFont.monospacedSystemFont(ofSize: 44, weight: .bold)
        for i in 0..<6 {
            NSAttributedString(string: "PROBE LINE \(i + 1)", attributes: [.font: font, .foregroundColor: NSColor.black])
                .draw(at: CGPoint(x: 120, y: 200 + i * 200))
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let img = ctx.makeImage() else { return false }
        let done = DispatchSemaphore(value: 0)
        let found = Box()
        Thread.detachNewThread {
            found.value = !PageProcessor.recognize(img, fast: false, languages: ["en-US"]).isEmpty
            done.signal()
        }
        return done.wait(timeout: .now() + 20) == .success && found.value
    }()

    static func skipUnlessAvailable() throws {
        try XCTSkipUnless(responds, "Apple Vision does not read text at a usable speed on this machine right now")
    }

    private final class Box: @unchecked Sendable { var value = false }
}
