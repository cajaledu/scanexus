import AppKit
import ScanCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct DRScanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = ScannerModel()

    var body: some Scene {
        WindowGroup(Brand.name) {
            ContentView()
                .environmentObject(model)
                .appZoom(model.zoom)
                // Fits a 13" MacBook Air at "Larger Text" (1024×640 points) with the menu bar and Dock.
                .frame(minWidth: 860, minHeight: 540)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.shutdown() }
        }
        .commands {
            // Edit menu: ⌘V pastes text into the field being typed in, otherwise adds the clipboard (files, PDF,
            // images) as pages. Cut/Copy/Select All keep their normal behaviour.
            CommandGroup(replacing: .pasteboard) {
                Button("Cut") { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }.keyboardShortcut("x")
                Button("Copy") { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }.keyboardShortcut("c")
                Button("Paste") {
                    if NSApp.keyWindow?.firstResponder is NSText {
                        NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                    } else {
                        model.pasteFromClipboard()
                    }
                }.keyboardShortcut("v")
                Button("Select All") { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }.keyboardShortcut("a")
            }
            CommandGroup(after: .newItem) {
                Button("Scan") { model.scanNow() }.keyboardShortcut("r").disabled(!model.scanReady)
                Button("Save") { model.save() }.keyboardShortcut("s").disabled(model.includedPages.isEmpty)
                Divider()
                Button("Import PDFs and Images…") {
                    let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.allowedContentTypes = Importer.contentTypes
                    p.message = String(localized: "Choose PDFs or photos. Each PDF page and each image becomes a page, like a scan.")
                    if p.runModal() == .OK { model.importImages(p.urls.sorted { $0.lastPathComponent < $1.lastPathComponent }) }
                }.keyboardShortcut("i")
                Toggle("Detect Document Edges in Imported Photos", isOn: Binding(get: { model.importDetectEdges }, set: { model.importDetectEdges = $0 }))
                Divider()
                Button("Select All Pages") { model.setAll(true) }.keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Edit File Name…") { NotificationCenter.default.post(name: .editName, object: nil) }.keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appInfo) {
                Button("About \(Brand.name)") { AboutWindow.show(model: model) }
            }
            CommandGroup(after: .appInfo) { LanguageMenu() }
            CommandGroup(replacing: .help) {
                Button("\(Brand.name) on GitHub") { NSWorkspace.shared.open(Brand.repoURL) }
                Button("Report a Scanner…") { NSWorkspace.shared.open(Brand.scannerReportURL) }
                if Donation.isAvailable {
                    Divider()
                    Button("Sponsor on GitHub…") { Donation.open() }
                }
            }
            CommandGroup(after: .toolbar) {
                Button("Zoom In") { model.zoom = Zoom.step(model.zoom, by: 1) }.keyboardShortcut("+", modifiers: .command)
                Button("Zoom In ") { model.zoom = Zoom.step(model.zoom, by: 1) }.keyboardShortcut("=", modifiers: .command)
                Button("Zoom Out") { model.zoom = Zoom.step(model.zoom, by: -1) }.keyboardShortcut("-", modifiers: .command)
                Button("Actual Size") { model.zoom = 1 }.keyboardShortcut("0", modifiers: .command)
                Divider()
            }
            CommandMenu("Presets") {
                ForEach(Array(model.presets.prefix(9).enumerated()), id: \.element.id) { i, p in
                    Button(p.name) { model.apply(p) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
            }
        }
    }
}

