import AppKit
import Foundation
import ImageIO
import ScanCore
import SwiftUI

struct PageItem: Identifiable {
    let id = UUID()
    var page: ScannedPage
    var thumb: NSImage
    var included: Bool
    /// Imported page still being processed in the background (edges, effect, text); shown with a spinner.
    var processing = false
}

enum ScannerState: Equatable { case searching, ready, scanning, saving }

/// What the model needs from outside itself. The app uses `.live`; tests give it a scanner of their own, a private
/// preferences store and short delays, so the model can be exercised without hardware, the network or the user's settings.
struct ModelEnvironment {
    /// Opens the USB scanner (throws while none is connected).
    var openScanner: @Sendable () throws -> any ScannerAdapter = { try ScannerAdapters.openDefault() }
    var defaults: UserDefaults = .standard
    /// Seconds between attempts to find the USB scanner.
    var retryInterval: TimeInterval = 3
    /// Look for network scanners (ImageCaptureCore) at start.
    var browsesNetwork = true
    /// Load the text recognition model in the background at start.
    var warmsUpOCR = true
    static var live: ModelEnvironment { ModelEnvironment() }
}

@MainActor
final class ScannerModel: ObservableObject {
    // Device
    @Published var state: ScannerState = .searching { didSet { if state != oldValue { scheduleDetails(); scheduleAutoRead() } } }
    @Published var status: ScannerStatus?
    @Published var message = String(localized: "Looking for the scanner…")
    @Published var errorMessage: String?

    // Batch
    @Published var pages: [PageItem] = [] { didSet { scheduleDetails(); scheduleAutoRead() } }
    // Document details (Apple Intelligence) for the name builder
    @Published var detailsBusy = false
    var detailsAttempted = Set<UUID>()
    @Published var focusID: PageItem.ID?
    @Published var quickLookID: PageItem.ID?
    @Published var lastSaved: [URL] = []

    // Working settings (top half + bottom half) and per-batch fields
    @Published var scan: ScanSettings { didSet { persistWorking() } }
    @Published var output: OutputSettings { didSet { persistWorking(); scheduleDetails() } }
    @Published var title: String { didSet { env.defaults.set(title, forKey: "title") } }
    @Published var location: String { didSet { env.defaults.set(location, forKey: "location") } }
    @Published var usePhotoDate = false
    /// Date for the file name of the current document (see DocumentDate.swift); not part of the preset.
    @Published var documentDateMode: DocumentDateMode = .today
    @Published var customDocumentDate = Date()
    @Published var dateRead: DateReadState = .idle
    /// The first document already read automatically (Date = From document), so it isn't read again.
    var autoReadLead: PageItem.ID?
    @Published var photoDate = Date()

    // Presets
    @Published var presets: [Preset] { didSet { PresetStore.save(presets) } }
    @Published var selectedPresetID: UUID? { didSet { env.defaults.set(selectedPresetID?.uuidString, forKey: "selectedPreset") } }

    // UI prefs
    @Published var thumbSize: Double { didSet { env.defaults.set(thumbSize, forKey: "thumbSize") } }
    /// App-wide zoom (⌘+ / ⌘− / ⌘0) for readability; scales text and controls.
    @Published var zoom: CGFloat { didSet { env.defaults.set(Double(zoom), forKey: "zoom") } }
    @Published var startButtonEnabled: Bool { didSet { env.defaults.set(startButtonEnabled, forKey: "startButton") } }

    // Scan sources: the USB scanner (SANE) and network/ImageCaptureCore scanners (flatbeds such as the Epson L3250).
    @Published var networkScanners: [NetworkScanner.Info] = []
    @Published var sourceID: String { didSet { env.defaults.set(sourceID, forKey: "sourceID") } }   // "usb" or an ICC id
    @Published var cornerEdit: CornerEditRequest?
    @Published var discovering = false
    @Published var discarded: DiscardedBatch?
    nonisolated(unsafe) var lastFrontQuad: [CGPoint]?
    /// Set by Stop: pages still being processed finish quickly (text recognition stops between strips).
    nonisolated(unsafe) var cancelProcessing = false
    var tiltWork: DispatchWorkItem?   // only touched on processQueue
    var netScanner: NetworkScanner?
    var flatbedOriginals: [PageItem.ID: FlatbedOriginal] = [:]

    private var session: (any ScannerAdapter)?
    private var pollTimer: Timer?
    let processQueue = DispatchQueue(label: "drscan.process", qos: .userInitiated)

    let env: ModelEnvironment

    init(environment: ModelEnvironment = .live) {
        env = environment
        let d = environment.defaults
        let loaded = PresetStore.load()
        presets = loaded
        let sel = d.string(forKey: "selectedPreset").flatMap(UUID.init(uuidString:))
        let preset = loaded.first { $0.id == sel } ?? loaded.first
        selectedPresetID = preset?.id
        scan = d.data(forKey: "scanSettings").flatMap { try? JSONDecoder().decode(ScanSettings.self, from: $0) } ?? preset?.scan ?? ScanSettings()
        output = d.data(forKey: "outputSettings").flatMap { try? JSONDecoder().decode(OutputSettings.self, from: $0) } ?? preset?.output ?? OutputSettings()
        title = d.string(forKey: "title") ?? preset?.title ?? ""
        location = d.string(forKey: "location") ?? ""
        thumbSize = d.object(forKey: "thumbSize") as? Double ?? 200
        zoom = CGFloat(d.object(forKey: "zoom") as? Double ?? 1)
        sourceID = d.string(forKey: "sourceID") ?? "usb"
        startButtonEnabled = d.object(forKey: "startButton") as? Bool ?? true
        if !FileManager.default.fileExists(atPath: PresetStore.url.path) { PresetStore.save(loaded) }
        // Warm Vision up on the processing queue itself, so the first page never races the model load.
        if environment.warmsUpOCR { processQueue.async { PageProcessor.warmUp() } }
        if environment.browsesNetwork { Self.removeTemporaryLeftovers() }   // the real app only, not the tests
        LocalExtensions.register(self)
        connect()
        if environment.browsesNetwork { refreshNetworkScanners() }
    }

