import AppKit
import Foundation
import ScanCore

/// A flatbed scan waiting in the corner editor (or a page being re-adjusted).
struct CornerEditRequest: Identifiable {
    let id = UUID()
    let image: CGImage          // the full bed scan
    let quad: FlatbedQuad?      // detected (or previously chosen) corners
    var quads: [FlatbedQuad] = []   // every document detected on the glass (multi-document mode)
    var recrop = false              // feeder page: re-crop from its original frame instead of adding a flatbed page
    let dpi: Int
    let settings: ScanSettings  // processing settings (no ADF turn, no second crop)
    let replace: PageItem.ID?   // re-adjusting an existing page
}

/// What a flatbed page was cut from, so "Adjust corners…" can reopen the editor on the original bed scan.
struct FlatbedOriginal {
    let image: CGImage
    let quad: FlatbedQuad
    let dpi: Int
    let settings: ScanSettings
}

extension ScannerModel {
    var isNetworkSource: Bool { sourceID != "usb" }
    /// Photo mode splits several photos automatically; documents always go through the editor so you see every outline.
    var reviewPhotoSplits: Bool { false }
    var selectedNetworkInfo: NetworkScanner.Info? { networkScanners.first { $0.id == sourceID } }

    /// Whether a scan can start now with the selected source.
    var scanReady: Bool {
        isNetworkSource ? (selectedNetworkInfo != nil && state != .scanning && state != .saving) : state == .ready
    }

    var sourceLabel: String {
        if let n = selectedNetworkInfo { return n.name }
        if isNetworkSource { return String(localized: "Network scanner (searching…)") }
        return status?.model ?? String(localized: "USB scanner")
    }

    func refreshNetworkScanners() {
        discovering = true
        Task { @MainActor in
            let found = await NetworkScanner.discover(timeout: 4)
            self.networkScanners = found
            self.discovering = false
        }
    }

    func selectSource(_ id: String) {
        guard id != sourceID else { return }
        if let n = netScanner, n.info.id != id { n.close(); netScanner = nil }
        sourceID = id
        if isNetworkSource { message = String(localized: "Flatbed: \(sourceLabel). Place the page or photos on the glass, then click Scan.") }
        else { message = state == .ready ? String(localized: "Ready. Load the pages top edge up.") : message }
    }

    /// Opens (once) and keeps the ImageCaptureCore session; opening the Epson takes ~6 s.
    func ensureNetworkScanner() async throws -> NetworkScanner {
        if let n = netScanner, n.info.id == sourceID { return n }
        netScanner?.close(); netScanner = nil
        guard let info = selectedNetworkInfo else { throw NetworkScannerError.notFound(sourceLabel) }
        message = String(localized: "Connecting to \(info.name)…")
        let n = try await NetworkScanner.open(info)
        _ = try await n.selectFlatbed()
        netScanner = n
        return n
    }

    /// Flatbed: scan the bed → find the page/photos → corner editor (or automatic split for several photos).
    func flatbedScan() {
        guard scanReady else { return }
        state = .scanning
        errorMessage = nil
        flatbedScanning = true; flatbedCancelled = false
        cancelProcessing = false   // Stop from an earlier feeder scan must not cut this page's text
        let settings = scan
        Task { @MainActor in
            // Back to what the USB scanner allows now (it may have been found, or lost, during the scan).
            defer { self.flatbedScanning = false; if self.state == .scanning { self.state = self.idleState } }
            do {
                let scanner = try await self.ensureNetworkScanner()
                if self.flatbedCancelled { throw NetworkScannerError.cancelled }
                self.message = String(localized: "Scanning on the flatbed… (\(settings.dpi) dpi, \(settings.mode.label))")
                let t0 = Date()
                let frame = try await scanner.scanFlatbed(FlatbedSettings(settings))
                // The scanner may finish a scan it was told to cancel: Stop means the result is not wanted.
                if self.flatbedCancelled { throw NetworkScannerError.cancelled }
                let secs = Int(Date().timeIntervalSince(t0).rounded())
                self.message = String(localized: "Scanned in \(secs) s. Finding the edges…")
                let img = frame.image
                let quads = await Task.detached(priority: .userInitiated) { FlatbedDetect.detect(img) }.value
                var s = settings
                s.autoCrop = false      // the corners are chosen here, not by the ADF cropper
                s.feed = .topFirst      // flatbed frames are not read bottom-first: no 180° turn
                if settings.kind == .photo && quads.count > 1 && !self.reviewPhotoSplits {
                    self.message = String(localized: "Found \(quads.count) photos — each becomes its own page. Right-click one → Adjust Corners… to fine-tune.")
                    for q in quads { self.addFlatbedPage(from: img, quad: q, dpi: frame.dpi, settings: s, replace: nil) }
                } else {
                    self.message = quads.isEmpty ? String(localized: "No page edges found — drag the corners to the page.") : String(localized: "Check the corners, then Apply.")
                    // Nothing found (empty bed, white page on white lid): start from the full image rather than
                    // letting the editor guess again; the user drags the corners and they snap to edges.
                    var req = CornerEditRequest(image: img, quad: quads.first ?? .full, dpi: frame.dpi, settings: s, replace: nil)
                    req.quads = quads
                    if quads.count > 1 { self.message = String(localized: "Found \(quads.count) documents — each becomes its own page. Check the outlines, then click Add Pages.") }
                    self.cornerEdit = req
                }
            } catch {
                if self.flatbedCancelled {
                    self.message = String(localized: "Scan cancelled.")
                } else {
                    self.errorMessage = error.localizedDescription
                    self.message = String(localized: "Flatbed scan failed.")
                    // After a failure the session may be gone (scanner switched off, Wi-Fi drop): open a fresh one next time.
                    self.closeNetworkScanner()
                }
            }
        }
    }

