import ScanCore
import SwiftUI
import UniformTypeIdentifiers

/// The batch review: every page selected by default, blanks unselected, click to toggle, Space for Quick Look,
/// drag to reorder, size slider for big thumbnails.
struct ReviewArea: View {
    @EnvironmentObject var model: ScannerModel
    @FocusState private var gridFocused: Bool
    @State private var hoverID: PageItem.ID?
    @State private var dragging: PageItem.ID?

    var body: some View {
        if model.pages.isEmpty {
            EmptyState()
        } else {
            VStack(spacing: 0) {
                SelectionBar()
                Divider()
                // Column count comes from the width OUTSIDE the scroll view (minus a fixed scrollbar allowance), so a
                // scrollbar appearing/disappearing can't change the layout. Adaptive columns inside a ScrollView caused
                // an AppKit "too many Update Constraints passes" crash when the grid height hovered at the viewport height.
                GeometryReader { geo in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(model.thumbSize), spacing: 18),
                                             count: max(1, Int((geo.size.width - 44 - 18) / (model.thumbSize + 18)))), spacing: 22) {
                        ForEach(Array(model.pages.enumerated()), id: \.element.id) { idx, item in
                            PageCell(item: item, number: idx + 1, size: model.thumbSize,
                                     focused: model.focusID == item.id, dragging: dragging == item.id,
                                     onPreview: { model.focusID = item.id; model.quickLookID = item.id })
                                .onTapGesture { model.toggle(item.id); gridFocused = true }
                                .onHover { inside in if inside { hoverID = item.id } else if hoverID == item.id { hoverID = nil } }
                                .draggable(item.id.uuidString) {
                                    Image(nsImage: item.thumb).resizable().scaledToFit().frame(width: 90).onAppear { dragging = item.id }
                                }
                                .dropDestination(for: String.self) { ids, _ in
                                    defer { dragging = nil }
                                    guard let s = ids.first, let id = UUID(uuidString: s) else { return false }
                                    withAnimation(.snappy) { model.move(id, before: item.id) }
                                    return true
                                }
                                .contextMenu { PageMenu(item: item) }
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity)
                }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($gridFocused)
                .onKeyPress(.space) { openQuickLook(); return .handled }
                .onKeyPress(.leftArrow) { model.step(-1); return .handled }
                .onKeyPress(.rightArrow) { model.step(1); return .handled }
                .onKeyPress(.upArrow) { model.step(-1); return .handled }
                .onKeyPress(.downArrow) { model.step(1); return .handled }
                .onKeyPress(.return) { if let f = model.focusID { model.toggle(f) }; return .handled }
                .onAppear { gridFocused = true }
            }
        }
    }

    func openQuickLook() {
        if let id = hoverID ?? model.focusID ?? model.pages.first?.id { model.focusID = id; model.quickLookID = id }
    }
}