extension Notification.Name { static let editName = Notification.Name("folio.editName") }

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @EnvironmentObject var model: ScannerModel
    @State private var editingName = false
    @State private var dropTargeted = false
    @State private var confirmDiscard = false
    @FocusState private var discardFocus: Bool
    @FocusState private var mainFocus: Bool

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(editingName: $editingName)
                .navigationSplitViewColumnWidth(min: 290 * min(model.zoom, 1.3), ideal: 330 * model.zoom, max: 520)
        } detail: {
            ZStack {
                VStack(spacing: 0) {
                    if let err = model.errorMessage { ErrorBanner(text: err) { model.errorMessage = nil } }
                    ReviewArea()
                    Divider()
                    StatusBar()
                }
                QuickLookOverlay()
                if let d = model.discarded {
                    UndoToast(deadline: d.deadline, count: d.pages.count) { model.undoDiscard() }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: model.discarded?.deadline)
            .focusable()
            .focusEffectDisabled()
            .focused($mainFocus)
            // Start with keyboard focus on the page area, not on the sidebar's Title field (which would scroll the
            // sidebar down and hide the presets).
            .onAppear { DispatchQueue.main.async { mainFocus = true } }
            .animation(.easeOut(duration: 0.15), value: model.quickLookID)
            .toolbar { toolbar }
            .modifier(DonationNotice())
            .navigationSubtitle(model.selectedPreset.map { model.isModified ? String(localized: "Preset: \($0.name) (modified)") : String(localized: "Preset: \($0.name)") } ?? "")
        }
        .sheet(isPresented: $editingName) { NameBuilderSheet().environmentObject(model).appZoom(model.zoom) }
        .sheet(item: $model.cornerEdit) { req in
            CornerEditor(image: req.image, initialQuad: req.quad, initialQuads: req.quads, scale: model.zoom,
                         onApply: { img, quad in model.applyCornerEdit(img, quad: quad, request: req) },
                         onCancel: { model.cornerEdit = nil; model.message = String(localized: "Flatbed scan discarded.") },
                         onApplyAll: req.replace == nil ? { items in model.applyCornerEditAll(items, request: req) } : nil)
                .appZoom(model.zoom)
                .frame(minWidth: 760, idealWidth: 1000, minHeight: 560, idealHeight: 800)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            let group = DispatchGroup(); var urls: [URL] = []; let lock = NSLock()
            for p in providers {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { lock.lock(); urls.append(url); lock.unlock() }
                    group.leave()
                }
            }
            group.notify(queue: .main) { model.importImages(urls.sorted { $0.lastPathComponent < $1.lastPathComponent }) }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(Color.accentColor.opacity(0.06))
                    .overlay(Label("Drop PDFs or photos to add them as pages", systemImage: "square.and.arrow.down.on.square")
                        .scaledFont(.title3).padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .editName)) { _ in editingName = true }
        .onAppear {
            if let dir = ProcessInfo.processInfo.environment["DRSCAN_REPLAY"],
               let files = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil) {
                model.replay(files.filter { $0.lastPathComponent.hasPrefix("raw-") && $0.pathExtension == "png" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent })
            }
            // Developer test hook: DRSCAN_IMPORT=/path/to/folder imports its PNG/JPEG files at launch.
            if let dir = ProcessInfo.processInfo.environment["DRSCAN_IMPORT"],
               let files = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil) {
                model.importImages(files.filter(Importer.canImport)
                    .sorted { $0.lastPathComponent < $1.lastPathComponent })
            }
        }
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        // Fixed-size toolbar: items never swap or change width (avoids an AppKit constraint loop during scans).
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.scanNow() } label: { Label("Scan", systemImage: "doc.viewfinder").labelStyle(.titleAndIcon) }
                .buttonStyle(.borderedProminent)
                .disabled(!model.scanReady)
                .help("Scan everything in the feeder with the active preset (⌘R, or the scanner's Start button)")
            Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                .disabled(model.state != .scanning)
                .help("Stop scanning")
            Button { model.save() } label: { Label("Save", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon) }
                .disabled(model.includedPages.isEmpty || model.state == .scanning || model.state == .saving || model.anyProcessing)
                .help("Save the selected pages (⌘S)")
            Button(role: .destructive) { confirmDiscard = true } label: { Label("Discard", systemImage: "trash") }
                .disabled(model.pages.isEmpty || model.state == .scanning)
                .help("Discard this batch")
                .popover(isPresented: $confirmDiscard, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Discard \(model.pages.count) scanned pages?").scaledFont(.headline)
                        Text("Nothing is saved. You can undo for \(Int(ScannerModel.undoSeconds)) seconds.")
                            .scaledFont(.callout).foregroundStyle(.secondary)
                        HStack {
                            Spacer()
                            Button("Cancel") { confirmDiscard = false }.keyboardShortcut(.cancelAction)
                            Button("Discard", role: .destructive) { confirmDiscard = false; model.discardBatch() }
                                .keyboardShortcut(.defaultAction)
                                .focused($discardFocus)
                        }
                    }
                    .padding(16).frame(width: 300 * model.zoom)
                    .appZoom(model.zoom)
                    .onAppear { DispatchQueue.main.async { discardFocus = true } }
                }
        }
    }
}