    /// Corner editor "Add N Pages" (several documents on the glass).
    func applyCornerEditAll(_ items: [(CGImage, FlatbedQuad)], request r: CornerEditRequest) {
        cornerEdit = nil
        for (img, q) in items {
            addFlatbedPage(corrected: img, original: r.image, quad: q, dpi: r.dpi, settings: r.settings, replace: nil)
        }
    }

    /// Corner editor "Apply".
    func applyCornerEdit(_ corrected: CGImage, quad: FlatbedQuad, request r: CornerEditRequest) {
        cornerEdit = nil
        if r.recrop, let id = r.replace { recrop(id, quad: quad); return }
        addFlatbedPage(corrected: corrected, original: r.image, quad: quad, dpi: r.dpi, settings: r.settings, replace: r.replace)
    }

    func addFlatbedPage(from image: CGImage, quad: FlatbedQuad, dpi: Int, settings: ScanSettings, replace: PageItem.ID?) {
        guard let cut = FlatbedDetect.perspectiveCorrect(image, quad) else { return }
        addFlatbedPage(corrected: cut, original: image, quad: quad, dpi: dpi, settings: settings, replace: replace)
    }

    func addFlatbedPage(corrected: CGImage, original: CGImage, quad: FlatbedQuad, dpi: Int, settings: ScanSettings, replace: PageItem.ID?) {
        let orig = FlatbedOriginal(image: original, quad: quad, dpi: dpi, settings: settings)
        if let id = replace, let old = pages.first(where: { $0.id == id })?.page {
            // Adjust Edges on a page that is already in the batch: only its crop changes. The page keeps its identity,
            // its turn, effect, tilt and typed details (it used to be scanned again from scratch and lose them all).
            let langs = scan.ocrLanguages
            processQueue.async {
                let page = PageProcessor.replacingBase(old, with: corrected, quad: nil, languages: langs)
                let thumb = ScannerModel.thumbnail(page.image)
                DispatchQueue.main.async {
                    guard let i = self.pages.firstIndex(where: { $0.id == id }) else { return }
                    var merged = page
                    merged.details = self.pages[i].page.details
                    self.pages[i].page = merged
                    self.pages[i].thumb = thumb
                    self.flatbedOriginals[id] = orig
                    self.message = String(localized: "Corners updated.")
                }
            }
            return
        }
        processQueue.async {
            // A flatbed crop has no scanner padding to trim.
            var page = PageProcessor.process(ScanFrame(image: corrected, side: 0, dpi: dpi), settings: settings, flatbed: true)
            let thumb = ScannerModel.thumbnail(page.image)
            DispatchQueue.main.async {
                // The sheet is given when the page joins the batch: several documents from one scan of the glass are
                // added one after another, and each is its own sheet (its own file in "one file per sheet").
                page.sheet = (self.pages.map(\.page.sheet).max() ?? -1) + 1
                self.add(page, thumb: thumb)
                if let last = self.pages.last { self.flatbedOriginals[last.id] = orig }
                self.message = String(localized: "Added page \(self.pages.count). Scan again for more, or Save.")
            }
        }
    }

    func canAdjustCorners(_ id: PageItem.ID) -> Bool { flatbedOriginals[id] != nil }