struct SelectionBar: View {
    @EnvironmentObject var model: ScannerModel
    var body: some View {
        let inc = model.pages.filter(\.included).count
        HStack(spacing: 10) {
            Text("\(inc) of \(model.pages.count) selected").scaledFont(.callout, weight: .medium).monospacedDigit()
            Button("All") { model.setAll(true) }.controlSize(.small)
            Button("None") { model.setAll(false) }.controlSize(.small)
            Button("Invert") { model.invertSelection() }.controlSize(.small)
            Spacer()
            Text("Scan again to add more pages · click = include/exclude · Space = big view · drag = reorder").scaledFont(.caption).foregroundStyle(.secondary)
            Image(systemName: "photo").scaledFont(.caption).foregroundStyle(.secondary)
            Slider(value: $model.thumbSize, in: 120...520).frame(width: 140).help("Thumbnail size")
            Image(systemName: "photo").scaledFont(.title3).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

struct PageCell: View {
    let item: PageItem
    let number: Int
    let size: Double
    let focused: Bool
    let dragging: Bool
    var onPreview: () -> Void = {}
    @Environment(\.uiScale) private var uiScale
    @State private var hovering = false

    /// Thumbnail size that fits a size × 1.3·size box, so the outline hugs the paper.
    var fitted: CGSize {
        let w = max(item.thumb.size.width, 1), h = max(item.thumb.size.height, 1)
        let k = min(size / w, size * 1.3 / h)
        return CGSize(width: w * k, height: h * k)
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: item.thumb)
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)
                    .saturation(item.included ? 1 : 0)
                    .opacity(item.included ? 1 : 0.32)
                    .background(Color.white.opacity(item.included ? 1 : 0.4))
                    .shadow(color: .black.opacity(item.included ? 0.25 : 0.05), radius: item.included ? 4 : 1, y: 1)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(item.included ? Color.accentColor : Color.secondary.opacity(0.6),
                                          style: StrokeStyle(lineWidth: item.included ? 3 : 1.5, dash: item.included ? [] : [6, 4]))
                    }
                    .overlay {
                        if item.processing {
                            ProgressView().controlSize(.small).padding(8)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                                .help("Finishing this page: edges, effect and text")
                        }
                    }
                    .overlay {
                        if !item.included {
                            Text(item.page.isBlank ? "BLANK" : "EXCLUDED")
                                .scaledFont(.caption, weight: .heavy).tracking(1)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.black.opacity(0.55), in: Capsule()).foregroundStyle(.white)
                        }
                    }
                Image(systemName: item.included ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22 * uiScale, weight: .semibold))   // fixed size: follows app zoom, not thumbnail size
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(item.included ? Color.white : Color.secondary, item.included ? Color.accentColor : Color.white.opacity(0.9))
                    .shadow(radius: 2)
                    .padding(6)
            }
            .frame(width: size, height: max(fitted.height, size * 0.45), alignment: .center)   // fit the page's shape (no gap under wide pages)
            .overlay(alignment: .bottomLeading) {
                if hovering {
                Button { onPreview() } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14 * uiScale, weight: .semibold))
                        .padding(7)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(.leading, max(4, (size - fitted.width) / 2) + 6)
                .padding(.bottom, max(4, (max(fitted.height, size * 0.45) - fitted.height) / 2) + 6)
                .help("Big view (Space)")
                .transition(.opacity)
                }
            }
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .scaleEffect(dragging ? 0.92 : 1)
            HStack(spacing: 4) {
                Text("\(number)").scaledFont(.callout, weight: focused ? .bold : .regular, digits: true)
                if item.page.side == 1 { Text("back").scaledFont(.caption2).foregroundStyle(.secondary) }
                if !item.page.text.isEmpty { Image(systemName: "text.viewfinder").scaledFont(.caption2).foregroundStyle(.secondary).help("Text recognized (searchable)") }
                if item.page.rotation != 0 { Image(systemName: "rotate.right").scaledFont(.caption2).foregroundStyle(.secondary).help("Auto-rotated \(item.page.rotation)°") }
            }
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(focused ? Color.accentColor.opacity(0.18) : .clear, in: Capsule())
        }
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.15), value: item.included)
        .help(item.included ? "Included — click to exclude" : "Excluded — click to include")
    }
}

struct PageMenu: View {
    @EnvironmentObject var model: ScannerModel
    let item: PageItem
    var body: some View {
        Button(item.included ? "Exclude" : "Include") { model.toggle(item.id) }
        Button("Quick Look") { model.focusID = item.id; model.quickLookID = item.id }
        Divider()
        if model.canAdjustEdges(item.id) {
            Button("Adjust Edges…") { model.adjustEdges(item.id) }
            Divider()
        }
        Button("Rotate Left") { model.rotate(item.id, by: 270) }
        Button("Rotate Right") { model.rotate(item.id, by: 90) }
        Button("Rotate 180°") { model.rotate(item.id, by: 180) }
        Divider()
        Button("Move to Start") { model.move(item.id, toStart: true) }
        Button("Move to End") { model.move(item.id, toStart: false) }
        Divider()
        Button("Exclude All Blank Pages") { model.excludeBlanks() }
        Button("Remove from Batch", role: .destructive) { model.remove(item.id) }
    }
}

