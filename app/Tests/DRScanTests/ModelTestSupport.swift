import CoreGraphics
import Foundation
import XCTest
@testable import DRScan
@testable import ScanCore

struct NoScanner: Error {}

/// A scanner made for the tests: it delivers the frames it is given, can fail, and can be slow to close.
final class FakeScanner: ScannerAdapter, @unchecked Sendable {
    var frames: [ScanFrame] = []
    var error: Error?
    var closeDelay: TimeInterval = 0
    var onRawFrame: ((ScanFrame, Int) -> Void)?
    private let lock = NSLock()
    private var _cancelled = false, _closed = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    var closed: Bool { lock.lock(); defer { lock.unlock() }; return _closed }

    var identity: ScannerIdentity { ScannerIdentity(vendor: "Test", model: "Scanner", address: "fake") }
    func capabilities() -> ScannerCapabilities {
        ScannerCapabilities(sources: [.feeder, .feederDuplex], colorModes: ColorMode.allCases, resolutions: [150, 300], connection: .simulated, backend: "test")
    }
    func status() -> ScannerStatus { ScannerStatus(model: "Test Scanner", deviceName: "fake", totalCount: nil, rollerCount: nil) }
    func pollStartButton() throws -> Bool { false }
    func scanBatch(_ settings: ScanSettings, applyCalibration: Bool, onFrame: (ScanFrame) -> Void) throws -> Int {
        if let error { throw error }
        for f in frames { onFrame(f) }
        return frames.count
    }
    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }
    func close() {
        if closeDelay > 0 { Thread.sleep(forTimeInterval: closeDelay) }
        lock.lock(); _closed = true; lock.unlock()
    }
}

/// Where the USB scanner is "plugged in": a test decides when the scanner appears.
final class ScannerSocket: @unchecked Sendable {
    private let lock = NSLock()
    private var scanner: FakeScanner?
    private var _attempts = 0
    var attempts: Int { lock.lock(); defer { lock.unlock() }; return _attempts }
    func plugIn(_ s: FakeScanner) { lock.lock(); scanner = s; lock.unlock() }
    func unplug() { lock.lock(); scanner = nil; lock.unlock() }
    func open() throws -> any ScannerAdapter {
        lock.lock(); defer { lock.unlock() }
        _attempts += 1
        guard let scanner else { throw NoScanner() }
        return scanner
    }
}

@MainActor
class ModelTestCase: XCTestCase {
    var socket: ScannerSocket!
    var suite: String!
    var folder: URL!

    override func setUp() async throws {
        socket = ScannerSocket()
        suite = "scanexus-model-tests-\(UUID().uuidString)"
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A model with its own preferences, a scanner socket, short retries, no network browsing and no OCR warm-up.
    /// Text recognition is off in its settings, so tests don't depend on Apple Vision.
    func makeModel() -> ScannerModel {
        var env = ModelEnvironment()
        let socket = self.socket!
        env.openScanner = { try socket.open() }
        env.defaults = UserDefaults(suiteName: suite)!
        env.retryInterval = 0.05
        env.browsesNetwork = false
        env.warmsUpOCR = false
        let m = ScannerModel(environment: env)
        m.scan.ocr = false; m.scan.autoRotate = false
        m.output.folder = folder.path; m.output.subfolder = ""; m.output.openAfterSave = false
        m.importDetectEdges = false
        return m
    }

    /// Waits (the main actor stays free) until `condition` holds; false when it never did.
    @discardableResult
    func wait(_ what: String = "", seconds: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line,
              until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        if condition() { return true }
        XCTFail("timed out waiting" + (what.isEmpty ? "" : " for \(what)"), file: file, line: line)
        return false
    }

    /// Synthetic feeder frames: `sheets` single-sided pages with text-like bars.
    func frames(_ sheets: Int) -> [ScanFrame] {
        var s = ScanSettings(); s.dpi = 100; s.duplex = false
        return SimulatedScanner.synthetic(sheets: sheets, settings: s)
    }

    /// A small PNG file with dark bars on white, to import.
    func imageFile(_ name: String = "page.png") throws -> URL {
        let w = 300, h = 400
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 0.1, alpha: 1)
        for i in 0..<8 { ctx.fill(CGRect(x: 30, y: 40 + i * 40, width: 220, height: 12)) }
        let url = folder.appendingPathComponent(name)
        let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        return url
    }
}
