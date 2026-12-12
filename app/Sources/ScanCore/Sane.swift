import CSane
import CoreGraphics
import Foundation

// MARK: - Errors

public struct SaneError: Error, LocalizedError, Sendable {
    public let status: SANE_Status
    public let context: String

    public init(_ status: SANE_Status, _ context: String) {
        self.status = status
        self.context = context
    }

    public var code: UInt32 { status.rawValue }
    public var isNoDocs: Bool { status == SANE_STATUS_NO_DOCS }
    public var isJam: Bool { status == SANE_STATUS_JAMMED }
    /// Errors after which the USB handle should be reopened.
    public var needsReconnect: Bool {
        status == SANE_STATUS_IO_ERROR || status == SANE_STATUS_INVAL && context == "open"
    }

    public var errorDescription: String? {
        switch status {
        case SANE_STATUS_NO_DOCS: return String(localized: "The document feeder is empty. Load the pages top edge up and scan again.", bundle: .main)
        case SANE_STATUS_JAMMED: return String(localized: "Paper jam or double feed. Open the scanner's front unit, remove the pages, and scan again.", bundle: .main)
        case SANE_STATUS_COVER_OPEN: return String(localized: "The scanner cover is open. Close it and try again.", bundle: .main)
        case SANE_STATUS_DEVICE_BUSY: return String(localized: "The scanner is busy. Close CaptureOnTouch or other scanning apps and try again.", bundle: .main)
        case SANE_STATUS_IO_ERROR: return String(localized: "Communication with the scanner failed. Check the USB cable and power; the app will reconnect.", bundle: .main)
        case SANE_STATUS_ACCESS_DENIED: return String(localized: "Access to the scanner was denied.", bundle: .main)
        case SANE_STATUS_NO_MEM: return String(localized: "Out of memory while scanning.", bundle: .main)
        case SANE_STATUS_CANCELLED: return String(localized: "Scan cancelled.", bundle: .main)
        case SANE_STATUS_UNSUPPORTED: return String(localized: "That setting is not supported by the scanner (\(context)).", bundle: .main)
        case SANE_STATUS_INVAL where context == "no scanner found":
            return String(localized: "Scanner not found. Check that it is plugged in by USB, switched on, and that CaptureOnTouch is not running.", bundle: .main)
        case SANE_STATUS_INVAL: return String(localized: "Invalid scanner setting (\(context)).", bundle: .main)
        default:
            let code = Int(status.rawValue), detail = String(cString: sane_strstatus(status))
            return String(localized: "Scanner error \(code) during \(context): \(detail)", bundle: .main)
        }
    }
}

@inline(__always)
func check(_ s: SANE_Status, _ ctx: String) throws {
    guard s == SANE_STATUS_GOOD else { throw SaneError(s, ctx) }
}

// MARK: - Library lifetime

public enum SaneLibrary {
    private static let lock = NSLock()
    private static var initialized = false

    /// Points SANE at a private config dir (dll.conf containing only canon_dr) when available,
    /// falling back to the system defaults (trailing ':' appends default search path).
    public static func initialize(configDir: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard !initialized else { return }
        if let dir = configDir ?? defaultConfigDir() {
            setenv("SANE_CONFIG_DIR", dir + ":", 1)
        }
        var version: SANE_Int = 0
        _ = sane_init(&version, nil)
        initialized = true
    }

    public static func exit() {
        lock.lock(); defer { lock.unlock() }
        guard initialized else { return }
        sane_exit()
        initialized = false
    }

    /// canon_dr config for the DR-C225 / DR-C225 II (USB 0x1083:0x1658). Embedded so the app never depends on files elsewhere.
    static let canonDRConf = """
    # Written by DRScan. Canon DR-C225 / DR-C225 II
    usb 0x1083 0x1658
    """