/// Page editor: the page large on the left, an inspector on the right (toggle with the panel button or I) with
/// navigation, include/exclude, rotate, straighten (free tilt), adjust edges, effects (re-applied without rescanning)
/// and page information. Keyboard: ← → ↑ ↓ next/previous, X include/exclude, R rotate, Space or Esc close.
struct QuickLookOverlay: View {
    @EnvironmentObject var model: ScannerModel
    @FocusState private var focused: Bool
    @AppStorage("editorInspector") private var showInspector = true

    var body: some View {
        if let id = model.quickLookID, let idx = model.pages.firstIndex(where: { $0.id == id }) {
            let item = model.pages[idx]
            HStack(spacing: 0) {
                ZStack {
                    Color(white: 0.08)
                    VStack(spacing: 10) {
                        topBar(item: item, idx: idx)
                        HStack {
                            navButton("chevron.left", enabled: idx > 0) { model.step(-1) }
                            Image(decorative: item.page.image, scale: 1)
                                .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                                .opacity(item.included ? 1 : 0.55)
                                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(item.included ? Color.accentColor : .gray,
                                                                                       style: StrokeStyle(lineWidth: 3, dash: item.included ? [] : [8, 6])))
                                .onTapGesture { model.toggle(id) }
                            navButton("chevron.right", enabled: idx < model.pages.count - 1) { model.step(1) }
                        }
                        .padding(.horizontal, 12)
                    }
                    .padding(.vertical, 14)
                }
                if showInspector {
                    PageInspector(item: item, index: idx)
                        .frame(width: 300 * model.zoom)
                        .transition(.move(edge: .trailing))
                }
            }
            .animation(.snappy, value: showInspector)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { DispatchQueue.main.async { focused = true } }
            .onChange(of: model.quickLookID) { _, _ in DispatchQueue.main.async { focused = true } }
            .onKeyPress(.upArrow) { model.step(-1); return .handled }
            .onKeyPress(.downArrow) { model.step(1); return .handled }
            .onKeyPress(.leftArrow) { model.step(-1); return .handled }
            .onKeyPress(.rightArrow) { model.step(1); return .handled }
            .onKeyPress(.space) { model.quickLookID = nil; return .handled }
            .onKeyPress(.escape) { model.quickLookID = nil; return .handled }
            .onKeyPress(.return) { model.toggle(id); return .handled }
            .onKeyPress(characters: CharacterSet(charactersIn: "xXrRiI")) { press in
                switch press.characters.lowercased() {
                case "x": model.toggle(id)
                case "r": model.rotate(id, by: 90)
                default: showInspector.toggle()
                }
                return .handled
            }
            .transition(.opacity)
        }
    }

    func topBar(item: PageItem, idx: Int) -> some View {
        HStack(spacing: 12) {
            Button { model.quickLookID = nil } label: { Label("Done", systemImage: "chevron.backward") }
                .buttonStyle(.bordered).tint(.white)
            Text(item.page.side == 1 ? "Page \(idx + 1) of \(model.pages.count) · back" : "Page \(idx + 1) of \(model.pages.count)")
                .scaledFont(.headline).foregroundStyle(.white)
            Spacer()
            Button { model.toggle(item.id) } label: {
                Label(item.included ? "Included" : "Excluded", systemImage: item.included ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(.borderedProminent).tint(item.included ? .accentColor : .gray)
            Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
                .buttonStyle(.bordered).tint(.white)
                .help("Show or hide the page panel (I)")
        }
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 16)
    }

    func navButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 22 * model.zoom, weight: .semibold))
                .frame(width: 44 * model.zoom, height: 88 * model.zoom)
                .background(.white.opacity(enabled ? 0.12 : 0.04), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain).foregroundStyle(.white.opacity(enabled ? 0.95 : 0.25)).disabled(!enabled)
    }
}

/// The right-hand panel of the page editor.
struct PageInspector: View {
    @EnvironmentObject var model: ScannerModel
    let item: PageItem
    let index: Int

