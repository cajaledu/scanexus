import CoreGraphics
import Foundation
import ImageCaptureCore
import ImageIO
import UniformTypeIdentifiers

// Flatbed / network scanners through Apple's ImageCaptureCore (the same path Image Capture and Preview use).
// Network scanners (eSCL/AirScan, Bonjour) and USB scanners with an ICA driver appear here; the Canon DR-C225 stays on SANE.
//
//   let infos = await NetworkScanner.discover(timeout: 5)
//   let scanner = try await NetworkScanner.open(infos[0])
//   let frame = try await scanner.scanFlatbed(FlatbedSettings(dpi: 300, mode: .color))
//   scanner.close()
//
// ImageCaptureCore delivers its delegate callbacks on the main thread, so everything here is @MainActor. A command-line
// tool must keep the main run loop running while awaiting (see `NetworkScanner.runBlocking`).

public struct FlatbedSettings: Sendable, Equatable, Codable {
    public var dpi = 300
    public var mode: ColorMode = .color
    /// Scan area in inches from the top-left corner of the bed; nil = the whole bed.
    public var areaInches: CGRect?
    public init(dpi: Int = 300, mode: ColorMode = .color, areaInches: CGRect? = nil) {
        self.dpi = dpi; self.mode = mode; self.areaInches = areaInches
    }
    /// Maps the app's batch settings (colour mode and dpi) to a flatbed scan.
    public init(_ s: ScanSettings) { self.init(dpi: s.dpi, mode: s.mode) }
}

public enum NetworkScannerError: LocalizedError, Sendable {
    case notFound(String)
    case openFailed(String)
    case busy(String)
    case offline(String)
    case noFlatbed([String])
    case scanFailed(String)
    case noImage
    case timeout(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .notFound(let n): String(localized: "Scanner “\(n)” was not found. Check that it is switched on and on the same network.", bundle: .main)
        case .openFailed(let m): String(localized: "Could not connect to the scanner: \(m)", bundle: .main)
        case .busy(let m): String(localized: "The scanner is busy (another app or a print job may be using it). \(m)", bundle: .main)
        case .offline(let m): String(localized: "The scanner went offline. \(m)", bundle: .main)
        case .noFlatbed(let units): String(localized: "This scanner has no flatbed (it offers: \(units.joined(separator: ", "))).", bundle: .main)
        case .scanFailed(let m): String(localized: "The scan failed: \(m)", bundle: .main)
        case .noImage: String(localized: "The scanner finished but sent no image.", bundle: .main)
        case .timeout(let what): String(localized: "The scanner did not answer in time (\(what)).", bundle: .main)
        case .cancelled: String(localized: "Scan cancelled.", bundle: .main)
        }
    }
}

/// What ImageCaptureCore reports about the flatbed after it is selected.
public struct FlatbedCapabilities: Sendable, CustomStringConvertible {
    public var resolutions: [Int]
    public var preferredResolutions: [Int]
    public var bitDepths: [Int]
    public var bedInches: CGSize
    public var nativeResolution: Int
    /// "75-1200" style summary of a sorted list of integers.
    static func ranges(_ v: [Int]) -> String {
        var out: [String] = []; var i = 0
        while i < v.count {
            var j = i
            while j + 1 < v.count && v[j + 1] == v[j] + 1 { j += 1 }
            out.append(j > i ? "\(v[i])-\(v[j])" : "\(v[i])"); i = j + 1
        }
        return out.joined(separator: ",")
    }
    public var description: String {
        String(format: "bed %.2fx%.2f in, native %d dpi, resolutions %@, preferred %@, bit depths %@",
               bedInches.width, bedInches.height, nativeResolution, Self.ranges(resolutions),
               preferredResolutions.map(String.init).joined(separator: ","), bitDepths.map(String.init).joined(separator: ","))
    }
}

@MainActor
public final class NetworkScanner: NSObject {
    public struct Info: Sendable, Hashable, Identifiable, CustomStringConvertible {
        public let id: String            // ImageCaptureCore UUID (stable across launches for the same device)
        public let name: String
        public let transport: String     // "TCP/IP", "USB", ...
        public let location: String      // "local", "shared", "bonjour", "bluetooth"
        public let isRemote: Bool
        public var description: String { "\(name) [\(transport), \(location)] id=\(id)" }
    }