    /// The USB scanner is open.
    var hasScanner: Bool { session != nil }

    /// Pasted files and flatbed scans from earlier runs live in the temporary folder and can hold sensitive pages:
    /// they are removed when the app starts (this run has not created any yet).
    static func removeTemporaryLeftovers() {
        let fm = FileManager.default, tmp = fm.temporaryDirectory
        try? fm.removeItem(at: tmp.appendingPathComponent("FolioPaste", isDirectory: true))
        for u in (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent.hasPrefix("folio-flatbed-") {
            try? fm.removeItem(at: u)
        }
    }

    private func persistWorking() {
        let e = JSONEncoder()
        if let a = try? e.encode(scan) { env.defaults.set(a, forKey: "scanSettings") }
        if let b = try? e.encode(output) { env.defaults.set(b, forKey: "outputSettings") }
    }

    // MARK: Presets

    var selectedPreset: Preset? { presets.first { $0.id == selectedPresetID } }
    var isModified: Bool { selectedPreset.map { !$0.sameSettings(scan: scan, output: output) } ?? false }

    /// Switching to another preset throws away unsaved changes to the current one: ask first.
    func applyAsking(_ p: Preset) {
        if isModified, p.id != selectedPresetID, let cur = selectedPreset {
            guard Confirm.ask(String(localized: "Switch preset without saving?"),
                              String(localized: "“\(cur.name)” has unsaved changes. If you switch now they are lost."),
                              confirm: String(localized: "Switch")) else { return }
        }
        apply(p)
    }

    func apply(_ p: Preset) {
        selectedPresetID = p.id
        scan = p.scan
        output = p.output
        title = p.title
        location = p.location
        usePhotoDate = false
        message = String(localized: "Preset “\(p.name)” ready.")
    }

    func applyAndScan(_ p: Preset) {
        apply(p)
        scanNow()
    }

    func saveToSelectedPreset() {
        guard let i = presets.firstIndex(where: { $0.id == selectedPresetID }) else { return }
        presets[i].scan = scan; presets[i].output = output; presets[i].title = title; presets[i].location = location
        message = String(localized: "Saved changes to “\(presets[i].name)”.")
    }

    /// The destination belongs to the preset: changing it updates the working settings AND the selected preset right
    /// away (no separate "save" step), so switching presets always switches the destination too.
    func setDestination(_ path: String) {
        output.folder = path
        if let i = presets.firstIndex(where: { $0.id == selectedPresetID }) { presets[i].output.folder = path }
    }

    var destinationCheck: DestinationCheck { DestinationCheck.check(output.folder) }

    var destinationWarning: String? {
        switch destinationCheck {
        case .ok: nil
        case .missing: String(localized: "The destination folder doesn't exist (a disconnected drive?). Choose another with Change.")
        case .notAFolder: String(localized: "The destination is not a folder. Choose another with Change.")
        case .notWritable: String(localized: "Scanexus can't write to the destination folder. Choose another with Change.")
        }
    }

    func saveAsNewPreset(name: String, symbol: String? = nil) {
        var p = Preset(name: name.isEmpty ? String(localized: "New preset") : name, symbol: symbol ?? (scan.kind == .photo ? "photo.on.rectangle" : "doc.text"),
                       scan: scan, output: output)
        p.title = title; p.location = location
        presets.append(p)
        selectedPresetID = p.id
        message = String(localized: "Created preset “\(p.name)”.")
    }

    func revertToPreset() { if let p = selectedPreset { apply(p) } }

    func rename(_ id: UUID, to name: String) {
        guard let i = presets.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        presets[i].name = name
    }

    func setSymbol(_ id: UUID, _ symbol: String) {
        guard let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].symbol = symbol
    }

    func duplicate(_ id: UUID) {
        guard let p = presets.first(where: { $0.id == id }) else { return }
        var c = Preset(name: String(localized: "\(p.name) copy"), symbol: p.symbol, scan: p.scan, output: p.output)
        c.title = p.title; c.location = p.location
        presets.insert(c, at: (presets.firstIndex(where: { $0.id == id }) ?? presets.count - 1) + 1)
    }

    func removePresetAsking(_ id: UUID) {
        guard let p = presets.first(where: { $0.id == id }) else { return }
        guard Confirm.ask(String(localized: "Delete this preset?"), String(localized: "“\(p.name)” will be deleted. This cannot be undone."),
                          confirm: String(localized: "Delete")) else { return }
        removePreset(id)
    }

    func removePreset(_ id: UUID) {
        presets.removeAll { $0.id == id }
        if selectedPresetID == id { selectedPresetID = presets.first?.id }
        if presets.isEmpty { presets = Preset.starters; selectedPresetID = presets.first?.id }
    }