    var body: some View {
        Form {
            Section {
                HStack {
                    Button { model.step(-1) } label: { Label("Previous", systemImage: "chevron.up") }.disabled(index == 0)
                    Spacer()
                    Text("\(index + 1) / \(model.pages.count)").scaledFont(.callout, digits: true)
                    Spacer()
                    Button { model.step(1) } label: { Label("Next", systemImage: "chevron.down") }.disabled(index == model.pages.count - 1)
                }
                Toggle("Include in the file", isOn: Binding(get: { item.included }, set: { _ in model.toggle(item.id) }))
            } header: { SectionHeader(title: "Page", systemImage: "doc") }

            Section {
                HStack(spacing: 8) {
                    Button { model.rotate(item.id, by: 270) } label: { Image(systemName: "rotate.left").frame(minWidth: 28) }
                        .help("Rotate Left")
                    Button { model.rotate(item.id, by: 90) } label: { Image(systemName: "rotate.right").frame(minWidth: 28) }
                        .help("Rotate Right")
                    Button { model.rotate(item.id, by: 180) } label: { Text("180°") }
                        .help("Rotate 180°")
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Straighten")
                        Spacer()
                        Text(String(format: "%+.1f°", item.page.tilt)).scaledFont(.callout, digits: true).foregroundStyle(.secondary)
                        Button("Reset") { model.setTilt(item.id, 0) }.disabled(item.page.tilt == 0).controlSize(.small)
                    }
                    Slider(value: Binding(get: { item.page.tilt }, set: { model.setTilt(item.id, ($0 * 10).rounded() / 10) }), in: -15...15)
                }
                if model.canAdjustEdges(item.id) {
                    Button { model.adjustEdges(item.id) } label: { Label("Adjust Edges…", systemImage: "crop") }
                        .help("Move the corners of the crop on the original scan")
                }
            } header: { SectionHeader(title: "Arrange", systemImage: "crop.rotate") }

            Section {
                if item.page.kind == .photo {
                    photoToggle("Auto enhance", \.autoFix)
                    photoToggle("Restore faded colour", \.restoreColor)
                    photoToggle("Red-eye fix", \.redEye)
                    photoToggle("Reduce noise and grain", \.denoise)
                    photoToggle("Sharpen", \.sharpen)
                } else {
                    Picker("Enhance", selection: Binding(get: { item.page.appliedDoc }, set: { model.setDocEnhance(item.id, $0) })) {
                        ForEach(DocEnhance.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.radioGroup)
                    Text(item.page.appliedDoc.help).scaledFont(.caption).foregroundStyle(.secondary)
                }
                Button { model.applyEffectsToAll(from: item.id) } label: { Label("Apply to All Pages", systemImage: "square.stack.3d.down.forward") }
                    .disabled(model.pages.count < 2)
            } header: { SectionHeader(title: "Effects", systemImage: "wand.and.stars") } footer: {
                Text("Changes apply instantly from the original scan — no need to scan again.").scaledFont(.caption2).foregroundStyle(.secondary)
            }

            if item.page.kind == .document, model.needsDetails || item.page.details != nil {
                DocDetailsSection(item: item)
            }

            Section {
                info("Size", "\(item.page.image.width) × \(item.page.image.height) px")
                info("Resolution", String(localized: "\(item.page.dpi) dpi"))
                info("Side", item.page.side == 1 ? String(localized: "Back") : String(localized: "Front"))
                info("Text", item.page.text.isEmpty ? String(localized: "None recognised") : String(localized: "\(item.page.text.count) lines (searchable)"))
                if item.page.rotation != 0 { info("Auto-rotated", "\(item.page.rotation)°") }
                info("Ink", String(format: "%.2f %%", item.page.inkCoverage * 100))
                if !item.page.info.isEmpty {
                    Text(item.page.info).scaledFont(.caption, design: .monospaced).foregroundStyle(.secondary).textSelection(.enabled)
                }
            } header: { SectionHeader(title: "Info", systemImage: "info.circle") }
        }
        .formStyle(.grouped)
    }

    func info(_ k: LocalizedStringKey, _ v: String) -> some View {
        LabeledContent(k) { Text(v).scaledFont(.callout).foregroundStyle(.secondary) }
    }