    // MARK: Discovery (one long-lived browser for the process)

    private static let browser = Browser()

    /// Browses for scanners for up to `timeout` seconds and returns everything seen (local USB + network/shared).
    /// Returns early once devices were found and the browser reports no more coming (after ≥ 1.5 s).
    public static func discover(timeout: TimeInterval = 5) async -> [Info] {
        await browser.discover(timeout: timeout)
    }

    /// Devices currently known to the background browser (no waiting).
    public static var known: [Info] { browser.devices.map(Browser.info) }

    // MARK: Session

    public let info: Info
    private let device: ICScannerDevice
    private var openCont: CheckedContinuation<Void, Error>?
    private var selectCont: CheckedContinuation<ICScannerFunctionalUnit, Error>?
    private var scanCont: CheckedContinuation<URL, Error>?
    private var scannedURLs: [URL] = []
    private var lastStatus: String = ""
    private let workDir: URL

    private init(device: ICScannerDevice, info: Info) {
        self.device = device; self.info = info
        workDir = FileManager.default.temporaryDirectory.appendingPathComponent("folio-flatbed-\(UUID().uuidString)")
        super.init()
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        device.delegate = self
    }

    /// Opens a session on a discovered scanner (by id, falling back to name). Waits up to `timeout` for it to become
    /// available (network scanners can take a few seconds to answer).
    public static func open(_ info: Info, timeout: TimeInterval = 20) async throws -> NetworkScanner {
        var dev = browser.devices.first { $0.uuidString == info.id } ?? browser.devices.first { $0.name == info.name }
        if dev == nil {
            _ = await discover(timeout: 5)
            dev = browser.devices.first { $0.uuidString == info.id } ?? browser.devices.first { $0.name == info.name }
        }
        guard let dev else { throw NetworkScannerError.notFound(info.name) }
        let s = NetworkScanner(device: dev, info: info)
        try await s.openSession(timeout: timeout)
        return s
    }

    /// Opens the first scanner whose name contains `name` (case-insensitive), or the first one found.
    public static func open(named name: String?, discoverTimeout: TimeInterval = 6) async throws -> NetworkScanner {
        let infos = await discover(timeout: discoverTimeout)
        guard let i = infos.first(where: { name == nil || $0.name.localizedCaseInsensitiveContains(name!) }) else {
            throw NetworkScannerError.notFound(name ?? "any scanner")
        }
        return try await open(i)
    }

