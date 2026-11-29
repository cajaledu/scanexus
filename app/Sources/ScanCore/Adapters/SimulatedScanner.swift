import CoreGraphics
import CSane
import Foundation
import ImageIO

/// A scanner that needs no hardware. It replays PNG/JPEG/TIFF frames from a folder (sorted by name; with duplex,
/// files alternate front/back), or draws synthetic pages when no folder is given. Use it for tests, UI work and
/// bug reports: `FOLIO_SIMULATOR=/path/to/frames open Folio.app`, or `FOLIO_SIMULATOR=synthetic`.
///
/// Never put scans of real documents in the repository; record frames of blank or printed test pages instead.
public final class SimulatedScanner: ScannerAdapter, @unchecked Sendable {
    private let source: URL?
    private let lock = NSLock()
    private var cancelled = false
    private var buttonPresses = 0
    public var onRawFrame: ((ScanFrame, Int) -> Void)?
    /// Number of sheets drawn per batch in synthetic mode.
    public var syntheticSheets = 2

    public init(source: URL?) throws {
        if let source {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue else {
                throw SaneError(SANE_STATUS_INVAL, "simulator folder not found: \(source.lastPathComponent)")
            }
        }
        self.source = source
    }

    public var identity: ScannerIdentity {
        ScannerIdentity(vendor: "Scanexus", model: "Simulated scanner", address: source?.lastPathComponent ?? "synthetic")
    }

    public func capabilities() -> ScannerCapabilities {
        ScannerCapabilities(sources: [.feeder, .feederDuplex], colorModes: ColorMode.allCases, resolutions: [150, 200, 300, 600],
                            maxWidthMM: 215.9, maxLengthMM: 355.6, hasStartButton: true, connection: .simulated, backend: "simulator")
    }

    public func status() -> ScannerStatus {
        ScannerStatus(model: identity.displayName, deviceName: identity.address, totalCount: nil, rollerCount: nil)
    }

    /// Simulates a start-button press when the environment asks for it (`FOLIO_SIMULATOR_BUTTON=1`), once.
    public func pollStartButton() throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard ProcessInfo.processInfo.environment["FOLIO_SIMULATOR_BUTTON"] == "1", buttonPresses == 0 else { return false }
        buttonPresses += 1
        return true
    }

    @discardableResult
    public func scanBatch(_ settings: ScanSettings, applyCalibration: Bool, onFrame: (ScanFrame) -> Void) throws -> Int {
        lock.lock(); cancelled = false; lock.unlock()
        let frames = try loadFrames(settings)
        guard !frames.isEmpty else { throw SaneError(SANE_STATUS_NO_DOCS, "feeder empty") }
        var n = 0
        for f in frames {
            lock.lock(); let stop = cancelled; lock.unlock()
            if stop { break }
            onRawFrame?(f, n)
            onFrame(f)
            n += 1
        }
        return n
    }

    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public func close() {}

    // MARK: Frames

    func loadFrames(_ s: ScanSettings) throws -> [ScanFrame] {
        guard let source else { return Self.synthetic(sheets: syntheticSheets, settings: s) }
        let exts: Set<String> = ["png", "jpg", "jpeg", "tif", "tiff"]
        let files = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return files.enumerated().compactMap { i, url in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            return ScanFrame(image: img, side: s.duplex ? i % 2 : 0, dpi: s.dpi)
        }
    }

    /// Draws letter-size pages with a few dark bars (text-like), slightly rotated, on a grey backing, like a feeder
    /// frame. Back sides are blank when `duplex` is on.
    public static func synthetic(sheets: Int, settings s: ScanSettings) -> [ScanFrame] {
        let dpi = max(75, min(s.dpi, 300))
        let w = Int(8.5 * Double(dpi)) + dpi / 4, h = Int(11 * Double(dpi)) + dpi / 2
        var out: [ScanFrame] = []
        for sheet in 0..<max(1, sheets) {
            for side in 0..<(s.duplex ? 2 : 1) {
                guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
                ctx.setFillColor(gray: 0.32, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.saveGState()
                ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
                ctx.rotate(by: CGFloat(sheet % 2 == 0 ? 0.6 : -0.4) * .pi / 180)
                let pw = 8.5 * Double(dpi), ph = 11 * Double(dpi)
                let page = CGRect(x: -pw / 2, y: -ph / 2, width: pw, height: ph)
                ctx.setFillColor(gray: 0.96, alpha: 1); ctx.fill(page)
                if side == 0 {
                    ctx.setFillColor(gray: 0.12, alpha: 1)
                    for line in 0..<18 {
                        let y = page.maxY - Double(dpi) * (1.0 + Double(line) * 0.45)
                        let len = pw * (line % 5 == 4 ? 0.45 : 0.78)
                        ctx.fill(CGRect(x: page.minX + Double(dpi), y: y, width: len, height: Double(dpi) * 0.12))
                    }
                }
                ctx.restoreGState()
                if let img = ctx.makeImage() { out.append(ScanFrame(image: img, side: side, dpi: dpi)) }
            }
        }
        return out
    }
}
