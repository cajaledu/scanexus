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
    /// Where a dragged page would land: before or after this page. Nothing moves until the drop.
    @State private var dropTarget: DropTarget?
    @Environment(\.undoManager) private var undoManager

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
                let cols = max(1, Int((geo.size.width - 44 - 18) / (model.thumbSize + 18)))
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(model.thumbSize), spacing: 18), count: cols), spacing: 22) {
                        // Only the pages in view (blank filter); numbers stay the original scan positions, rows
                        // and bands follow what is shown.
                        ForEach(model.visibleIndices.enumerated().map { VisibleCell(pos: $0.offset, idx: $0.element, id: model.pages[$0.element].id) }) { cell in
                            let pos = cell.pos, idx = cell.idx, item = model.pages[idx]
                            PageCell(item: item, number: idx + 1, size: model.thumbSize,
                                     focused: model.focusID == item.id, dragging: dragging == item.id,
                                     onPreview: { model.focusID = item.id; model.quickLookID = item.id })
                                .onTapGesture { model.toggle(item.id); gridFocused = true }
                                .onHover { inside in if inside { hoverID = item.id } else if hoverID == item.id { hoverID = nil } }
                                .onDrag {
                                    dragging = item.id
                                    return NSItemProvider(object: item.id.uuidString as NSString)
                                } preview: {
                                    Image(nsImage: item.thumb).resizable().scaledToFit().frame(width: 90)
                                }
                                .onDrop(of: [.text], delegate: PageDropDelegate(target: item.id, cellWidth: model.thumbSize,
                                                                                dragging: $dragging, dropTarget: $dropTarget) { id, after in
                                    // Animate only now: the dragged page slides to its new place and the pages in between
                                    // shift by one.
                                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                        model.move(id, to: item.id, after: after, undo: undoManager)
                                    }
                                })
                                .anchorPreference(key: CellFramesKey.self, value: .bounds) { [CellFrame(id: item.id, row: pos / cols, anchor: $0)] }
                                .contextMenu { PageMenu(item: item) }
                                .modifier(PageAccessibility(item: item, number: idx + 1,
                                                            before: idx > 0 ? model.pages[idx - 1].id : nil,
                                                            after: idx + 1 < model.pages.count ? model.pages[idx + 1].id : nil))
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        if model.visibleIndices.isEmpty {
                            ContentUnavailableView(model.blankFilter == .blank ? "No blank pages" : "Only blank pages in this batch",
                                                   systemImage: "doc.on.doc",
                                                   description: Text("Choose “All” above to see every page."))
                                .padding(.top, 60)
                        }
                    }
                    // Reading order: rows on alternating bands (left to right, then the next row down).
                    .backgroundPreferenceValue(CellFramesKey.self) { cells in RowBands(cells: cells) }
                    // Where a dragged page will land: a vertical line between two pages.
                    .overlayPreferenceValue(CellFramesKey.self) { cells in InsertionLine(cells: cells, target: dropTarget) }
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
            Text("\(inc) of \(model.pages.count) selected").scaledFont(.callout, weight: .medium).monospacedDigit().fixedSize()
            Button("All") { model.setAll(true) }.controlSize(.small).fixedSize()
            Button("None") { model.setAll(false) }.controlSize(.small).fixedSize()
            Button("Invert") { model.invertSelection() }.controlSize(.small).fixedSize()
            Divider().frame(height: 16)
            Picker("Show", selection: $model.blankFilter) {
                Text("With content").tag(BlankFilter.content)
                Text("All").tag(BlankFilter.all)
                Text("Blank").tag(BlankFilter.blank)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            .help("Which pages to show. Hidden blank pages stay unselected and are not saved. The default is in Settings › Scanning.")
            if model.blankFilter == .content && model.hiddenBlankCount > 0 {
                Button { model.blankFilter = .blank } label: {
                    Label("\(model.hiddenBlankCount) blank hidden", systemImage: "eye.slash")
                }
                .buttonStyle(.link).controlSize(.small).fixedSize()
                .help("Show only the blank pages, to rescue one that has content")
            }
            Spacer()
            Text("Order: left to right, row by row · drag to reorder · Space = big view").scaledFont(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail).layoutPriority(-1)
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
                PageNumberBadge(number: number, focused: focused)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

/// One page in view: its position in the grid (rows, bands) and its index in the batch (its number).
struct VisibleCell: Identifiable { let pos: Int; let idx: Int; let id: PageItem.ID }

/// The page's position, always visible on the thumbnail, so the order is never ambiguous.
struct PageNumberBadge: View {
    let number: Int
    let focused: Bool
    @Environment(\.uiScale) private var uiScale
    var body: some View {
        Text("\(number)")
            .font(.system(size: 13 * uiScale, weight: .bold, design: .rounded)).monospacedDigit()
            .foregroundStyle(focused ? Color.white : Color.primary)
            .padding(.horizontal, 7 * uiScale).padding(.vertical, 2 * uiScale)
            .background(focused ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15)))
            .padding(6)
            .accessibilityLabel(Text("Page \(number)"))
    }
}