    private func openSession(timeout: TimeInterval) async throws {
        if device.hasOpenSession { return }
        try await withTimeout(timeout, "opening the session") {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                self.openCont = c
                self.device.requestOpenSession()
            }
        } onTimeout: { self.openCont?.resume(throwing: NetworkScannerError.timeout("opening the session")); self.openCont = nil }
    }

    public func close() {
        if device.hasOpenSession { device.requestCloseSession() }
        try? FileManager.default.removeItem(at: workDir)   // only our own temp folder
    }

    public var functionalUnits: [String] {
        device.availableFunctionalUnitTypes.compactMap { ICScannerFunctionalUnitType(rawValue: $0.uintValue) }.map(Self.unitName)
    }

    static func unitName(_ t: ICScannerFunctionalUnitType) -> String {
        switch t {
        case .flatbed: "flatbed"
        case .documentFeeder: "document feeder"
        case .positiveTransparency: "positive transparency"
        case .negativeTransparency: "negative transparency"
        @unknown default: "unit \(t.rawValue)"
        }
    }

    /// Selects the flatbed and returns what it supports.
    @discardableResult
    public func selectFlatbed(timeout: TimeInterval = 15) async throws -> FlatbedCapabilities {
        let fb = try await flatbedUnit(timeout: timeout)
        return Self.capabilities(fb)
    }

    private func flatbedUnit(timeout: TimeInterval) async throws -> ICScannerFunctionalUnitFlatbed {
        if let fb = device.selectedFunctionalUnit as? ICScannerFunctionalUnitFlatbed { return fb }
        let types = device.availableFunctionalUnitTypes.map(\.uintValue)
        if !types.isEmpty && !types.contains(ICScannerFunctionalUnitType.flatbed.rawValue) {
            throw NetworkScannerError.noFlatbed(functionalUnits)
        }
        let unit = try await withTimeout(timeout, "selecting the flatbed") {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<ICScannerFunctionalUnit, Error>) in
                self.selectCont = c
                self.device.requestSelect(.flatbed)
            }
        } onTimeout: { self.selectCont?.resume(throwing: NetworkScannerError.timeout("selecting the flatbed")); self.selectCont = nil }
        guard let fb = unit as? ICScannerFunctionalUnitFlatbed else { throw NetworkScannerError.noFlatbed(functionalUnits) }
        return fb
    }

    static func capabilities(_ fb: ICScannerFunctionalUnitFlatbed) -> FlatbedCapabilities {
        let toInches: CGFloat = fb.measurementUnit == .centimeters ? 1 / 2.54 : (fb.measurementUnit == .points ? 1 / 72 : 1)
        return FlatbedCapabilities(resolutions: Array(fb.supportedResolutions), preferredResolutions: Array(fb.preferredResolutions),
                                   bitDepths: Array(fb.supportedBitDepths),
                                   bedInches: CGSize(width: fb.physicalSize.width * toInches, height: fb.physicalSize.height * toInches),
                                   nativeResolution: fb.nativeXResolution)
    }

    /// Nearest supported resolution (prefers the exact value, then the closest preferred/supported one).
    static func pickResolution(_ want: Int, supported: [Int], preferred: [Int]) -> Int {
        if supported.contains(want) || (supported.isEmpty && preferred.isEmpty) { return want }
        let pool = supported.isEmpty ? preferred : supported
        return pool.min { abs($0 - want) < abs($1 - want) } ?? want
    }

    /// One flatbed scan. Returns the image as a ScanFrame (side 0, the resolution actually used) ready for
    /// `PageProcessor.process` or `FlatbedDetect`.
    public func scanFlatbed(_ settings: FlatbedSettings = FlatbedSettings(), timeout: TimeInterval = 240) async throws -> ScanFrame {
        let fb = try await flatbedUnit(timeout: 15)
        let caps = Self.capabilities(fb)
        let dpi = Self.pickResolution(settings.dpi, supported: caps.resolutions, preferred: caps.preferredResolutions)
        fb.measurementUnit = .inches
        fb.resolution = dpi
        switch settings.mode {
        case .color: fb.pixelDataType = .RGB; fb.bitDepth = .depth8Bits
        case .gray: fb.pixelDataType = .gray; fb.bitDepth = .depth8Bits
        case .lineart:
            fb.pixelDataType = .BW
            fb.bitDepth = caps.bitDepths.contains(1) ? .depth1Bit : .depth8Bits
        }
        let bed = CGRect(origin: .zero, size: fb.physicalSize)
        fb.scanArea = settings.areaInches.map { $0.intersection(bed) } ?? bed

        device.transferMode = .fileBased
        device.downloadsDirectory = workDir
        device.documentName = "scan-\(Int(Date().timeIntervalSince1970))"
        device.documentUTI = UTType.tiff.identifier
        scannedURLs = []

        let url = try await withTimeout(timeout, "scanning") {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
                self.scanCont = c
                self.device.requestScan()
            }
        } onTimeout: {
            self.device.cancelScan()
            self.scanCont?.resume(throwing: NetworkScannerError.timeout("scanning")); self.scanCont = nil
        }
        // Decode now: CGImageSource images are lazy and the temp file is deleted below.
        let opts = [kCGImageSourceShouldCacheImmediately: true, kCGImageSourceShouldCache: true] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let lazy = CGImageSourceCreateImageAtIndex(src, 0, opts),
              let img = Self.materialize(lazy) else {
            throw NetworkScannerError.noImage
        }
        // Prefer the resolution recorded in the file (the scanner may have substituted one).
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let fileDPI = (props?[kCGImagePropertyDPIWidth] as? NSNumber)?.intValue
        try? FileManager.default.removeItem(at: url)
        return ScanFrame(image: img, side: 0, dpi: fileDPI.flatMap { $0 > 0 ? $0 : nil } ?? dpi)
    }

    /// Stops the scan in progress. The caller is answered at once with `.cancelled`; some scanners take a while to
    /// stop, and some finish the page anyway.
    public func cancelScan() {
        guard scanCont != nil else { return }
        device.cancelScan()
        scanCont?.resume(throwing: NetworkScannerError.cancelled); scanCont = nil
    }

    /// Copies an image into memory-backed pixels (independent of any file).
    static func materialize(_ img: CGImage) -> CGImage? {
        let gray = img.colorSpace?.model == .monochrome
        let cs = gray ? CGColorSpaceCreateDeviceGray() : (CGColorSpace(name: CGColorSpace.sRGB)!)
        let info = gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: info) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage()
    }

    // MARK: Helpers

    private func withTimeout<T>(_ seconds: TimeInterval, _ what: String, _ op: () async throws -> T,
                                onTimeout: @escaping @MainActor () -> Void) async throws -> T {
        let timer = Task { @MainActor in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            onTimeout()
        }
        defer { timer.cancel() }
        return try await op()
    }

    static func describe(_ error: Error?, fallback: String) -> NetworkScannerError {
        guard let error else { return .scanFailed(fallback) }
        let ns = error as NSError
        let msg = ns.localizedDescription + " (\(ns.domain) \(ns.code))"
        let lower = msg.lowercased()
        // ImageCaptureCore error codes (ImageCaptureConstants.h) plus the wording eSCL drivers put in their messages.
        if ns.code == -9958 || ns.code == -9954 || lower.contains("busy") || lower.contains("in use") { return .busy(msg) }
        if ns.code == -9923 || lower.contains("offline") || lower.contains("not connected") || lower.contains("timed out") { return .offline(msg) }
        if ns.code == -9927 || ns.code == -9945 || ns.code == -9946 { return .openFailed(msg) }
        if lower.contains("cover") || lower.contains("lid") { return .scanFailed(String(localized: "The scanner cover is open.", bundle: .main) + " " + msg) }
        return .scanFailed(msg)
    }

    /// Runs async work from synchronous code (command-line tools) while keeping the main run loop alive, which
    /// ImageCaptureCore needs to deliver its callbacks. Must be called on the main thread.
    public nonisolated static func runBlocking<T: Sendable>(_ work: @escaping @MainActor @Sendable () async throws -> T) throws -> T {
        precondition(Thread.isMainThread)
        nonisolated(unsafe) var result: Result<T, Error>?
        Task { @MainActor in
            do { result = .success(try await work()) } catch { result = .failure(error) }
        }
        while result == nil { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
        return try result!.get()
    }
}