// MARK: Sidebar: SCAN (top) + OUTPUT (bottom)

struct SettingsSidebar: View {
    @EnvironmentObject var model: ScannerModel
    @Binding var editingName: Bool

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    FolioMark(size: 30 * model.zoom)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Brand.name).scaledFont(.title2, weight: .bold)
                        Text(Brand.tagline).scaledFont(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                ScannerStatusRow()
            }
            PresetsSection()

            Section {
                Picker("Type", selection: kindBinding) {
                    Label("Document", systemImage: "doc.text").tag(ScanKind.document)
                    Label("Photo", systemImage: "photo").tag(ScanKind.photo)
                }
                .pickerStyle(.segmented).labelsHidden()
                if !model.isNetworkSource {
                Picker("Pages loaded", selection: $model.scan.feed) {
                    ForEach(FeedOrientation.allCases) { Text($0.label).tag($0) }
                }
                .help("The DR-C225 pulls pages in from the bottom. Load them top edge up (normal) and every page comes out upright without guessing.")
                ForEach(AppExtensions.feederOptions.indices, id: \.self) { AppExtensions.feederOptions[$0](model) }
                Picker("Sides", selection: $model.scan.duplex) {
                    Text("Single-sided").tag(false); Text("Double-sided").tag(true)
                }
                }
                Picker("Color", selection: $model.scan.mode) {
                    ForEach(ColorMode.allCases) { Text($0.label).tag($0) }
                }
                Picker("Resolution", selection: $model.scan.dpi) {
                    ForEach([150, 200, 300, 400, 600], id: \.self) { Text("\($0) dpi").tag($0) }
                }
                if !model.isNetworkSource {
Toggle("Crop & straighten to the paper", isOn: $model.scan.autoCrop)
                } else {
                    Label("Flatbed: after each scan you check the page corners (they snap to the edges; hold ⌘ to place freely). In Photo mode, several photos on the glass are split automatically.", systemImage: "rectangle.dashed")
                        .scaledFont(.caption).foregroundStyle(.secondary)
                }
                Toggle(model.scan.kind == .photo ? "Rotate by faces" : "Rotate to match the text", isOn: $model.scan.autoRotate)
                if model.scan.kind == .document {
                    Toggle("Unselect blank pages", isOn: $model.scan.skipBlankPages)
                    Picker("Enhance", selection: $model.scan.docEnhance) {
                        ForEach(DocEnhance.allCases) { Text($0.label).tag($0) }
                    }
                    .help(model.scan.docEnhance.help)
                    Text(model.scan.docEnhance.help).scaledFont(.caption).foregroundStyle(.secondary)
                } else {
                    Toggle("Auto enhance (exposure, tone, colour)", isOn: $model.scan.photo.autoFix)
                    Toggle("Restore faded colour", isOn: $model.scan.photo.restoreColor)
                    Toggle("Red-eye fix", isOn: $model.scan.photo.redEye)
                    Toggle("Reduce noise and grain", isOn: $model.scan.photo.denoise)
                    Toggle("Sharpen", isOn: $model.scan.photo.sharpen)
                }
                if !model.isNetworkSource {
                DisclosureGroup("More") {
                    Toggle("Double-feed detection", isOn: $model.scan.doubleFeedDetection)
                    Toggle("Start with the scanner's button", isOn: $model.startButtonEnabled)
                    CalibrationRows()
                }
                }
            } header: { SectionHeader(title: "Scan", systemImage: "scanner") }

            Section {
                TextField("Title", text: $model.title, prompt: Text("e.g. Reporte de ventas"))
                    .help("Fills the {title} block of the file name. Remembered per preset.")
                if model.output.naming.pattern.contains("{location") {
                    TextField("Location", text: $model.location, prompt: Text("optional"))
                }
                if model.scan.kind == .photo {
                    Toggle("Photo taken on a known date", isOn: $model.usePhotoDate)
                    if model.usePhotoDate {
                        DatePicker("Photo date", selection: $model.photoDate, displayedComponents: .date)
                        Text("Used in the name and written to the photo (EXIF), so Immich puts it on the right day.")
                            .scaledFont(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("File name").foregroundStyle(.secondary)
                        Spacer()
                        Button("Edit…") { editingName = true }.controlSize(.small)
                    }
                    Text(model.previewNames.first ?? "")
                        .scaledFont(.callout, design: .monospaced).lineLimit(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    if model.previewNames.count > 1 {
                        Text("+ \(model.previewNames.count - 1) more, numbered").scaledFont(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("Format", selection: $model.output.format) {
                    ForEach(OutputFormat.allCases) { Text($0.label).tag($0) }
                }
                if model.output.format != .png && model.output.format != .tiff {
                    LabeledContent("Quality") {
                        Slider(value: $model.output.jpegQuality, in: 0.4...1.0) {
                            EmptyView()
                        } minimumValueLabel: { Text("small").scaledFont(.caption2) } maximumValueLabel: { Text("best").scaledFont(.caption2) }
                    }
                }
                if model.scan.kind == .document && model.output.format.isPDF {
                    Toggle("Searchable PDF (OCR)", isOn: $model.scan.ocr)
                    if model.scan.ocr {
                        LabeledContent("Languages") {
                            Menu(languageSummary) {
                                ForEach(Self.languages, id: \.0) { code, name in
                                    Toggle(name, isOn: languageBinding(code))
                                }
                            }.fixedSize()
                        }
                    }
                }
                LabeledContent("Folder") {
                    Button(FileManager.default.displayName(atPath: model.output.folder)) { chooseFolder() }
                        .help(model.output.folder)
                }
                if !model.output.subfolder.isEmpty {
                    LabeledContent("Subfolder", value: model.output.subfolder).scaledFont(.callout)
                }
                if model.output.format.isPDF {
                    Toggle("Combine with an existing PDF of the same name", isOn: $model.output.appendToExistingPDF)
                        .help("On: new pages are added to the end of the PDF that already has this name. Off: a new copy is saved with a number, e.g. “name (2).pdf”. Saved with the preset.")
                }
                Toggle("Open after saving", isOn: $model.output.openAfterSave)
            } header: { SectionHeader(title: "Output", systemImage: "tray.and.arrow.down") }
            if Donation.isAvailable {
                Section { DonationRow() }
            }
        }
        .formStyle(.grouped)
        .disabled(model.state == .scanning)
    }

    /// Switching Document/Photo also sets sensible defaults for that type.
    var kindBinding: Binding<ScanKind> {
        Binding(get: { model.scan.kind }, set: { k in
            guard k != model.scan.kind else { return }
            model.scan.kind = k
            if k == .photo {
                model.scan.mode = .color; model.scan.dpi = max(model.scan.dpi, 600); model.scan.duplex = false
                model.scan.ocr = false; model.scan.skipBlankPages = false
                if model.output.format.isPDF { model.output.format = .jpeg; model.output.jpegQuality = 0.92 }
                if !model.output.naming.usesSequence { model.output.naming = .photoDefault }
            } else {
                model.scan.dpi = 300; model.scan.ocr = true; model.scan.skipBlankPages = true
                if !model.output.format.isPDF { model.output.format = .pdf; model.output.jpegQuality = 0.8 }
                if model.output.naming == .photoDefault {
                    model.output.naming = model.selectedPreset.map { $0.scan.kind == .document ? $0.output.naming : .documentDefault } ?? .documentDefault
                }
            }
        })
    }

    static let languages = [("es-ES", "Español"), ("en-US", "English"), ("fr-FR", "Français"), ("pt-BR", "Português"),
                            ("it-IT", "Italiano"), ("de-DE", "Deutsch")]

    var languageSummary: String {
        let names = Self.languages.filter { model.scan.ocrLanguages.contains($0.0) }.map(\.1)
        return names.isEmpty ? String(localized: "Automatic") : names.joined(separator: ", ")
    }

    func languageBinding(_ code: String) -> Binding<Bool> {
        Binding(get: { model.scan.ocrLanguages.contains(code) }, set: { on in
            if on { if !model.scan.ocrLanguages.contains(code) { model.scan.ocrLanguages.append(code) } }
            else { model.scan.ocrLanguages.removeAll { $0 == code } }
        })
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = model.output.folderURL
        if p.runModal() == .OK, let u = p.url { model.output.folder = u.path }
    }
}

/// White-sheet calibration (fixes the scanner's dark, tinted, striped colour output).
struct CalibrationRows: View {
    @EnvironmentObject var model: ScannerModel
    @State private var asking = false
    var body: some View {
        let _ = model.calibrationVersion
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Calibration").scaledFont(.callout)
                Spacer()
                Button("Calibrate…") { asking = true }.controlSize(.small).disabled(model.state != .ready)
            }
            Text("Color: \(model.calibrationStatus(.color)) · Grayscale: \(model.calibrationStatus(.gray))")
                .scaledFont(.caption).foregroundStyle(.secondary)
        }
        .confirmationDialog("Calibrate with a white sheet", isPresented: $asking) {
            Button("Calibrate Color") { model.calibrate(.color) }
            Button("Calibrate Grayscale") { model.calibrate(.gray) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Put ONE clean, blank, white Letter-size sheet in the feeder, then choose the mode. It corrects brightness, colour tint and the vertical stripes for both sides. Do it once per mode; repeat if colours ever look off.")
        }
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey
    let systemImage: String
    var body: some View {
        Label(title, systemImage: systemImage).textCase(.uppercase).scaledFont(.caption, weight: .bold).foregroundStyle(.secondary)
    }
}

struct ScannerStatusRow: View {
    @EnvironmentObject var model: ScannerModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker(selection: Binding(get: { model.sourceID }, set: { model.selectSource($0) })) {
                    Text(model.status?.model.appending(" · USB") ?? String(localized: "USB scanner (not connected)")).tag("usb")
                    ForEach(model.networkScanners) { n in
                        Text(verbatim: "\(n.name) · \(n.isRemote ? String(localized: "network") : n.transport)").tag(n.id)
                    }
                    if model.isNetworkSource && model.selectedNetworkInfo == nil {
                        Text("Network scanner (searching…)").tag(model.sourceID)
                    }
                } label: {
                    Label("Scanner", systemImage: model.isNetworkSource ? "scanner" : "doc.viewfinder")
                }
                Button { model.refreshNetworkScanners() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Look for network scanners again")
                .disabled(model.discovering)
            }
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(label).scaledFont(.caption).foregroundStyle(.secondary)
                if model.discovering { ProgressView().controlSize(.mini) }
            }
            if !model.isNetworkSource, let n = model.status?.totalCount {
                Text("\(n.formatted()) pages scanned in total").scaledFont(.caption2).foregroundStyle(.secondary)
            }
        }
    }
    var color: Color {
        if model.isNetworkSource { return model.state == .scanning ? .blue : (model.selectedNetworkInfo != nil ? .green : .orange) }
        switch model.state { case .ready: return .green; case .scanning, .saving: return .blue; case .searching: return .orange }
    }
    var label: String {
        if model.isNetworkSource {
            if model.state == .scanning { return String(localized: "Scanning on the flatbed") }
            return model.selectedNetworkInfo != nil ? String(localized: "Flatbed · network (AirScan)") : String(localized: "Looking for it on the network…")
        }
        switch model.state {
        case .ready: return String(localized: "Connected (USB, native)"); case .scanning: return String(localized: "Scanning")
        case .saving: return String(localized: "Saving"); case .searching: return String(localized: "Searching…")
        }
    }
}

