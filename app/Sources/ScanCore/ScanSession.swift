import CSane
import CoreGraphics
import Foundation

public enum ColorMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case color = "Color", gray = "Gray", lineart = "Lineart"
    public var id: String { rawValue }
    public var label: String { self == .lineart ? String(localized: "Black & White", bundle: .main) : (self == .gray ? String(localized: "Grayscale", bundle: .main) : String(localized: "Color", bundle: .main)) }
}

public enum PaperSize: String, CaseIterable, Codable, Sendable, Identifiable {
    case letter, legal, a4, a5, auto
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .letter: String(localized: "Letter", bundle: .main); case .legal: String(localized: "Legal", bundle: .main); case .a4: "A4"; case .a5: "A5"; case .auto: String(localized: "Auto (crop to page)", bundle: .main)
        }
    }
    /// width, height in mm; nil height = max length (used with software crop)
    var mm: (Double, Double?) {
        switch self {
        case .letter: (215.9, 279.4); case .legal: (215.9, 355.6); case .a4: (210, 297)
        case .a5: (148, 210); case .auto: (215.9, nil)
        }
    }
}

public enum ScanKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case document, photo
    public var id: String { rawValue }
    public var label: String { self == .document ? String(localized: "Document", bundle: .main) : String(localized: "Photo", bundle: .main) }
}

public enum DocEnhance: String, CaseIterable, Codable, Sendable, Identifiable {
    case none, natural, clean, faded, bw
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .none: String(localized: "None", bundle: .main)
        case .natural: String(localized: "Natural", bundle: .main)
        case .clean: String(localized: "Clean background", bundle: .main)
        case .faded: String(localized: "Recover faded text", bundle: .main)
        case .bw: String(localized: "Black & white (adaptive)", bundle: .main)
        }
    }
    public var help: String {
        switch self {
        case .none: String(localized: "Keep the scan as it comes from the scanner.", bundle: .main)
        case .natural: String(localized: "True to the original: white paper without the yellow or grey cast, real colours, shadows and stickers kept.", bundle: .main)
        case .clean: String(localized: "White paper: removes the grey cast, wrinkle shadows and most show-through, keeps the ink.", bundle: .main)
        case .faded: String(localized: "Clean background, then darkens light or faded writing and sharpens it.", bundle: .main)
        case .bw: String(localized: "Pure black and white from a cleaned grey scan. Smallest files, crisp text.", bundle: .main)
        }
    }
}

/// How pages are put in the feeder. The DR-C225 pulls pages in from the bottom, so a page loaded top edge up is read
/// bottom edge first and every frame arrives upside down.
public enum FeedOrientation: String, CaseIterable, Codable, Sendable, Identifiable {
    case topUp, topFirst
    public var id: String { rawValue }
    public var label: String { self == .topUp ? String(localized: "Top edge up (as you load them)", bundle: .main) : String(localized: "Top edge into the feeder first", bundle: .main) }
    /// Clockwise degrees applied to every frame before any other processing.
    public var baseRotation: Int { self == .topUp ? 180 : 0 }
}

public struct PhotoEnhance: Codable, Sendable, Equatable {
    public var autoFix = true
    public var redEye = true
    public var denoise = true
    public var sharpen = true
    public var restoreColor = false
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); let def = PhotoEnhance()
        autoFix = try c.decodeIfPresent(Bool.self, forKey: .autoFix) ?? def.autoFix
        redEye = try c.decodeIfPresent(Bool.self, forKey: .redEye) ?? def.redEye
        denoise = try c.decodeIfPresent(Bool.self, forKey: .denoise) ?? def.denoise
        sharpen = try c.decodeIfPresent(Bool.self, forKey: .sharpen) ?? def.sharpen
        restoreColor = try c.decodeIfPresent(Bool.self, forKey: .restoreColor) ?? def.restoreColor
    }
}

/// Everything about how a batch is scanned and processed (the "top half").
public struct ScanSettings: Codable, Sendable, Equatable {
    public var kind: ScanKind = .document
    public var feed: FeedOrientation = .topUp
    public var duplex = true
    public var mode: ColorMode = .gray
    public var dpi = 300
    public var paper: PaperSize = .letter
    public var brightness = 0
    public var contrast = 0
    public var doubleFeedDetection = true
    public var deskew = true
    /// App: blank pages arrive excluded. CLI/server: blank pages are dropped.
    public var skipBlankPages = true
    public var autoRotate = true
    public var autoCrop = true
    public var docEnhance: DocEnhance = .none
    public var photo = PhotoEnhance()
    public var ocr = true
    public var ocrLanguages = ["es-ES", "en-US"]
    public init() {}

    /// Tolerant decoding: settings saved by older versions keep working when fields are added.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); let def = ScanSettings()
        func v<T: Decodable>(_ k: CodingKeys, _ dv: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? dv }
        kind = v(.kind, def.kind); feed = v(.feed, def.feed); duplex = v(.duplex, def.duplex); mode = v(.mode, def.mode); dpi = v(.dpi, def.dpi)
        paper = v(.paper, def.paper); brightness = v(.brightness, def.brightness); contrast = v(.contrast, def.contrast)
        doubleFeedDetection = v(.doubleFeedDetection, def.doubleFeedDetection); deskew = v(.deskew, def.deskew)
        skipBlankPages = v(.skipBlankPages, def.skipBlankPages); autoRotate = v(.autoRotate, def.autoRotate)
        autoCrop = v(.autoCrop, def.autoCrop); docEnhance = v(.docEnhance, def.docEnhance); photo = v(.photo, def.photo)
        ocr = v(.ocr, def.ocr); ocrLanguages = v(.ocrLanguages, def.ocrLanguages)
    }

    /// Short human summary for preset cards, e.g. "Duplex · Gray · 300 dpi".
    public var summary: String {
        var parts = [duplex ? String(localized: "Duplex", bundle: .main) : String(localized: "Single-sided", bundle: .main), mode.label, String(localized: "\(dpi) dpi", bundle: .main)]
        if kind == .photo { parts.insert(String(localized: "Photo", bundle: .main), at: 0) }
        if kind == .document && docEnhance != .none { parts.append(docEnhance.label) }
        return parts.joined(separator: " · ")
    }
}