    static func defaultConfigDir() -> String? {
        if let env = ProcessInfo.processInfo.environment["DRSCAN_SANE_CONFIG"] { return env }
        let fm = FileManager.default
        let dir = AppPaths.support.appendingPathComponent("sane.d", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try canonDRConf.write(to: dir.appendingPathComponent("canon_dr.conf"), atomically: true, encoding: .utf8)
            try "canon_dr\n".write(to: dir.appendingPathComponent("dll.conf"), atomically: true, encoding: .utf8)
            return dir.path
        } catch {
            return nil
        }
    }

    public struct DeviceInfo: Sendable, Hashable {
        public let name, vendor, model, type: String
    }

    public static func devices() -> [DeviceInfo] {
        var list: UnsafeMutablePointer<UnsafePointer<SANE_Device>?>?
        guard sane_get_devices(&list, SANE_Bool(SANE_TRUE)) == SANE_STATUS_GOOD, let list else { return [] }
        var out: [DeviceInfo] = []
        var i = 0
        while let d = list[i] {
            let dev = d.pointee
            out.append(DeviceInfo(name: String(cString: dev.name), vendor: String(cString: dev.vendor),
                                  model: String(cString: dev.model), type: String(cString: dev.type)))
            i += 1
        }
        return out
    }
}

// MARK: - Device

public struct ScanFrame: Sendable {
    public let image: CGImage
    public let side: Int          // 0 = front, 1 = back
    public let dpi: Int
    public init(image: CGImage, side: Int, dpi: Int) { self.image = image; self.side = side; self.dpi = dpi }
}

/// Thin, synchronous wrapper around a SANE handle. Not thread-safe: call from one serial queue.
/// `cancel()` is the exception: the SANE spec allows it from another thread.
public final class SaneDevice: @unchecked Sendable {
    public let info: SaneLibrary.DeviceInfo
    private var handle: SANE_Handle?
    private var optionIndex: [String: Int32] = [:]

    public init(info: SaneLibrary.DeviceInfo) throws {
        self.info = info
        var h: SANE_Handle?
        try check(sane_open(info.name, &h), "open")
        handle = h
        indexOptions()
    }

    deinit { close() }

    public func close() {
        if let h = handle { sane_close(h) }
        handle = nil
    }

    public func cancel() {
        if let h = handle { sane_cancel(h) }
    }

    private func indexOptions() {
        guard let h = handle else { return }
        var count: SANE_Int = 0
        guard sane_control_option(h, 0, SANE_ACTION_GET_VALUE, &count, nil) == SANE_STATUS_GOOD, count > 1 else { return }
        for i in 1..<count {
            guard let d = sane_get_option_descriptor(h, i), let n = d.pointee.name else { continue }
            optionIndex[String(cString: n)] = i
        }
    }

    public func has(_ name: String) -> Bool { optionIndex[name] != nil }

    /// Read-only description of every option the backend exposes (for `folio-cli probe` reports). Never sets anything.
    public struct OptionInfo: Codable, Sendable {
        public var name: String
        public var title: String
        public var type: String
        public var unit: String
        public var active: Bool
        public var settable: Bool
        public var constraint: String
    }