    func movePresets(from: IndexSet, to: Int) { presets.move(fromOffsets: from, toOffset: to) }

    // MARK: Naming

    static var todayKey: String { Naming.date(Date(), "yyyy-MM-dd") }

    var namingContext: NamingContext {
        var c = NamingContext(date: namingDate, title: title, location: location,
                              source: output.source, preset: selectedPreset?.name ?? "")
        c.scanDate = Date()
        c.docDateFallback = c.scanDate   // a document with no readable date gets the scan day; the others keep their own
        // {date}, {year}, {month}, {day} (and the Subfolder) follow the Date choice; each file uses its own document date.
        c.dateFollowsDocument = documentDateMode == .document && !(scan.kind == .photo && usePhotoDate)
        // {docdate} follows the same choice: a date chosen by hand replaces the one read from the page.
        if documentDateMode == .custom { c.docDateOverride = customDocumentDate }
        return c
    }

    var firstSequence: Int {
        selectedPreset?.firstSequence(scope: output.naming.sequenceScope, today: Self.todayKey) ?? 1
    }

    var includedPages: [ScannedPage] { pages.filter(\.included).map(\.page) }

    /// What the grid shows (this session). Starts from the Settings default; changing it here doesn't change the default.
    @Published var blankFilter: BlankFilter = BlankFilter.savedDefault
    /// Indices of the pages the grid shows, in batch order (numbers stay the original scan positions).
    var visibleIndices: [Int] {
        blankFilter.visibleIndices(isBlank: pages.map(\.page.isBlank), included: pages.map(\.included))
    }
    var visiblePages: [PageItem] { visibleIndices.map { pages[$0] } }
    /// Blank, unselected pages not shown with the current filter (kept in the batch, not saved).
    var hiddenBlankCount: Int { pages.count - visibleIndices.count }

    /// File names the next save will produce.
    var previewNames: [String] {
        var ctx = namingContext
        ctx.placeholders = includedPages.isEmpty   // nothing scanned yet: show ‹…› where the page will fill in a detail
        return OutputWriter.previewNames(groups: OutputWriter.groups(includedPages, format: output.format), output: output,
                                  context: ctx, firstSequence: firstSequence)
    }

    /// The subfolder structure as the next save would write it (‹…› marks what a page will fill in).
    var subfolderPreview: String {
        var c = namingContext.forFile(OutputWriter.groups(includedPages, format: output.format).first ?? [])
        c.placeholders = includedPages.isEmpty
        return NamingTemplate.renderPath(output.subfolder, c)
    }

    var destinationPath: String {
        var c = namingContext.forFile(OutputWriter.groups(includedPages, format: output.format).first ?? [])
        c.placeholders = includedPages.isEmpty
        return OutputWriter.destination(output, c).path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    // MARK: Connection

    /// Looks for the USB scanner, and keeps looking every few seconds until it is open.
    ///
    /// The search belongs to `session == nil`, not to the state: a save or a flatbed scan that is running when a
    /// retry comes round must not end it (the app used to stop looking until relaunched). It is also quiet: the
    /// scanner row shows "Searching…", and the status line is written only for the first attempt, and only while
    /// the USB scanner is the selected source, so it never replaces "Saved…" or the flatbed's messages.
    func connect() {
        guard session == nil, !connecting else { return }
        connecting = true
        if state == .ready { state = .searching }
        let first = !searchAnnounced
        if first && !isNetworkSource { message = String(localized: "Looking for the scanner…") }
        let open = env.openScanner, retry = env.retryInterval
        Task.detached(priority: .userInitiated) {
            let opened = Result { try open() }
            let st = (try? opened.get())?.status()
            await MainActor.run {
                self.connecting = false
                switch opened {
                case .success(let s):
                    self.session = s; self.status = st; self.searchAnnounced = false
                    // A save or a flatbed scan in progress keeps its state; it finds the scanner ready when it ends.
                    if self.state == .searching { self.state = .ready }
                    if !self.isNetworkSource && self.state == .ready { self.message = String(localized: "Ready. Load the pages top edge up.") }
                    self.startPolling()
                case .failure:
                    if first && !self.isNetworkSource {
                        self.message = String(localized: "Scanner not found. Check that it is plugged in, switched on, and its feed tray is open. Retrying…")
                    }
                    self.searchAnnounced = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + retry) { [weak self] in self?.connect() }
                }
            }
        }
    }

    /// An attempt to open the scanner is running (one at a time).
    private var connecting = false
    /// The status line already said the scanner is being looked for or was not found; retries stay silent.
    private var searchAnnounced = false

    /// The state when nothing is scanning or saving.
    var idleState: ScannerState { session == nil ? .searching : .ready }

    /// Closes the USB scanner and opens it again (SANE restarts), e.g. after a driver setting changed.
    func reconnectScanner(message: String) {
        guard !isNetworkSource, state != .scanning else { return }
        pollTimer?.invalidate()
        let old = session; session = nil; status = nil
        state = .searching
        self.message = message
        searchAnnounced = true
        // Closing the device and restarting SANE can block on USB; never do it on the main thread.
        Task.detached(priority: .userInitiated) {
            old?.close()
            SaneLibrary.exit()
            await MainActor.run { self.connect() }
        }
    }

