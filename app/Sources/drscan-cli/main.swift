import CoreGraphics
import Foundation
import ImageIO
import ScanCore
import UniformTypeIdentifiers

// drscan-cli — headless front end for the same ScanCore used by the app (testing, automation, NAS-less LAN use).
//   drscan-cli list
//   drscan-cli status
//   drscan-cli probe [--scan] [-o report.json]   (capability report for a scanner report issue; read-only unless --scan)
//   drscan-cli scan [--simplex] [--mode color|gray|lineart] [--dpi 300] [--paper letter|legal|a4|a5|auto]
//                   [--no-ocr] [--no-rotate] [--keep-blank] [--no-dfd] [--png DIR] -o out.pdf
//   drscan-cli process [--dpi 300] [--no-ocr] [--no-rotate] -o out.pdf in1.png in2.png ...   (offline pipeline test)
//   drscan-cli wait-button      (blocks until the scanner's start button is pressed)
//   drscan-cli net-list [--probe]                       (ImageCaptureCore scanners: network + local; --probe opens each, lists the flatbed)
//   drscan-cli net-scan [--name EPSON] [--dpi 300] [--mode color|gray|lineart] -o scan.png   (flatbed scan)
//   drscan-cli detect-corners in.png [--fallback-only] [--multi] [--apply -o out.png]          (flatbed quad detection)

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ f: String) -> Bool { if let i = args.firstIndex(of: f) { args.remove(at: i); return true }; return false }
func value(_ f: String) -> String? {
    guard let i = args.firstIndex(of: f), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
}
func fail(_ msg: String, _ code: Int32 = 1) -> Never { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!); exit(code) }
func log(_ msg: String) { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!) }

let cmd = args.isEmpty ? "status" : args.removeFirst()
var s = ScanSettings()
s.duplex = !flag("--simplex")
s.ocr = !flag("--no-ocr")
s.autoRotate = !flag("--no-rotate")
s.skipBlankPages = !flag("--keep-blank")
s.doubleFeedDetection = !flag("--no-dfd")
s.deskew = !flag("--no-deskew")
s.autoCrop = !flag("--no-crop")
if flag("--top-first") { s.feed = .topFirst }
if let e = value("--enhance").flatMap(DocEnhance.init(rawValue:)) { s.docEnhance = e }
if flag("--photo") { s.kind = .photo; s.ocr = false }
if let m = value("--mode") { s.mode = ColorMode.allCases.first { $0.rawValue.lowercased() == m.lowercased() } ?? .gray }
if let d = value("--dpi").flatMap(Int.init) { s.dpi = d }
if let p = value("--paper").flatMap(PaperSize.init(rawValue:)) { s.paper = p }
let out = value("-o")
let pngDir = value("--png")

func savePNG(_ img: CGImage, _ url: URL) {
    guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
}

func finish(_ pages: [ScannedPage], t0: Date) {
    let kept = pages.filter { !(s.skipBlankPages && $0.isBlank) }
    for (i, p) in pages.enumerated() {
        log(String(format: "  page %2d side=%@ %dx%d @%ddpi ink=%.3f%@ rot=%d ocr_lines=%d", i + 1, p.side == 0 ? "front" : "back ",
                   p.image.width, p.image.height, p.dpi, p.inkCoverage, p.isBlank ? " BLANK" : "", p.rotation, p.text.count) + "  [" + p.info + "]")
    }
    guard let out else { log("no -o given; not writing PDF"); return }
    guard !kept.isEmpty else { fail("no non-blank pages", 3) }
    let url = URL(fileURLWithPath: out)
    do { try PDFWriter.write(kept, to: url, title: url.deletingPathExtension().lastPathComponent) } catch { fail("PDF: \(error)") }
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    log(String(format: "wrote %@ pages=%d size=%.1f KB total=%.1fs", url.path, kept.count, Double(size) / 1024, Date().timeIntervalSince(t0)))
}

