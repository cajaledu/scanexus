import CoreGraphics
import Foundation

// Scanner adapters
// ----------------
// Everything the app needs from a scanner goes through `ScannerAdapter`. An adapter turns one kind of scanner
// (a SANE backend, ImageCaptureCore, the simulator, ...) into frames; `PageProcessor` does the rest (crop,
// straighten, rotate, blank detection, OCR). The UI reads `ScannerCapabilities` and shows only what the scanner can do.
//
// To support a new scanner, most contributors only need a model profile (profiles/<vendor>/<model>.json).
// A new adapter is needed only for a new *kind* of scanner. See CONTRIBUTING.md and docs/ARCHITECTURE.md.

/// Where the paper is.
public enum ScanSource: String, Codable, Sendable, CaseIterable {
    case feeder          // sheet feeder (ADF), one side
    case feederDuplex    // sheet feeder, both sides in one pass
    case flatbed
}

public enum ScannerConnection: String, Codable, Sendable { case usb, network, simulated }

/// What a scanner can do, as reported by its adapter (and refined by its model profile).
public struct ScannerCapabilities: Codable, Sendable, Equatable {
    public var sources: [ScanSource]
    public var colorModes: [ColorMode]
    public var resolutions: [Int]
    /// Largest scan area in millimetres (nil = unknown).
    public var maxWidthMM: Double?
    public var maxLengthMM: Double?
    public var hasStartButton: Bool
    public var connection: ScannerConnection
    /// Which adapter produced this, e.g. "sane:canon_dr", "imagecapture", "simulator".
    public var backend: String

    public init(sources: [ScanSource], colorModes: [ColorMode], resolutions: [Int], maxWidthMM: Double? = nil,
                maxLengthMM: Double? = nil, hasStartButton: Bool = false, connection: ScannerConnection, backend: String) {
        self.sources = sources; self.colorModes = colorModes; self.resolutions = resolutions
        self.maxWidthMM = maxWidthMM; self.maxLengthMM = maxLengthMM
        self.hasStartButton = hasStartButton; self.connection = connection; self.backend = backend
    }

    public var hasFeeder: Bool { sources.contains(.feeder) || sources.contains(.feederDuplex) }
    public var hasDuplex: Bool { sources.contains(.feederDuplex) }
    public var hasFlatbed: Bool { sources.contains(.flatbed) }
}

/// Identity of a connected scanner.
public struct ScannerIdentity: Codable, Sendable, Equatable {
    public var vendor: String
    public var model: String
    /// Adapter-specific address (SANE device name, ImageCaptureCore id, simulator folder).
    public var address: String
    /// USB vendor/product id when known, e.g. "1083:1658".
    public var usbID: String?
    public init(vendor: String, model: String, address: String, usbID: String? = nil) {
        self.vendor = vendor; self.model = model; self.address = address; self.usbID = usbID
    }
    public var displayName: String { "\(vendor) \(model)" }
}

/// One open scanner. Implementations must be safe to call from a background task; `cancel()` may be called from
/// any thread while `scanBatch` runs.
public protocol ScannerAdapter: AnyObject, Sendable {
    var identity: ScannerIdentity { get }
    func capabilities() -> ScannerCapabilities
    func status() -> ScannerStatus
    /// Hardware start button state. Throws when the scanner stopped responding (unplugged, switched off).
    func pollStartButton() throws -> Bool
    /// Scans until the source is empty (feeder) or once (flatbed). Calls `onFrame` for every side.
    @discardableResult
    func scanBatch(_ settings: ScanSettings, applyCalibration: Bool, onFrame: (ScanFrame) -> Void) throws -> Int
    /// Optional diagnostics hook: every frame exactly as the scanner sent it, with its index in the batch.
    var onRawFrame: ((ScanFrame, Int) -> Void)? { get set }
    func cancel()
    func close()
}

public extension ScannerAdapter {
    @discardableResult
    func scanBatch(_ settings: ScanSettings, onFrame: (ScanFrame) -> Void) throws -> Int {
        try scanBatch(settings, applyCalibration: true, onFrame: onFrame)
    }
}

/// Opens the scanner the app should use. `FOLIO_SIMULATOR=<folder or "synthetic">` selects the simulator, so the
/// whole app can be run and tested without hardware.
public enum ScannerAdapters {
    public static func openDefault(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> any ScannerAdapter {
        if let sim = environment["FOLIO_SIMULATOR"], !sim.isEmpty {
            return try SimulatedScanner(source: sim == "synthetic" ? nil : URL(fileURLWithPath: sim))
        }
        return try ScanSession.open()
    }
}