public struct ScannerStatus: Sendable {
    public var model: String
    public var deviceName: String
    public var totalCount: Int?
    public var rollerCount: Int?
}

/// One open scanner. All SANE calls happen on `queue`.
public final class ScanSession: @unchecked Sendable {
    public let device: SaneDevice
    public let queue = DispatchQueue(label: "drscan.sane")
    private let cancelFlag = NSLock()
    private var _cancelled = false
    public var cancelled: Bool {
        get { cancelFlag.lock(); defer { cancelFlag.unlock() }; return _cancelled }
        set { cancelFlag.lock(); _cancelled = newValue; cancelFlag.unlock() }
    }

    private init(device: SaneDevice) { self.device = device }

    /// Finds and opens the first Canon DR device (or a specific SANE name).
    public static func open(preferred name: String? = nil) throws -> ScanSession {
        DriverHooks.willOpenUSBScanner.forEach { $0() }
        SaneLibrary.initialize()
        let devs = SaneLibrary.devices()
        guard let info = devs.first(where: { $0.name == name }) ?? devs.first(where: { $0.vendor.uppercased().contains("CANON") }) ?? devs.first
        else { throw SaneError(SANE_STATUS_INVAL, "no scanner found") } // SANE_STATUS_INVAL
        return ScanSession(device: try SaneDevice(info: info))
    }

    public func status() -> ScannerStatus {
        queue.sync {
            ScannerStatus(model: "\(device.info.vendor) \(device.info.model)", deviceName: device.info.name,
                          totalCount: (try? device.number("total-counter")).map { Int($0) },
                          rollerCount: (try? device.number("roller-counter")).map { Int($0) })
        }
    }

    /// True while the scanner's start button is held/was pressed (hardware sensor).
    public func startButtonPressed() -> Bool {
        queue.sync { ((try? device.number("start")) ?? 0) != 0 }
    }

    /// Reads the start-button sensor; throws if the scanner stopped responding (unplugged / powered off).
    public func pollStartButton() throws -> Bool {
        try queue.sync { try device.number("start") != 0 }
    }

    public func close() { queue.sync { device.close() } }

    func apply(_ s: ScanSettings) throws {
        let d = device
        let sources = d.stringList("source")
        let wanted = s.duplex ? "ADF Duplex" : "ADF Front"
        try d.set("source", string: sources.contains(wanted) ? wanted : (sources.first ?? wanted))
        try d.set("mode", string: s.mode.rawValue)
        try d.set("resolution", number: Double(s.dpi))

        let maxW = d.rangeMax("page-width") ?? 215.872
        let maxH = d.rangeMax("page-height") ?? 355.6
        // Feeder: always ask for the scanner's full length (14.1" on the DR-C225). With automatic length detection the
        // scanner stops at the end of each page, and short pages are cropped, so a page-size choice is not needed.
        // The feeder window is always the scanner's full width; `ScanSettings.paper` is kept only so saved presets still load.
        let pw = min(215.9, maxW), ph = maxH
        try d.set("page-width", number: pw)
        try d.set("page-height", number: ph)
        try d.set("tl-x", number: 0)
        try d.set("tl-y", number: 0)
        try d.set("br-x", number: min(pw, d.rangeMax("br-x") ?? pw))
        try d.set("br-y", number: min(ph, d.rangeMax("br-y") ?? ph))

        if d.isActive("brightness") { try? d.set("brightness", number: Double(s.brightness)) }
        if d.isActive("contrast") { try? d.set("contrast", number: Double(s.contrast)) }
        if d.has("df-length") { try? d.set("df-length", bool: s.doubleFeedDetection) }
        if d.has("df-thickness") { try? d.set("df-thickness", bool: s.doubleFeedDetection) }
        // SANE's software deskew rotates the whole frame (backing included), which defeats our paper detection.
        if d.has("swdeskew") { try? d.set("swdeskew", bool: s.deskew && !s.autoCrop) }
        if d.has("swcrop") { try? d.set("swcrop", bool: false) }
    }

    /// Scans until the feeder is empty. `onFrame` is called on the SANE queue for every side.
    /// Returns the number of frames. Throws on real errors (jam, I/O...), not on empty feeder after ≥1 page.
    @discardableResult
    public func scanBatch(_ s: ScanSettings, applyCalibration: Bool = true, onFrame: (ScanFrame) -> Void) throws -> Int {
        try queue.sync {
            cancelled = false
            try apply(s)
            var n = 0
            defer { device.endBatch() }
            while !cancelled {
                do {
                    let raw = try device.readFrame(cancelled: { self.cancelled })
                    onRawFrame?(raw, n)   // diagnostics: the frame exactly as the scanner sent it (before calibration)
                    let f = applyCalibration ? Calibration.apply(raw, mode: s.mode) : raw
                    n += 1
                    onFrame(f)
                } catch let e as SaneError where e.isNoDocs && n > 0 {
                    break
                }
            }
            return n
        }
    }

    /// Optional hook receiving every uncalibrated frame and its index in the batch (raw-frame capture).
    public var onRawFrame: ((ScanFrame, Int) -> Void)?

    public func cancel() {
        cancelled = true
        device.cancel()
    }
}