// MARK: Delegates

extension NetworkScanner: ICScannerDeviceDelegate {
    public nonisolated func didRemove(_ device: ICDevice) {
        MainActor.assumeIsolated {
            let e = NetworkScannerError.offline(String(localized: "It disappeared from the network.", bundle: .main))
            openCont?.resume(throwing: e); openCont = nil
            selectCont?.resume(throwing: e); selectCont = nil
            scanCont?.resume(throwing: e); scanCont = nil
        }
    }

    public nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                openCont?.resume(throwing: NetworkScannerError.openFailed(Self.describe(error, fallback: "").localizedDescription))
                openCont = nil
            }
            // Success is reported by scannerDeviceDidBecomeAvailable (the device is ready for commands).
            else if device.hasOpenSession, (device as? ICScannerDevice)?.availableFunctionalUnitTypes.isEmpty == false {
                openCont?.resume(); openCont = nil
            }
        }
    }

    public nonisolated func scannerDeviceDidBecomeAvailable(_ scanner: ICScannerDevice) {
        MainActor.assumeIsolated { openCont?.resume(); openCont = nil }
    }

    public nonisolated func deviceDidBecomeReady(_ device: ICDevice) {
        MainActor.assumeIsolated { openCont?.resume(); openCont = nil }
    }

    public nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}

    public nonisolated func device(_ device: ICDevice, didEncounterError error: Error?) {
        MainActor.assumeIsolated {
            let e = Self.describe(error, fallback: "unknown device error")
            openCont?.resume(throwing: e); openCont = nil
            selectCont?.resume(throwing: e); selectCont = nil
            scanCont?.resume(throwing: e); scanCont = nil
        }
    }

    public nonisolated func device(_ device: ICDevice, didReceiveStatusInformation status: [ICDeviceStatus: Any]) {
        MainActor.assumeIsolated {
            lastStatus = status.map { "\($0.key.rawValue)=\($0.value)" }.joined(separator: " ")
            if ProcessInfo.processInfo.environment["FOLIO_ICC_DEBUG"] != nil { FileHandle.standardError.write("ICC status: \(lastStatus)\n".data(using: .utf8)!) }
        }
    }

    public nonisolated func scannerDevice(_ scanner: ICScannerDevice, didSelect functionalUnit: ICScannerFunctionalUnit, error: Error?) {
        MainActor.assumeIsolated {
            if let error { selectCont?.resume(throwing: Self.describe(error, fallback: "")) } else { selectCont?.resume(returning: functionalUnit) }
            selectCont = nil
        }
    }

    public nonisolated func scannerDevice(_ scanner: ICScannerDevice, didScanTo url: URL) {
        MainActor.assumeIsolated { scannedURLs.append(url) }
    }

    public nonisolated func scannerDevice(_ scanner: ICScannerDevice, didCompleteScanWithError error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                scanCont?.resume(throwing: Self.describe(error, fallback: lastStatus))
            } else if let u = scannedURLs.last {
                scanCont?.resume(returning: u)
            } else if let u = (try? FileManager.default.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil))?.first {
                scanCont?.resume(returning: u)   // some drivers write the file without calling didScanTo
            } else {
                scanCont?.resume(throwing: NetworkScannerError.noImage)
            }
            scanCont = nil
        }
    }
}