    private func dropConnection(_ reason: String) {
        pollTimer?.invalidate()
        let old = session; session = nil; status = nil
        if state == .ready { state = .searching }
        errorMessage = reason
        searchAnnounced = true
        // Closing a scanner that stopped answering can block on USB: off the main thread.
        Task.detached(priority: .utility) {
            old?.close()
            await MainActor.run { self.connect() }
        }
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    private var polling = false
    private func poll() {
        guard state == .ready, let s = session, !polling else { return }
        polling = true
        Task.detached {
            let result = Result { try s.pollStartButton() }
            await MainActor.run {
                self.polling = false
                switch result {
                case .success(let pressed):
                    if pressed && self.startButtonEnabled && self.state == .ready { self.scanNow() }
                case .failure:
                    self.dropConnection(String(localized: "The scanner stopped responding (unplugged or switched off). Reconnecting…"))
                }
            }
        }
    }

    // MARK: Scanning

    func scanNow() {
        if isNetworkSource { flatbedScan(); return }
        guard state == .ready, let s = session else { return }
        state = .scanning
        errorMessage = destinationWarning   // warn before scanning; the pages are kept, Save needs a valid folder
        message = String(localized: "Scanning…")
        cancelProcessing = false
        let settings = scan
        let startCount = pages.count
        let sheetBase = (pages.map(\.page.sheet).max() ?? -1) + 1
        let t0 = Date()
        Task.detached(priority: .userInitiated) {
            var frames = 0
            var lastFrameInches = 0.0
            do {
                let rawDir = ProcessInfo.processInfo.environment["DRSCAN_RAW_DIR"]
                s.onRawFrame = rawDir.map { dir in { raw, i in Self.dumpRaw(raw.image, dir: dir, index: startCount + i) } }
                frames = try s.scanBatch(settings) { frame in
                    let index = frames; frames += 1
                    lastFrameInches = Double(frame.image.height) / Double(max(frame.dpi, 1))
                    let sheet = sheetBase + (settings.duplex ? index / 2 : index)
                    let tall = PageProcessor.isTall(frame.image)
                    if tall {
                        let inches = Int(lastFrameInches.rounded())
                        DispatchQueue.main.async { self.message = String(localized: "Page \(index + 1) is \(inches) in long: cropping and reading its text. This takes a little longer.") }
                    }
                    self.enqueue(frame, index: index, sheet: sheet, tall: tall, settings: settings, number: startCount + index + 1, logDir: rawDir)
                }
                await MainActor.run { self.message = String(localized: "Finishing pages…") }
            } catch let e as SaneError {
                let err = e
                // A jam right after a page that filled the scanner's whole window = a page longer than the scanner can read.
                let limit = DriverHooks.feederPageLimitInches()
                let longPage = err.isJam && frames > 0 && lastFrameInches >= limit - 0.2
                await MainActor.run {
                    if longPage {
                        self.errorMessage = AppExtensions.overlengthMessage?(limit) ?? String(localized: "This page is longer than 14.1 in (36 cm), the most the DR-C225 can read in one pass. The part that fit was kept. Open the scanner's front unit and pull the rest out.")
                    } else if err.status.rawValue != 2 { self.errorMessage = err.localizedDescription }
                    if err.needsReconnect { self.dropConnection(err.localizedDescription) }
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run { self.errorMessage = msg }
            }
            let total = frames
            self.processQueue.async {
                DispatchQueue.main.async {
                    if self.state == .scanning { self.state = self.idleState }
                    // Stop only applies to the batch that was stopped: later imports and scans read their text in full.
                    self.cancelProcessing = false
                    self.applyOrientationConsensus(from: startCount)
                    let new = self.pages.suffix(from: min(startCount, self.pages.count))
                    let blanks = new.filter { $0.page.isBlank }.count
                    if new.contains(where: { $0.page.info.contains("used Tesseract") }) {
                        self.message += " " + String(localized: "(Apple text recognition is failing on this Mac; used Tesseract instead.)")
                    }
                    if new.contains(where: { $0.page.info.contains("OCR unavailable") }) {
                        self.errorMessage = String(localized: "Apple's text recognition (Vision) isn't working on this Mac right now, so these pages were not auto-rotated and won't be searchable. Restarting the Mac usually fixes it. Rotate pages by hand (right-click → Rotate) or rescan after restarting.")
                    }
                    if total > 0 {
                        let sides = String(localized: "Scanned \(total) sides"), secs = Int(Date().timeIntervalSince(t0).rounded())
                        var m = String(localized: "\(sides) in \(secs) s") + " · " + String(localized: "\(new.count - blanks) selected")
                        if blanks > 0 { m += ", " + String(localized: "\(blanks) blank unselected") }
                        self.message = m + ". " + String(localized: "Click a page to include or exclude it, Space for a big view.")
                    } else {
                        // Nothing was scanned (the banner says why): the status line must not stay on "Scanning…".
                        self.message = self.session == nil ? String(localized: "Searching…") : String(localized: "Ready.")
                    }
                }
            }
        }
    }

    /// Raw frames that may wait for processing at the same time.
    nonisolated static let frameSlots = DispatchSemaphore(value: 4)

    /// Hands one frame of a feeder scan to the processing queue. Called on the scanner's thread: it waits while
    /// `frameSlots` frames are already queued, so the scanner pauses between sheets instead of the whole batch piling
    /// up in memory (the scanner delivers pages faster than they are processed).
    nonisolated func enqueue(_ frame: ScanFrame, index: Int, sheet: Int, tall: Bool, settings: ScanSettings, number: Int, logDir: String?) {
        Self.frameSlots.wait()
        processQueue.async {
            defer { Self.frameSlots.signal() }
            let tp = Date()
            let hint = frame.side == 1 ? self.lastFrontQuad.map(PageProcessor.mirroredForBack) : nil
            // Progress and Stop belong to this page: pages imported at the same time have their own.
            var control = OCRControl(isCancelled: { [weak self] in self?.cancelProcessing ?? false })
            if tall {
                control.progress = { [weak self] done, total in
                    DispatchQueue.main.async { self?.message = String(localized: "Reading the text of page \(index + 1): part \(done) of \(total)…") }
                }
            }
            var page = PageProcessor.process(frame, settings: settings, pairHint: hint, control: control)
            if frame.side == 0 { self.lastFrontQuad = page.cropQuad }
            page.sheet = sheet
            if let logDir {
                Self.devLog(logDir, "frame \(number) side=\(frame.side) kind=\(settings.kind) ocr=\(settings.ocr) rotate=\(settings.autoRotate) -> rot=\(page.rotation) lines=\(page.text.count) \(page.info) \(String(format: "%.1fs", Date().timeIntervalSince(tp)))")
            }
            let thumb = Self.thumbnail(page.image)
            let done = page
            DispatchQueue.main.async { self.add(done, thumb: thumb) }
        }
    }

    func add(_ page: ScannedPage, thumb: NSImage) {
        let include = !(page.isBlank && scan.skipBlankPages)
        pages.append(PageItem(page: page, thumb: thumb, included: include))
        message = String(localized: "Scanning… \(pages.count) sides")
    }

    func stop() {
        message = String(localized: "Stopping…")
        if flatbedScanning {
            flatbedCancelled = true
            netScanner?.cancelScan()
            return
        }
        session?.cancel()
        cancelProcessing = true   // pages being processed are kept, without the rest of their text
    }

    /// A flatbed scan is running, and whether Stop was pressed during it.
    var flatbedScanning = false
    var flatbedCancelled = false

    /// When Vision is down and Tesseract was unsure about some pages, give those pages the rotation the confident
    /// pages of the same batch agree on (this scanner returns a whole batch in the same orientation).
    func applyOrientationConsensus(from start: Int) {
        guard start < pages.count else { return }
        let batch = pages[start...]
        let confident = batch.filter { $0.page.info.contains("used Tesseract") && !$0.page.info.contains("orientation unsure") && !$0.page.isBlank }
            .map(\.page.rotation)
        guard confident.count >= 2 else { return }
        let counts = Dictionary(grouping: confident, by: { $0 }).mapValues(\.count)
        guard let (deg, n) = counts.max(by: { $0.value < $1.value }), deg != 0, Double(n) / Double(confident.count) >= 0.75 else { return }
        for i in start..<pages.count where pages[i].page.info.contains("orientation unsure") {
            rotate(pages[i].id, by: deg)
            pages[i].page.info = pages[i].page.info.replacingOccurrences(of: "orientation unsure", with: "orientation from batch (\(deg)°)")
        }
    }

    // MARK: Calibration

    @Published var calibrationVersion = 0   // bumps the UI after a calibration

    func calibrationStatus(_ mode: ColorMode) -> String {
        guard let p = Calibration.profile(for: mode) else { return String(localized: "Not calibrated") }
        let when = p.date.formatted(date: .abbreviated, time: .omitted)
        return String(localized: "Calibrated \(when)")
    }

    /// Scans one blank white sheet (duplex, 300 dpi, raw) and stores the shading profile for `mode`.
    func calibrate(_ mode: ColorMode) {
        guard state == .ready, let s = session else { return }
        state = .scanning; errorMessage = nil
        message = String(localized: "Calibrating \(mode.label)… keep the white sheet in the feeder")
        var cs = ScanSettings(); cs.mode = mode == .lineart ? .gray : mode; cs.dpi = 300; cs.duplex = true; cs.paper = .letter
        Task.detached(priority: .userInitiated) {
            var frames: [ScanFrame] = []
            var err: String?
            do { try s.scanBatch(cs, applyCalibration: false) { frames.append($0) } } catch { err = error.localizedDescription }
            let front = frames.first { $0.side == 0 }, back = frames.first { $0.side == 1 }
            var result: String
            if let front {
                let ink = PageProcessor.inkCoverage(front.image)
                if ink > 0.003 {
                    let inkText = String(format: "%.3f", ink)
                    result = String(localized: "That sheet isn't blank (ink \(inkText)). Use a clean, blank white Letter sheet.")
                    err = result
                } else {
                    Calibration.calibrate(front: front.image, back: back?.image, mode: cs.mode)
                    result = back != nil ? String(localized: "\(cs.mode.label) calibrated from the white sheet (front and back sensors).")
                        : String(localized: "\(cs.mode.label) calibrated from the white sheet (front sensor).")
                }
            } else {
                result = err ?? String(localized: "No sheet was scanned.")
                err = result
            }
            let final = result, e = err
            await MainActor.run {
                self.state = self.idleState
                self.message = final
                self.errorMessage = e
                self.calibrationVersion += 1
            }
        }
    }

    /// Adds existing image files to the batch, processed with the current settings (like scanned frames).
    /// Imports PDFs and images as if they had been scanned (drag and drop, File → Import, paste). Each PDF page and
    /// image appears at once as a page with a quick preview; edges, the effect and text recognition then run in the
    /// background (a few pages at a time) and replace the preview when done.
    func importImages(_ urls: [URL]) {
        let files = urls.filter(Importer.canImport)
        guard !files.isEmpty else {
            if !urls.isEmpty { errorMessage = String(localized: "\(Brand.name) can import PDFs and images (JPEG, PNG, HEIC, TIFF, WEBP…).") }
            return
        }
        let skipped = urls.filter { !Importer.canImport($0) }
        if !skipped.isEmpty {
            errorMessage = String(localized: "Not imported (not a PDF or image): \(skipped.map(\.lastPathComponent).joined(separator: ", "))")
        }
        if state != .scanning { cancelProcessing = false }
        let settings = scan
        let detect = importDetectEdges
        message = String(localized: "Importing \(files.count) files…")
        // Pages are decoded one at a time, and only a few wait for processing at once: a 200-page PDF used to be
        // rendered whole (several gigabytes of bitmaps) before the first page appeared.
        Self.importLoader.async {
            for url in files {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let reader = Importer.Reader(url) else {
                    DispatchQueue.main.async { self.errorMessage = String(localized: "Could not read \(url.lastPathComponent).") }
                    continue
                }
                for index in 0..<reader.count {
                    Self.importSlots.wait()
                    guard let src = reader.page(index) else { Self.importSlots.signal(); continue }
                    // Instant preview: the decoded image as-is, with a small thumbnail.
                    var preview = ScannedPage(image: src.image, dpi: src.dpi, side: 0)
                    preview.kind = settings.kind
                    preview.info = String(localized: "Imported")
                    let thumb = Self.thumbnail(PageProcessor.downscale(src.image, maxSide: 640, gray: false) ?? src.image)
                    let itemID: PageItem.ID = DispatchQueue.main.sync {
                        MainActor.assumeIsolated {
                            preview.sheet = (self.pages.map(\.page.sheet).max() ?? -1) + 1
                            var item = PageItem(page: preview, thumb: thumb, included: true)
                            item.processing = true
                            self.pages.append(item)
                            self.message = String(localized: "Imported \(self.pages.filter(\.processing).count) pages, finishing them in the background…")
                            return item.id
                        }
                    }
                    Self.importQueue.addOperation {
                        defer { Self.importSlots.signal() }
                        let control = OCRControl(isCancelled: { [weak self] in self?.cancelProcessing ?? false })
                        var page = PageProcessor.processImported(src, settings: settings, detectEdges: detect, control: control)
                        let t = Self.thumbnail(PageProcessor.downscale(page.image, maxSide: 640, gray: false) ?? page.image)
                        DispatchQueue.main.async {
                            guard let i = self.pages.firstIndex(where: { $0.id == itemID }) else {
                                // The batch was discarded while this page was being finished: finish it in the undo copy,
                                // so Undo brings back a finished page and not one that spins forever.
                                if let k = self.discarded?.pages.firstIndex(where: { $0.id == itemID }) {
                                    self.discarded?.pages[k].page = page
                                    self.discarded?.pages[k].thumb = t
                                    self.discarded?.pages[k].processing = false
                                    if page.isBlank { self.discarded?.pages[k].included = false }
                                }
                                return
                            }
                            page.sheet = self.pages[i].page.sheet
                            self.pages[i].page = page
                            self.pages[i].thumb = t
                            self.pages[i].processing = false
                            if page.isBlank { self.pages[i].included = false }
                            let left = self.pages.filter(\.processing).count
                            self.message = left > 0 ? String(localized: "Finishing imported pages… \(left) left")
                                                    : String(localized: "Imported pages ready. Check them, then Save.")
                        }
                    }
                }
            }
        }
    }

    /// Decodes imported files, one page at a time.
    nonisolated static let importLoader = DispatchQueue(label: "scanexus.import.load", qos: .userInitiated)
    /// Imported pages that may be decoded and waiting for processing at the same time.
    nonisolated static let importSlots = DispatchSemaphore(value: 4)

    /// Background processing for imported pages: a few at a time so the Mac stays responsive.
    nonisolated static let importQueue: OperationQueue = {
        let q = OperationQueue(); q.maxConcurrentOperationCount = 3; q.qualityOfService = .userInitiated; return q
    }()

    var anyProcessing: Bool { pages.contains(where: \.processing) }

    /// ⌘V: pages from the clipboard: files copied in Finder, PDF data (e.g. from Preview) or images (screenshots,
    /// copied photos). They follow the same path as imported files.
    func pasteFromClipboard() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            importImages(urls); return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FolioPaste", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Naming.date(Date(), "yyyy-MM-dd HHmmss")
        if let pdf = pb.data(forType: .pdf) {
            let url = dir.appendingPathComponent("Pasted \(stamp).pdf")
            if (try? pdf.write(to: url)) != nil { importImages([url]); return }
        }
        if let objs = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage], !objs.isEmpty {
            var urls: [URL] = []
            for (k, img) in objs.enumerated() {
                guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { continue }
                let url = dir.appendingPathComponent("Pasted \(stamp)-\(k + 1).png")
                if (try? png.write(to: url)) != nil { urls.append(url) }
            }
            if !urls.isEmpty { importImages(urls); return }
        }
        errorMessage = String(localized: "Nothing to paste. Copy a PDF, a photo, a screenshot or files in Finder first.")
    }