switch cmd {
case "list":
    SaneLibrary.initialize()
    for d in SaneLibrary.devices() { print("\(d.name)\t\(d.vendor) \(d.model)\t\(d.type)") }

case "status":
    do {
        let ses = try ScanSession.open()
        let st = ses.status()
        print("model=\(st.model) device=\(st.deviceName) total=\(st.totalCount ?? -1) roller=\(st.rollerCount ?? -1)")
        print("sources=\(ses.device.stringList("source")) modes=\(ses.device.stringList("mode")) dpi=\(ses.device.wordList("resolution"))")
        ses.close()
    } catch { fail("status: \(error.localizedDescription)", 2) }

case "probe":
    // Read-only: identifies the scanner, lists what it can do and every option the driver exposes, and matches a
    // model profile. With --scan it also feeds one sheet (or scans the flatbed once) and records frame sizes only.
    // The report never contains images or document text.
    struct ProbeFrame: Codable { var side: Int; var width: Int; var height: Int; var dpi: Int }
    struct ProbeReport: Codable {
        var folioVersion: String; var macOS: String; var arch: String
        var identity: ScannerIdentity; var capabilities: ScannerCapabilities
        var profile: String?; var saneOptions: [SaneDevice.OptionInfo]?; var testFrames: [ProbeFrame]?; var error: String?
    }
    let doScan = flag("--scan")
    do {
        let adapter = try ScannerAdapters.openDefault()
        let caps = adapter.capabilities()
        let id = adapter.identity
        var report = ProbeReport(
            folioVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            arch: { var u = utsname(); uname(&u); return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }(),
            identity: id, capabilities: caps,
            profile: ModelProfiles.match(vendor: id.vendor, model: id.model, usbID: id.usbID)?.id,
            saneOptions: (adapter as? ScanSession).map { ses in ses.queue.sync { ses.device.describeOptions() } })
        if doScan {
            var probeSettings = s; probeSettings.ocr = false
            var frames: [ProbeFrame] = []
            do {
                try adapter.scanBatch(probeSettings) { f in frames.append(ProbeFrame(side: f.side, width: f.image.width, height: f.image.height, dpi: f.dpi)) }
            } catch { report.error = error.localizedDescription }
            report.testFrames = frames
        }
        adapter.close()
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(report)
        if let out { try data.write(to: URL(fileURLWithPath: out)); log("wrote \(out)") }
        else { print(String(decoding: data, as: UTF8.self)) }
    } catch { fail("probe: \(error.localizedDescription)", 2) }

case "wait-button":
    do {
        let ses = try ScanSession.open()
        log("press the scanner's start button…")
        while !ses.startButtonPressed() { usleep(300_000) }
        print("pressed")
    } catch { fail(error.localizedDescription, 2) }

case "scan":
    let t0 = Date()
    var pages: [ScannedPage] = []
    var frames: [ScanFrame] = []
    do {
        let ses = try ScanSession.open()
        log("scanning: \(s.duplex ? "duplex" : "simplex") \(s.mode.rawValue) \(s.dpi)dpi \(s.paper.rawValue)")
        try ses.scanBatch(s) { f in
            frames.append(f)
            log(String(format: "  frame %d (%@) %dx%d  +%.1fs", frames.count, f.side == 0 ? "front" : "back", f.image.width, f.image.height, Date().timeIntervalSince(t0)))
        }
        ses.close()
    } catch {
        log("scan error after \(frames.count) frames: \(error.localizedDescription)")
        if frames.isEmpty { exit(2) }
    }
    let tScan = Date().timeIntervalSince(t0)
    if let pngDir {
        try? FileManager.default.createDirectory(atPath: pngDir, withIntermediateDirectories: true)
        for (i, f) in frames.enumerated() { savePNG(f.image, URL(fileURLWithPath: pngDir).appendingPathComponent(String(format: "raw-%03d.png", i + 1))) }
    }
    pages = frames.map { PageProcessor.process($0, settings: s) }
    log(String(format: "scan %.1fs, processing %.1fs", tScan, Date().timeIntervalSince(t0) - tScan))
    finish(pages, t0: t0)

case "process":
    let t0 = Date()
    let pages: [ScannedPage] = args.compactMap { path in
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { log("cannot read \(path)"); return nil }
        return PageProcessor.process(ScanFrame(image: img, side: 0, dpi: s.dpi), settings: s)
    }
    finish(pages, t0: t0)

case "serve":
    let port = UInt16(value("--port") ?? "8765") ?? 8765
    let dir = URL(fileURLWithPath: value("--out") ?? (NSHomeDirectory() + "/Documents/Scans"))
    var pw = ProcessInfo.processInfo.environment["DRSCAN_PASSWORD"] ?? ""
    if pw.isEmpty {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "drscan-lan", "-w"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        pw = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard pw.count >= 8 else {
        fail("Set a LAN password first (8+ chars): security add-generic-password -s drscan-lan -a scan -w   (or DRSCAN_PASSWORD)")
    }
    do { try ScanServer(port: port, outDir: dir, password: pw).run() } catch { fail("server: \(error)") }

case "calibrate":
    // drscan-cli calibrate front.png [back.png] --mode color|gray   (build a white-sheet profile from raw frames)
    func loadImg(_ p: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
    guard let f = args.first.flatMap(loadImg) else { fail("need a raw white-sheet frame") }
    let b = args.count > 1 ? loadImg(args[1]) : nil
    if let p = Calibration.calibrate(front: f, back: b, mode: s.mode) {
        for (i, side) in p.levels.enumerated() {
            print("side \(i): " + side.map { ch in String(format: "white avg %.0f min %.0f max %.0f", ch.reduce(0, +) / Float(ch.count), ch.min()!, ch.max()!) }.joined(separator: " | "))
        }
        print("saved \(s.mode.rawValue) profile")
    }

case "process-raw":
    var lastFront: [CGPoint]? = nil
    // like process, but applies the stored calibration first and keeps duplex sides (odd = front, even = back)
    let t0 = Date()
    let pages: [ScannedPage] = args.enumerated().compactMap { i, path in
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let f = Calibration.apply(ScanFrame(image: img, side: i % 2, dpi: s.dpi), mode: img.colorSpace?.model == .monochrome ? .gray : .color)
        let hint = (i % 2 == 1) ? lastFront.map(PageProcessor.mirroredForBack) : nil
        let pg = PageProcessor.process(f, settings: s, pairHint: hint)
        if i % 2 == 0 { lastFront = pg.cropQuad }
        return pg
    }
    finish(pages, t0: t0)

case "process-sane-like":
    // Rebuilds each PNG as a 24-bit RGB / 8-bit grey frame exactly like SaneDevice delivers, then runs the scan path.
    let t0 = Date()
    let pages: [ScannedPage] = args.enumerated().compactMap { i, path in
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let gray = img.colorSpace?.model == .monochrome
        let w = img.width, h = img.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rgb = Data(count: w * h * 3)
        rgb.withUnsafeMutableBytes { (d: UnsafeMutableRawBufferPointer) in
            for k in 0..<(w * h) { d[k * 3] = rgba[k * 4]; d[k * 3 + 1] = rgba[k * 4 + 1]; d[k * 3 + 2] = rgba[k * 4 + 2] }
        }
        guard !gray, let frameImg = try? SaneDevice.cgImagePublic(rgb, width: w, height: h, bpl: w * 3, components: 3) else { return nil }
        let f = Calibration.apply(ScanFrame(image: frameImg, side: i % 2, dpi: s.dpi), mode: .color)
        return PageProcessor.process(f, settings: s)
    }
    finish(pages, t0: t0)

case "showthrough":
    // drscan-cli showthrough front.png back.png  (developer diagnostics)
    func load(_ p: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
    if let t = ProcessInfo.processInfo.environment["ST_T"].flatMap(Double.init) { ShowThrough.backThreshold = t }
    if let a = ProcessInfo.processInfo.environment["ST_AXIS"].flatMap(Int.init) { ShowThrough.mirrorAxis = a }
    guard args.count == 2, let f0 = load(args[0]), let b0 = load(args[1]) else { fail("need front and back images") }
    let f = PageProcessor.cropToDocument(f0) ?? f0, b = PageProcessor.cropToDocument(b0) ?? b0
    if let r = ShowThrough.analyze(front: f, back: b) {
        print(String(format: "backMarks=%.4f unexplained=%.4f showThroughOnly=%@", r.backMarks, r.unexplained, r.isShowThroughOnly ? "YES" : "no"))
    }

case "import":
    // Imports PDFs/images like the app's File → Import (DETECT_EDGES=0 to keep photos whole).
    let t0 = Date()
    let detect = ProcessInfo.processInfo.environment["DETECT_EDGES"] != "0"
    var pages: [ScannedPage] = []
    for path in args {
        let srcs = Importer.load(URL(fileURLWithPath: path))
        log("\((path as NSString).lastPathComponent): \(srcs.count) page(s)")
        for src in srcs {
            let p = PageProcessor.processImported(src, settings: s, detectEdges: detect)
            log(String(format: "   in %dx%d @%d (pdf=%@) -> out %dx%d rot=%d crop=%@ blank=%@", src.image.width, src.image.height, src.dpi,
                       src.fromPDF ? "y" : "n", p.image.width, p.image.height, p.rotation, p.cropQuad == nil ? "none" : "auto", p.isBlank ? "y" : "n"))
            pages.append(p)
        }
    }
    finish(pages, t0: t0)

case "import-profile":
    // Times each stage of importing one photo.
    func t(_ label: String, _ f: () -> Void) { let t0 = Date(); f(); log(String(format: "  %-28@ %6.0f ms", label as NSString, Date().timeIntervalSince(t0) * 1000)) }
    for path in args {
        log((path as NSString).lastPathComponent)
        var srcs: [Importer.Source] = []
        t("decode + EXIF + flatten") { srcs = Importer.load(URL(fileURLWithPath: path)) }
        guard let src = srcs.first else { continue }
        log("  size \(src.image.width)x\(src.image.height)")
        t("thumbnail (ImageIO 400px)") { _ = PageProcessor.downscale(src.image, maxSide: 400, gray: false) }
        var q: FlatbedQuad?
        t("edge detection (full res)") { q = FlatbedDetect.detectBest(src.image) }
        var small: CGImage?
        t("downscale to 1000px") { small = PageProcessor.downscale(src.image, maxSide: 1000, gray: false) }
        t("edge detection (1000px)") { _ = FlatbedDetect.detectBest(small!) }
        var cut = src.image
        t("perspective correct") { if let q, let c = FlatbedDetect.perspectiveCorrect(src.image, q) { cut = c } }
        t("enhance (natural)") { _ = Enhance.document(cut, .natural) }
        t("enhance (clean)") { _ = Enhance.document(cut, .clean) }
        t("OCR Vision accurate (full)") { _ = PageProcessor.recognize(cut, fast: false) }
        log("    vision error: \(PageProcessor.visionError ?? "none")")
        t("jpeg original 0.9") { _ = PageProcessor.jpegData(src.image, quality: 0.9) }
        var ps = s; ps.docEnhance = .natural
        t("TOTAL processImported") { _ = PageProcessor.processImported(src, settings: ps, detectEdges: true) }
    }

case "details":
    // Reads document details (Apple Intelligence + rules) from images, as the app does for {supplier}/{docdate}.
    print("model: " + (DocAnalyzer.unavailableReason ?? "available"))
    let sem = DispatchSemaphore(value: 0)
    Task {
        for path in args {
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { log("cannot read \(path)"); continue }
            let t = Date()
            // DETAILS_PROCESS=1: run the full page pipeline first (as the app's import does) and use its text.
            let lines: [TextLine]
            if ProcessInfo.processInfo.environment["DETAILS_PROCESS"] != nil {
                var ps = s; ps.ocr = true
                let pg = PageProcessor.process(ScanFrame(image: img, side: 0, dpi: s.dpi), settings: ps)
                lines = pg.text
                if ProcessInfo.processInfo.environment["DETAILS_DUMP"] != nil { print(lines.map(\.text).joined(separator: " ⏎ ")) }
            } else { lines = PageProcessor.readText(img, languages: s.ocrLanguages) }
            let d = await DocAnalyzer.analyze(lines: lines)
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
            print("\((path as NSString).lastPathComponent) [\(String(format: "%.1fs", Date().timeIntervalSince(t)))] type=\(d.docType) | supplier=\(d.supplier) | rnc=\(d.taxID) | date=\(d.date.map(f.string) ?? "") | number=\(d.number) | total=\(d.total) | customer=\(d.customer) | model=\(d.usedModel)")
        }
        sem.signal()
    }
    sem.wait()

// ── Flatbed / network scanners (branch `flatbed`): implementation lives in FlatbedCommands.swift ──
case "net-list", "net-scan", "detect-corners":
    runFlatbedCommand(cmd, args: args, settings: s, modeGiven: CommandLine.arguments.contains("--mode"), out: out)
// ── end flatbed ──

default:
    fail("unknown command \(cmd)")
}