    func adjustCorners(_ id: PageItem.ID) {
        guard let o = flatbedOriginals[id] else { return }
        cornerEdit = CornerEditRequest(image: o.image, quad: o.quad, dpi: o.dpi, settings: o.settings, replace: id)
    }

    func closeNetworkScanner() { netScanner?.close(); netScanner = nil }
}


// MARK: - Discard with undo

struct DiscardedBatch {
    var pages: [PageItem]
    let originals: [PageItem.ID: FlatbedOriginal]
    let deadline: Date
}

extension ScannerModel {
    static let undoSeconds: TimeInterval = 10

    /// Discards the batch but keeps it for `undoSeconds` so the user can undo.
    func discardBatch() {
        guard !pages.isEmpty else { return }
        discarded = DiscardedBatch(pages: pages, originals: flatbedOriginals, deadline: Date().addingTimeInterval(Self.undoSeconds))
        let count = pages.count
        pages.removeAll(); flatbedOriginals.removeAll(); quickLookID = nil
        message = String(localized: "Discarded \(count) pages.")
        let token = discarded?.deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoSeconds) { [weak self] in
            if self?.discarded?.deadline == token { self?.discarded = nil }
        }
    }

    func undoDiscard() {
        guard let d = discarded else { return }
        pages = d.pages + pages
        for (k, v) in d.originals { flatbedOriginals[k] = v }
        discarded = nil
        message = String(localized: "Restored \(d.pages.count) pages.")
    }
}

// MARK: - Editing after the scan

extension ScannerModel {
    private func update(_ id: PageItem.ID, _ f: @escaping (ScannedPage) -> ScannedPage) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        let page = pages[i].page
        processQueue.async {
            let out = f(page)
            let thumb = ScannerModel.thumbnail(out.image)
            DispatchQueue.main.async {
                guard let j = self.pages.firstIndex(where: { $0.id == id }) else { return }
                // Only what the edit produces is written back: details read or typed meanwhile are kept.
                var merged = out
                merged.details = self.pages[j].page.details
                self.pages[j].page = merged
                self.pages[j].thumb = thumb
            }
        }
    }

    func setDocEnhance(_ id: PageItem.ID, _ e: DocEnhance) { update(id) { PageProcessor.rerender($0, docEnhance: e) } }
    func setPhotoEnhance(_ id: PageItem.ID, _ p: PhotoEnhance) { update(id) { PageProcessor.rerender($0, photo: p) } }

    /// Live tilt: re-render at most every 120 ms while the slider moves.
    func setTilt(_ id: PageItem.ID, _ deg: Double) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        pages[i].page.tilt = deg            // the slider reflects the value immediately
        tiltWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.update(id) { PageProcessor.rerender($0, tilt: deg) } }
        tiltWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }

    /// Applies this page's effects to every page of the same kind in the batch.
    func applyEffectsToAll(from id: PageItem.ID) {
        guard let src = pages.first(where: { $0.id == id })?.page else { return }
        for item in pages where item.id != id && item.page.kind == src.kind {
            if src.kind == .photo { setPhotoEnhance(item.id, src.appliedPhoto) } else { setDocEnhance(item.id, src.appliedDoc) }
        }
        message = src.kind == .photo ? String(localized: "Applied the photo effects to all photos.")
            : String(localized: "Applied “\(src.appliedDoc.label)” to all pages.")
    }

    func canAdjustEdges(_ id: PageItem.ID) -> Bool {
        canAdjustCorners(id) || pages.first(where: { $0.id == id })?.page.original != nil
    }

    /// Opens the corner editor on the page's original frame (flatbed bed scan or feeder frame).
    func adjustEdges(_ id: PageItem.ID) {
        if canAdjustCorners(id) { adjustCorners(id); return }
        guard let p = pages.first(where: { $0.id == id })?.page, let orig = PageProcessor.decodeOriginal(p) else { return }
        let quad = p.cropQuad.map { FlatbedQuad(points: $0, source: .manual) } ?? .full
        var req = CornerEditRequest(image: orig, quad: quad, dpi: p.dpi, settings: scan, replace: id)
        req.recrop = true
        cornerEdit = req
    }

    func recrop(_ id: PageItem.ID, quad: FlatbedQuad) {
        let langs = scan.ocrLanguages
        message = String(localized: "Re-cropping…")
        update(id) { PageProcessor.recrop($0, quad: quad.corners, languages: langs) ?? $0 }
    }
}