@MainActor
private final class Browser: NSObject, ICDeviceBrowserDelegate {
    let browser = ICDeviceBrowser()
    var devices: [ICScannerDevice] = []
    var moreComing = true
    var started = false

    override init() {
        super.init()
        browser.delegate = self
        let mask = ICDeviceTypeMask.scanner.rawValue | ICDeviceLocationTypeMask.local.rawValue | ICDeviceLocationTypeMask.shared.rawValue
            | ICDeviceLocationTypeMask.bonjour.rawValue | ICDeviceLocationTypeMask.bluetooth.rawValue
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: mask) ?? .scanner
    }

    func discover(timeout: TimeInterval) async -> [NetworkScanner.Info] {
        if !started { started = true; moreComing = true; browser.start() }
        let t0 = Date()
        while Date().timeIntervalSince(t0) < timeout {
            if !devices.isEmpty && !moreComing && Date().timeIntervalSince(t0) > 1.5 { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return devices.map(Self.info)
    }

    static func info(_ d: ICScannerDevice) -> NetworkScanner.Info {
        let loc = d.isRemote ? (d.transportType == ICDeviceTransport.transportTypeTCPIP.rawValue ? "network" : "shared") : "local"
        return NetworkScanner.Info(id: d.uuidString ?? d.name ?? "?", name: d.name ?? "Scanner",
                                   transport: Self.transportName(d.transportType), location: loc, isRemote: d.isRemote)
    }

    static func transportName(_ t: String?) -> String {
        switch t {
        case ICDeviceTransport.transportTypeUSB.rawValue?: "USB"
        case ICDeviceTransport.transportTypeTCPIP.rawValue?: "TCP/IP"
        case ICDeviceTransport.transportTypeBluetooth.rawValue?: "Bluetooth"
        case ICDeviceTransport.transportTypeMassStorage.rawValue?: String(localized: "Mass storage", bundle: .main)
        default: t ?? "unknown"
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        MainActor.assumeIsolated {
            self.moreComing = moreComing
            if let s = device as? ICScannerDevice, !devices.contains(where: { $0 === s }) { devices.append(s) }
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        MainActor.assumeIsolated { devices.removeAll { $0 === device } }
    }

    nonisolated func deviceBrowserDidEnumerateLocalDevices(_ browser: ICDeviceBrowser) {
        MainActor.assumeIsolated { if devices.isEmpty { moreComing = true } }
    }
}