struct StatusBar: View {
    @EnvironmentObject var model: ScannerModel
    var body: some View {
        HStack(spacing: 8) {
            if model.state == .scanning || model.state == .saving { ProgressView().controlSize(.small) }
            Text(model.message).scaledFont(.callout).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if !model.pages.isEmpty {
                Text("→ \(model.previewNames.first ?? "")").scaledFont(.caption, design: .monospaced).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 380, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

struct ErrorBanner: View {
    let text: String
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
        }
        .padding(12).background(Color.orange.opacity(0.15))
    }
}


/// "Discarded N pages · Undo (9)" — counts down, then disappears.
struct UndoToast: View {
    let deadline: Date
    let count: Int
    let undo: () -> Void
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let left = max(0, deadline.timeIntervalSince(ctx.date))
            HStack(spacing: 10) {
                ZStack {
                    Circle().stroke(.secondary.opacity(0.3), lineWidth: 3)
                    Circle().trim(from: 0, to: left / ScannerModel.undoSeconds)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(left.rounded(.up)))").scaledFont(.caption, weight: .bold, digits: true)
                }
                .frame(width: 26, height: 26)
                Text("Discarded \(count) pages").scaledFont(.callout)
                Button("Undo", action: undo).buttonStyle(.borderedProminent).keyboardShortcut("z", modifiers: .command)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        }
    }
}