    public func describeOptions() -> [OptionInfo] {
        guard let h = handle else { return [] }
        let types = [SANE_TYPE_BOOL: "bool", SANE_TYPE_INT: "int", SANE_TYPE_FIXED: "fixed", SANE_TYPE_STRING: "string",
                     SANE_TYPE_BUTTON: "button", SANE_TYPE_GROUP: "group"]
        let units = [SANE_UNIT_NONE: "", SANE_UNIT_PIXEL: "px", SANE_UNIT_BIT: "bit", SANE_UNIT_MM: "mm", SANE_UNIT_DPI: "dpi",
                     SANE_UNIT_PERCENT: "%", SANE_UNIT_MICROSECOND: "us"]
        return optionIndex.sorted { $0.value < $1.value }.compactMap { name, i in
            guard let d = sane_get_option_descriptor(h, i)?.pointee else { return nil }
            var c = ""
            switch d.constraint_type {
            case SANE_CONSTRAINT_STRING_LIST: c = stringList(name).joined(separator: " | ")
            case SANE_CONSTRAINT_WORD_LIST: c = wordList(name).map(String.init).joined(separator: " ")
            case SANE_CONSTRAINT_RANGE:
                if let r = d.constraint.range?.pointee {
                    let f = { (w: SANE_Word) in d.type == SANE_TYPE_FIXED ? String(format: "%.2f", Double(w) / 65536.0) : String(w) }
                    c = "\(f(r.min))...\(f(r.max))"
                }
            default: break
            }
            return OptionInfo(name: name, title: d.title.map { String(cString: $0) } ?? "", type: types[d.type] ?? "?",
                              unit: units[d.unit] ?? "", active: d.cap & SANE_CAP_INACTIVE == 0,
                              settable: d.cap & SANE_CAP_SOFT_SELECT != 0, constraint: c)
        }
    }

    private func descriptor(_ name: String) throws -> (Int32, SANE_Option_Descriptor) {
        guard let h = handle else { throw SaneError(SANE_STATUS_INVAL, "closed") }
        guard let i = optionIndex[name], let d = sane_get_option_descriptor(h, i) else {
            throw SaneError(SANE_STATUS_UNSUPPORTED, name)
        }
        return (i, d.pointee)
    }

    public func isActive(_ name: String) -> Bool {
        guard let (_, d) = try? descriptor(name) else { return false }
        return d.cap & SANE_CAP_INACTIVE == 0
    }

    /// Allowed string values for a string-list option (e.g. "source", "mode").
    public func stringList(_ name: String) -> [String] {
        guard let (_, d) = try? descriptor(name), d.constraint_type == SANE_CONSTRAINT_STRING_LIST,
              var p = d.constraint.string_list else { return [] }
        var out: [String] = []
        while let s = p.pointee { out.append(String(cString: s)); p += 1 }
        return out
    }

    public func wordList(_ name: String) -> [Int] {
        guard let (_, d) = try? descriptor(name), d.constraint_type == SANE_CONSTRAINT_WORD_LIST,
              let p = d.constraint.word_list else { return [] }
        return (0..<Int(p[0])).map { Int(p[$0 + 1]) }
    }

    public func set(_ name: String, string value: String) throws {
        let (i, d) = try descriptor(name)
        var buf = [CChar](repeating: 0, count: max(Int(d.size), value.utf8.count + 1))
        _ = value.withCString { strncpy(&buf, $0, buf.count - 1) }
        var info: SANE_Int = 0
        try check(sane_control_option(handle, i, SANE_ACTION_SET_VALUE, &buf, &info), "\(name)=\(value)")
    }

    /// Sets an int, bool or fixed option. Fixed values are given in natural units (mm, %, ...).
    public func set(_ name: String, number value: Double) throws {
        let (i, d) = try descriptor(name)
        var w: SANE_Word = d.type == SANE_TYPE_FIXED ? SANE_Word(value * 65536.0) : SANE_Word(value.rounded())
        var info: SANE_Int = 0
        try check(sane_control_option(handle, i, SANE_ACTION_SET_VALUE, &w, &info), "\(name)=\(value)")
    }

    public func set(_ name: String, bool value: Bool) throws { try set(name, number: value ? 1 : 0) }

    public func number(_ name: String) throws -> Double {
        let (i, d) = try descriptor(name)
        var w: SANE_Word = 0
        try check(sane_control_option(handle, i, SANE_ACTION_GET_VALUE, &w, nil), "get \(name)")
        return d.type == SANE_TYPE_FIXED ? Double(w) / 65536.0 : Double(w)
    }