    var importDetectEdges: Bool {
        get { env.defaults.object(forKey: "importDetectEdges") as? Bool ?? true }
        set { objectWillChange.send(); env.defaults.set(newValue, forKey: "importDetectEdges") }
    }

    nonisolated static func devLog(_ dir: String, _ line: String) {
        let url = URL(fileURLWithPath: dir).appendingPathComponent("process-log.txt")
        let data = (Date().formatted(date: .omitted, time: .standard) + " " + line + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }

    /// Developer replay: processes raw scanner frames (PNG, odd = front, even = back) exactly like a scan,
    /// including calibration. DRSCAN_REPLAY=/folder at launch.
    func replay(_ urls: [URL]) {
        let settings = scan
        let base = (pages.map(\.page.sheet).max() ?? -1) + 1
        let log = ProcessInfo.processInfo.environment["DRSCAN_RAW_DIR"]
        for (i, url) in urls.enumerated() {
            processQueue.async {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
                let frameMode: ColorMode = img.colorSpace?.model == .monochrome ? .gray : .color
                let alreadyCalibrated = ProcessInfo.processInfo.environment["DRSCAN_REPLAY_CALIBRATED"] != nil
                let baseFrame = ScanFrame(image: img, side: i % 2, dpi: settings.dpi)
                let frame = alreadyCalibrated ? baseFrame : Calibration.apply(baseFrame, mode: frameMode)
                let hint = frame.side == 1 ? self.lastFrontQuad.map(PageProcessor.mirroredForBack) : nil
                var page = PageProcessor.process(frame, settings: settings, pairHint: hint)
                if frame.side == 0 { self.lastFrontQuad = page.cropQuad }
                page.sheet = base + (settings.duplex ? i / 2 : i)
                if let log { Self.devLog(log, "replay \(url.lastPathComponent) -> rot=\(page.rotation) lines=\(page.text.count) \(page.info)") }
                let thumb = Self.thumbnail(page.image)
                DispatchQueue.main.async {
                    self.add(page, thumb: thumb)
                    if i == urls.count - 1 {
                        let startIdx = max(0, self.pages.count - urls.count)
                        self.applyOrientationConsensus(from: startIdx)
                        if let log { for p in self.pages[startIdx...] { Self.devLog(log, "final rot=\(p.page.rotation) \(p.page.info)") } }
                    }
                }
            }
        }
    }

    /// Developer diagnostics: DRSCAN_RAW_DIR=/path saves every raw frame as PNG.
    nonisolated static func dumpRaw(_ img: CGImage, dir: String, index: Int) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: dir).appendingPathComponent(String(format: "raw-%03d.png", index + 1))
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }

    nonisolated static func thumbnail(_ img: CGImage) -> NSImage {
        let maxSide = 640.0
        let scale = min(1, maxSide / Double(max(img.width, img.height)))
        let w = max(1, Int(Double(img.width) * scale)), h = max(1, Int(Double(img.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return NSImage() }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let t = ctx.makeImage() else { return NSImage() }
        return NSImage(cgImage: t, size: NSSize(width: w, height: h))
    }

    // MARK: Page selection & editing

    func toggle(_ id: PageItem.ID) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        pages[i].included.toggle()
        focusID = id
        finishIncludedPages()
    }

    // All / None / Invert act only on the pages in view, so hidden blank pages are never selected (and saved) unseen.
    func setAll(_ included: Bool) { for i in visibleIndices { pages[i].included = included }; finishIncludedPages() }
    func invertSelection() { for i in visibleIndices { pages[i].included.toggle() }; finishIncludedPages() }

    /// A page that looked blank arrives as the scanner sent it (no effect, no text, not turned). Once the user
    /// includes it, it is finished like every other page; until then it shows a spinner and Save waits.
    func finishIncludedPages() {
        let settings = scan
        for i in pages.indices where pages[i].included && pages[i].page.unfinished && !pages[i].processing {
            let id = pages[i].id, page = pages[i].page
            pages[i].processing = true
            processQueue.async {
                let done = PageProcessor.finish(page, settings: settings)
                let thumb = Self.thumbnail(done.image)
                DispatchQueue.main.async {
                    guard let j = self.pages.firstIndex(where: { $0.id == id }) else { return }
                    var merged = done
                    merged.details = self.pages[j].page.details; merged.sheet = self.pages[j].page.sheet
                    self.pages[j].page = merged
                    self.pages[j].thumb = thumb
                    self.pages[j].processing = false
                }
            }
        }
    }
    func excludeBlanks() { for i in pages.indices where pages[i].page.isBlank { pages[i].included = false } }

    func rotate(_ id: PageItem.ID, by degrees: Int) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        guard let p = PageProcessor.rotated(pages[i].page, by: degrees) else { return }
        pages[i].page = p
        pages[i].thumb = Self.thumbnail(p.image)
    }

    /// Drag-and-drop reorder: put `id` where `target` is.
    func move(_ id: PageItem.ID, before target: PageItem.ID) {
        guard id != target, let from = pages.firstIndex(where: { $0.id == id }),
              let to = pages.firstIndex(where: { $0.id == target }) else { return }
        let item = pages.remove(at: from)
        pages.insert(item, at: to)
    }

    /// Moves a page next to another (before or after it), as one undoable step (⌘Z).
    func move(_ id: PageItem.ID, to target: PageItem.ID, after: Bool, undo: UndoManager?) {
        guard id != target, pages.contains(where: { $0.id == id }) else { return }
        let before = pages.map(\.id)
        guard let next = PageOrder.moving(id, to: target, after: after, in: before), next != before else { return }
        applyOrder(next, undo: undo, name: String(localized: "Move Page"))
    }

    /// Puts the pages in `order` and registers the reverse for Undo (animated both ways).
    func applyOrder(_ order: [UUID], undo: UndoManager?, name: String) {
        let old = pages.map(\.id)
        let byID = Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0) })
        let reordered = order.compactMap { byID[$0] }
        guard reordered.count == pages.count else { return }
        pages = reordered
        undo?.registerUndo(withTarget: self) { m in
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { m.applyOrder(old, undo: undo, name: name) }
        }
        undo?.setActionName(name)
    }

    func move(_ id: PageItem.ID, toStart: Bool) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        let item = pages.remove(at: i)
        if toStart { pages.insert(item, at: 0) } else { pages.append(item) }
    }

    func remove(_ id: PageItem.ID) { pages.removeAll { $0.id == id } }
    func clear() { pages.removeAll(); flatbedOriginals.removeAll(); quickLookID = nil; message = state == .ready ? String(localized: "Ready.") : message }

    /// Moves through the pages in view (arrow keys, big view).
    func step(_ delta: Int) {
        let shown = visiblePages
        guard !shown.isEmpty else { return }
        guard let cur = quickLookID ?? focusID, let i = shown.firstIndex(where: { $0.id == cur }) else {
            quickLookID = shown.first?.id; return
        }
        let j = min(max(i + delta, 0), shown.count - 1)
        if quickLookID != nil { quickLookID = shown[j].id }
        focusID = shown[j].id
    }

    // MARK: Saving

    func save() {
        let included = includedPages
        guard !included.isEmpty, state == .ready || state == .searching else { return }
        if anyProcessing { message = String(localized: "Wait a moment: some imported pages are still being finished."); return }
        // The name uses details read from the page: saving before they arrive would name the files without them.
        if detailsPending { scheduleDetails(); message = String(localized: "Wait a moment: the document details for the file name are still being read."); return }
        state = .saving
        message = String(localized: "Saving…")
        let out = output, ctx = namingContext, first = firstSequence
        let pDate: Date? = (scan.kind == .photo && usePhotoDate) ? photoDate : nil
        // Only the pages that are in the batch now belong to this save: pages added while it runs stay.
        let batch = Set(pages.map(\.id))
        let excluded = pages.count - included.count
        Task.detached(priority: .userInitiated) {
            do {
                let r = try OutputWriter.save(included, output: out, context: ctx, firstSequence: first, photoDate: pDate)
                await MainActor.run {
                    self.finishSave(r)
                    self.resetDocumentDate()
                    self.pages.removeAll { batch.contains($0.id) }
                    for id in batch { self.flatbedOriginals[id] = nil }
                    let what = r.urls.count == 1 ? r.urls[0].lastPathComponent : String(localized: "\(r.urls.count) files")
                    let pageCount = String(localized: "\(included.count) pages")
                    self.message = String(localized: "Saved \(what) (\(pageCount))")
                        + (excluded > 0 ? ", " + String(localized: "\(excluded) unselected discarded.") : ".")
                    if !r.appended.isEmpty {
                        self.message += " " + String(localized: "Added to the existing PDF with the same name.")
                    }
                    if !r.appendFailed.isEmpty {
                        self.errorMessage = String(localized: "Couldn't add the pages to the existing PDF (it may be signed, protected or damaged), so a new copy was saved next to it.")
                    }
                    if out.openAfterSave {
                        if r.urls.count == 1 { NSWorkspace.shared.open(r.urls[0]) }
                        else { NSWorkspace.shared.activateFileViewerSelecting(r.urls) }
                    }
                }
            } catch let partial as PartialSaveError {
                // Some files are in place: their pages leave the batch, so saving again doesn't write them twice.
                let msg = partial.localizedDescription
                await MainActor.run {
                    let r = partial.partial
                    self.finishSave(r)
                    let saved = self.pages.filter { r.savedPageIDs.contains($0.page.id) }.map(\.id)
                    self.pages.removeAll { saved.contains($0.id) }
                    for id in saved { self.flatbedOriginals[id] = nil }
                    let count = String(localized: "\(r.urls.count) files")
                    self.message = String(localized: "Some pages were not saved.")
                    self.errorMessage = String(localized: "Saved \(count), then stopped: \(msg)") + " "
                        + String(localized: "The pages that were not saved are still here.")
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run {
                    self.state = self.idleState
                    self.errorMessage = String(localized: "Could not save: \(msg)") + " " + String(localized: "Nothing was written; the pages are still here.")
                }
            }
        }
    }

    /// Bookkeeping shared by a complete and a partial save: running number, remembered title, state.
    private func finishSave(_ r: SaveResult) {
        if let i = presets.firstIndex(where: { $0.id == selectedPresetID }) {
            if r.lastSequence >= firstSequence { presets[i].advance(lastUsed: r.lastSequence, today: Self.todayKey) }
            presets[i].title = title
            presets[i].location = location
        }
        lastSaved = r.urls
        state = idleState
    }

    /// The app is quitting. A scan in progress is cancelled first, and the scanner is closed off the main thread:
    /// closing waits for the scanner's queue, which a running batch holds until the feeder is empty.
    func shutdown() {
        pollTimer?.invalidate()
        netScanner?.cancelScan()
        closeNetworkScanner()
        guard let s = session else { return }
        session = nil
        s.cancel()
        let closed = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { s.close(); closed.signal() }
        _ = closed.wait(timeout: .now() + 2)   // normally instant; never hold the quit for a scanner that doesn't answer
    }
}