// MARK: Row bands and drop indicator

struct CellFrame { let id: PageItem.ID; let row: Int; let anchor: Anchor<CGRect> }

struct CellFramesKey: PreferenceKey {
    static let defaultValue: [CellFrame] = []
    static func reduce(value: inout [CellFrame], nextValue: () -> [CellFrame]) { value.append(contentsOf: nextValue()) }
}

/// Alternating neutral bands behind the rows (works in light and dark mode).
struct RowBands: View {
    let cells: [CellFrame]
    var body: some View {
        GeometryReader { proxy in
            let rows = Dictionary(grouping: cells, by: \.row)
            ForEach(rows.keys.sorted(), id: \.self) { r in
                let rects = rows[r]!.map { proxy[$0.anchor] }
                let minY = rects.map(\.minY).min()!, maxY = rects.map(\.maxY).max()!
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(r % 2 == 0 ? 0.055 : 0.0))
                    .frame(width: proxy.size.width - 16, height: maxY - minY + 16)
                    .position(x: proxy.size.width / 2, y: (minY + maxY) / 2)
            }
        }
        .allowsHitTesting(false)
    }
}

struct DropTarget: Equatable { let id: PageItem.ID; let after: Bool }

/// A vertical accent line in the gap where the dragged page will be inserted.
struct InsertionLine: View {
    let cells: [CellFrame]
    let target: DropTarget?
    var body: some View {
        GeometryReader { proxy in
            if let t = target, let c = cells.first(where: { $0.id == t.id }) {
                let f = proxy[c.anchor]
                Capsule().fill(Color.accentColor)
                    .frame(width: 4, height: f.height + 8)
                    .shadow(color: Color.accentColor.opacity(0.6), radius: 4)
                    .position(x: t.after ? f.maxX + 9 : f.minX - 9, y: f.midY)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.08), value: target)
    }
}

/// Tracks which half of a page the pointer is over (left = before, right = after). Nothing moves during the drag.
struct PageDropDelegate: DropDelegate {
    let target: PageItem.ID
    let cellWidth: Double
    @Binding var dragging: PageItem.ID?
    @Binding var dropTarget: DropTarget?
    let perform: (PageItem.ID, Bool) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragging != nil }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let d = dragging, d != target else { dropTarget = nil; return DropProposal(operation: .move) }
        dropTarget = DropTarget(id: target, after: info.location.x > cellWidth / 2)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { if dropTarget?.id == target { dropTarget = nil } }
    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil; dropTarget = nil }
        guard let d = dragging, d != target else { return false }
        perform(d, info.location.x > cellWidth / 2)
        return true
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
        .accessibilityLabel(Text(symbol == "chevron.left" ? "Previous" : "Next"))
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
                    Button { model.rotate(item.id, by: 270) } label: { Image(systemName: "rotate.left").frame(minWidth: 28) }.accessibilityLabel(Text("Rotate Left"))
                        .help("Rotate Left")
                    Button { model.rotate(item.id, by: 90) } label: { Image(systemName: "rotate.right").frame(minWidth: 28) }.accessibilityLabel(Text("Rotate Right"))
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
                            Button { var n = d; n.date = nil; model.setDetails(item.id, n) } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel(Text("Clear date"))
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


/// What VoiceOver says and can do on a page of the grid: its number, whether it is included or looks blank, and the
/// actions the mouse has (include, rotate, move one place, preview).
struct PageAccessibility: ViewModifier {
    @EnvironmentObject var model: ScannerModel
    let item: PageItem
    let number: Int
    let before: PageItem.ID?
    let after: PageItem.ID?

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Page \(number)"))
            .accessibilityValue(Text(value))
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(item.included ? .isSelected : [])
            .accessibilityHint(Text("Press to include or exclude this page"))
            .accessibilityAction { model.toggle(item.id) }
            .accessibilityAction(named: Text(item.included ? "Exclude" : "Include")) { model.toggle(item.id) }
            .accessibilityAction(named: Text("Quick Look")) { model.focusID = item.id; model.quickLookID = item.id }
            .accessibilityAction(named: Text("Rotate Left")) { model.rotate(item.id, by: 270) }
            .accessibilityAction(named: Text("Rotate Right")) { model.rotate(item.id, by: 90) }
            .accessibilityAction(named: Text("Move Earlier")) { if let b = before { model.move(item.id, to: b, after: false, undo: nil) } }
            .accessibilityAction(named: Text("Move Later")) { if let a = after { model.move(item.id, to: a, after: true, undo: nil) } }
    }

    private var value: String {
        var parts = [item.included ? String(localized: "Included") : String(localized: "Excluded")]
        if item.page.isBlank { parts.append(String(localized: "Looks blank")) }
        if item.processing { parts.append(String(localized: "Finishing")) }
        return parts.joined(separator: ", ")
    }
}