    /// Fixed-option range maximum in natural units (e.g. max page height in mm).
    public func rangeMax(_ name: String) -> Double? {
        guard let (_, d) = try? descriptor(name), d.constraint_type == SANE_CONSTRAINT_RANGE,
              let r = d.constraint.range?.pointee else { return nil }
        return d.type == SANE_TYPE_FIXED ? Double(r.max) / 65536.0 : Double(r.max)
    }

    // MARK: Acquisition

    /// Starts the next frame. Throws SaneError(NO_DOCS) when the feeder is empty (normal end of batch).
    public func readFrame(cancelled: () -> Bool = { false }) throws -> ScanFrame {
        guard let h = handle else { throw SaneError(SANE_STATUS_INVAL, "closed") }
        try check(sane_start(h), "start")
        var p = SANE_Parameters()
        try check(sane_get_parameters(h, &p), "parameters")
        let side = Int((try? number("side")) ?? 0)
        let dpi = Int((try? number("resolution")) ?? 300)

        var data = Data()
        if p.lines > 0 { data.reserveCapacity(Int(p.bytes_per_line) * Int(p.lines)) }
        let chunk = 256 * 1024
        let buf = UnsafeMutablePointer<SANE_Byte>.allocate(capacity: chunk)
        defer { buf.deallocate() }
        while true {
            if cancelled() { sane_cancel(h); throw SaneError(SANE_STATUS_CANCELLED, "read") }
            var len: SANE_Int = 0
            let s = sane_read(h, buf, SANE_Int(chunk), &len)
            if len > 0 { data.append(buf, count: Int(len)) }
            if s == SANE_STATUS_EOF { break }
            try check(s, "read")
        }
        let image = try Self.makeImage(data: data, params: p)
        return ScanFrame(image: image, side: side, dpi: dpi)
    }

    public func endBatch() { if let h = handle { sane_cancel(h) } }

    static func makeImage(data: Data, params p: SANE_Parameters) throws -> CGImage {
        let width = Int(p.pixels_per_line)
        let bpl = Int(p.bytes_per_line)
        guard width > 0, bpl > 0 else { throw SaneError(SANE_STATUS_INVAL, "empty frame") }
        let height = data.count / bpl
        guard height > 0 else { throw SaneError(SANE_STATUS_INVAL, "empty frame") }

        var pixels: Data
        var components = 1
        switch (p.format, p.depth) {
        case (SANE_FRAME_RGB, 8):
            pixels = data.prefix(bpl * height); components = 3
        case (SANE_FRAME_GRAY, 8):
            pixels = data.prefix(bpl * height)
        case (SANE_FRAME_GRAY, 1):
            // SANE lineart: bit set = black. Expand to 8-bit gray so all downstream code is uniform.
            var out = Data(count: width * height)
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                    for y in 0..<height {
                        let row = y * bpl
                        for x in 0..<width {
                            let bit = (src[row + x >> 3] >> (7 - UInt8(x & 7))) & 1
                            dst[y * width + x] = bit == 1 ? 0 : 255
                        }
                    }
                }
            }
            return try cgImage(out, width: width, height: height, bpl: width, components: 1)
        default:
            throw SaneError(SANE_STATUS_UNSUPPORTED, "frame format \(p.format.rawValue) depth \(p.depth)")
        }
        return try cgImage(pixels, width: width, height: height, bpl: bpl, components: components)
    }

    public static func cgImagePublic(_ d: Data, width: Int, height: Int, bpl: Int, components: Int) throws -> CGImage {
        try cgImage(d, width: width, height: height, bpl: bpl, components: components)
    }

    static func cgImage(_ d: Data, width: Int, height: Int, bpl: Int, components: Int) throws -> CGImage {
        let cs = components == 3 ? CGColorSpace(name: CGColorSpace.sRGB)! : CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: d as CFData),
              let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * components,
                                bytesPerRow: bpl, space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw SaneError(SANE_STATUS_NO_MEM, "image") }
        return img
    }
}