    func photoToggle(_ title: LocalizedStringKey, _ kp: WritableKeyPath<PhotoEnhance, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { item.page.appliedPhoto[keyPath: kp] }, set: {
            var p = item.page.appliedPhoto; p[keyPath: kp] = $0; model.setPhotoEnhance(item.id, p)
        }))
    }
}

struct EmptyState: View {
    @EnvironmentObject var model: ScannerModel
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: model.state == .scanning ? "scanner" : (model.scan.kind == .photo ? "photo.on.rectangle.angled" : "doc.on.doc"))
                .font(.system(size: 54 * model.zoom)).foregroundStyle(.tertiary)
            Text(model.state == .scanning ? String(localized: "Scanning…") : (model.selectedPreset.map { String(localized: "Preset: \($0.name)") } ?? String(localized: "No pages yet"))).scaledFont(.title2)
            Text(model.isNetworkSource
                 ? (model.scan.kind == .photo
                    ? "Place one or more photos face down on the glass (leave a little space between them), close the lid, then click Scan. Each photo becomes its own page."
                    : "Place the page face down on the glass, close the lid, then click Scan. You'll check the corners before the page is added.")
                 : model.scan.kind == .photo
                 ? "Put photos in the feeder top edge up, one at a time or a few, then click Scan or press the scanner's Start button. Each photo becomes its own file."
                 : "Load the pages in the feeder top edge up, centred between the guides. Click Scan, double-click a preset, or press the scanner's Start button.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 440)
            Label("You can also drop PDFs and photos here (or File → Import, ⌘I).", systemImage: "square.and.arrow.down.on.square")
                .scaledFont(.callout).foregroundStyle(.tertiary)
            if !model.lastSaved.isEmpty {
                Button("Show last saved in Finder") { NSWorkspace.shared.activateFileViewerSelecting(model.lastSaved) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The details read from the document (file name blocks), editable. Edits apply to the whole file.
struct DocDetailsSection: View {
    @EnvironmentObject var model: ScannerModel
    let item: PageItem

    var lead: PageItem? { model.detailsLead(for: item.id).flatMap { id in model.pages.first { $0.id == id } } }
    var details: DocDetails? { lead?.page.details }

    var body: some View {
        Section {
            if let d = details {
                field("Supplier", \.supplier, d)
                LabeledContent("Document date") {
                    HStack {
                        if d.date != nil {
                            DatePicker("", selection: Binding(get: { d.date ?? Date() }, set: { var n = d; n.date = $0; model.setDetails(item.id, n) }),
                                       displayedComponents: .date).labelsHidden()
                            Button { var n = d; n.date = nil; model.setDetails(item.id, n) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).help("No date")
                        } else {
                            Button("Set date") { var n = d; n.date = Date(); model.setDetails(item.id, n) }.controlSize(.small)
                        }
                    }
                }
                field("Document type", \.docType, d)
                field("Document number", \.number, d)
                field("Total", \.total, d)
                field("Customer", \.customer, d)
                field("RNC", \.taxID, d)
                HStack {
                    Text(d.origin == .user ? String(localized: "Edited by you.")
                         : d.usedModel ? String(localized: "Read by Apple Intelligence on this Mac — check before saving.")
                         : String(localized: "Read with rules only (Apple Intelligence unavailable)."))
                        .scaledFont(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Read Again") { model.redetect(item.id) }.controlSize(.small)
                }
            } else if model.needsDetails {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.state == .scanning ? "Waiting for the scan to finish…" : "Reading the document…").foregroundStyle(.secondary)
                }
            }
            if let lead, lead.id != item.id {
                Text("These details belong to the whole file (taken from its first page).").scaledFont(.caption2).foregroundStyle(.secondary)
            }
        } header: { SectionHeader(title: "Document details", systemImage: "apple.intelligence") }
    }

    func field(_ label: LocalizedStringKey, _ kp: WritableKeyPath<DocDetails, String>, _ d: DocDetails) -> some View {
        TextField(label, text: Binding(get: { d[keyPath: kp] }, set: { var n = d; n[keyPath: kp] = $0; model.setDetails(item.id, n) }))
    }
}
