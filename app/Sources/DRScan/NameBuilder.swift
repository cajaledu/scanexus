import ScanCore
import SwiftUI

/// Sheet that edits the naming template: quick patterns, chip editor, separator, numbering, live preview.
/// UI ported from ImmiFlow's NamingStep (TemplateEditor / SegmentChip / FlowLayout).
struct NameBuilderSheet: View {
    @EnvironmentObject var model: ScannerModel
    @Environment(\.dismiss) private var dismiss
    @State private var customSeparator = ""

    static let separators: [(String, String)] = [(" – ", String(localized: "Dash ( – )")), ("_", String(localized: "Underscore ( _ )")),
                                                   ("-", String(localized: "Hyphen ( - )")), (" ", String(localized: "Space")),
                                                   (".", String(localized: "Dot ( . )")), ("", String(localized: "None"))]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("File name").scaledFont(.title2, weight: .bold)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Start from").scaledFont(.caption).foregroundStyle(.secondary)
                FlowLayout(spacing: 6) {
                    ForEach(NamingTemplate.quickPresets, id: \.name) { q in
                        Button(q.name) { model.output.naming = q.template }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }

            GroupBox {
                TemplateEditor(segments: $model.output.naming.segments, separator: model.output.naming.separator, sampleDate: model.namingDate)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: { Text("Blocks — click one to edit it, mix text and blocks freely") }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Title").foregroundStyle(.secondary)
                    TextField("e.g. Reporte de ventas", text: $model.title).frame(maxWidth: 360)
                }
                GridRow {
                    Text("Separator").foregroundStyle(.secondary)
                    HStack {
                        Picker("", selection: $model.output.naming.separator) {
                            ForEach(Self.separators, id: \.0) { Text($0.1).tag($0.0) }
                            if !Self.separators.contains(where: { $0.0 == model.output.naming.separator }) {
                                Text("Custom “\(model.output.naming.separator)”").tag(model.output.naming.separator)
                            }
                        }.labelsHidden().frame(width: 180).accessibilityLabel(Text("Separator"))
                        TextField("custom", text: $customSeparator)
                            .frame(width: 70)
                            .onSubmit { model.output.naming.separator = customSeparator }
                            .onChange(of: customSeparator) { _, v in if !v.isEmpty { model.output.naming.separator = v } }
                            .help("Type any separator and press Return")
                    }
                }
                if model.output.naming.usesSequence {
                    GridRow {
                        Text("Number").foregroundStyle(.secondary)
                        HStack {
                            Stepper(String(localized: "\(model.output.naming.sequenceDigits) digits") + " (\(String(format: "%0\(model.output.naming.sequenceDigits)d", 1)))",
                                    value: $model.output.naming.sequenceDigits, in: 1...6)
                            Picker("", selection: $model.output.naming.sequenceScope) {
                                ForEach(NamingTemplate.SequenceScope.allCases) { Text($0.label).tag($0) }
                            }.labelsHidden().frame(width: 220).accessibilityLabel(Text("Number"))
                                .help(model.output.naming.sequenceScope.help)
                        }
                    }
                }
                GridRow {
                    Text("Location").foregroundStyle(.secondary)
                    TextField("optional", text: $model.location).frame(maxWidth: 360)
                }
                GridRow {
                    Text("Source").foregroundStyle(.secondary)
                    TextField("DR-C225", text: $model.output.source).frame(maxWidth: 360)
                }
            }

            if model.scan.kind == .document {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12) {
                    GridRow {
                        Text("Date").foregroundStyle(.secondary)
                        DocumentDateControl()
                    }
                }
                Text("For this document only: “Date” and “Document date” both use it. Back to Today after saving; the preset doesn't change.")
                    .scaledFont(.caption).foregroundStyle(.secondary)
            }

            GroupBox {
              VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.previewNames.prefix(4).enumerated()), id: \.offset) { _, n in
                        Text(n).scaledFont(.body, design: .monospaced).textSelection(.enabled).lineLimit(2)
                    }
                    if model.previewNames.count > 4 { Text("… \(model.previewNames.count) files").foregroundStyle(.secondary) }
                    Text("in \(model.destinationPath)").scaledFont(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                if model.includedPages.isEmpty {
                    Text("Example: nothing is scanned yet. ‹…› marks what will be read from the page; scan or import a document to see the real name.")
                        .scaledFont(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                }
              }
            } label: { Label("Next save", systemImage: "eye") }
        }
        .padding(22)
        .frame(width: 640)
        .onAppear { customSeparator = model.output.naming.separator }
    }
}

/// What is being dragged: a block of the row (by position) or a new block from the palette.
enum BlockDragSource: Equatable { case from(Int), add(String) }

private struct ChipFrames: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Drop target of the row of blocks: shows where the block lands, "+" only when a new block is added.
private struct BlockRowDrop: DropDelegate {
    let frames: [Int: CGRect], count: Int
    @Binding var drag: BlockDragSource?
    @Binding var dropIndex: Int?
    @Binding var targeted: Bool
    let perform: (BlockDragSource, Int) -> Void
    func validateDrop(info: DropInfo) -> Bool { drag != nil }
    func dropEntered(info: DropInfo) { targeted = true; dropIndex = BlockDropIndex.at(info.location, frames: frames, count: count) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        dropIndex = BlockDropIndex.at(info.location, frames: frames, count: count)
        if case .add = drag { return DropProposal(operation: .copy) }
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { targeted = false; dropIndex = nil }
    func performDrop(info: DropInfo) -> Bool {
        defer { targeted = false; dropIndex = nil; drag = nil }
        guard let d = drag else { return false }
        perform(d, BlockDropIndex.at(info.location, frames: frames, count: count)); return true
    }
}

/// Drop target of the palette: only a block taken from the row is accepted there, and it is removed.
private struct BlockRemoveDrop: DropDelegate {
    @Binding var drag: BlockDragSource?
    @Binding var targeted: Bool
    let remove: (Int) -> Void
    func validateDrop(info: DropInfo) -> Bool { if case .from = drag { return true }; return false }
    func dropEntered(info: DropInfo) { if validateDrop(info: info) { targeted = true } }
    func dropUpdated(info: DropInfo) -> DropProposal? { validateDrop(info: info) ? DropProposal(operation: .move) : DropProposal(operation: .forbidden) }
    func dropExited(info: DropInfo) { targeted = false }
    func performDrop(info: DropInfo) -> Bool {
        defer { targeted = false; drag = nil }
        guard case .from(let i) = drag else { return false }
        remove(i); return true
    }
}

/// Edits a list of blocks (the file name, or the subfolder) as a row of chips plus a palette of blocks.
/// Drag a chip to reorder it, drag a palette block into the row to add it, drag a chip onto the palette to remove it.
struct TemplateEditor: View {
    @Binding var segments: [String]
    var separator = ""                        // drawn between chips (the name's separator; none for folders)
    var sampleDate: Date = Date()
    var palette: [NamingToken] = NamingToken.palette
    var documentPalette: [NamingToken] = NamingToken.documentTokens
    var folderBlock = false                   // offers the "/" block: a new folder level
    var emptyText: LocalizedStringKey = "No blocks yet — add some below"
    @State private var editing: Int?
    @State private var draft = ""
    @State private var frames: [Int: CGRect] = [:]
    /// Where the popover points. Fixed when it opens, so the arrows can move the block without the popover following it.
    @State private var anchor = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// One identity per block, kept in step with `segments`, so a moved block slides to its new place instead of
    /// the chips changing text in place.
    @State private var ids: [UUID] = []
    @State private var drag: BlockDragSource?
    @State private var dropIndex: Int?
    @State private var rowTargeted = false
    @State private var paletteTargeted = false

    private var dragFromRow: Bool { if case .from = drag { return true }; return false }
    private static let blockProvider: () -> NSItemProvider = { NSItemProvider(object: "scanexus-block" as NSString) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row
            palettes
        }
        .onChange(of: segments) { _, _ in if ids.count != segments.count { ids = segments.map { _ in UUID() } } }
    }

    private struct Row: Identifiable { let id: UUID; let index: Int; let segment: String }
    private var rows: [Row] {
        segments.enumerated().map { i, s in
            Row(id: i < ids.count && ids.count == segments.count ? ids[i] : UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", i))!, index: i, segment: s)
        }
    }
    /// Applies a change to the blocks and their identities together.
    private func edit(_ f: (inout [String], inout [UUID]) -> Void) {
        if ids.count != segments.count { ids = segments.map { _ in UUID() } }
        f(&segments, &ids)
    }

    // MARK: Row of blocks (the drop zone for adding and reordering)

    var row: some View {
        FlowLayout(spacing: 6) {
            ForEach(rows) { r in
                let index = r.index, segment = r.segment
                if index > 0 && !separator.isEmpty {
                    Text(separator.trimmingCharacters(in: .whitespaces).isEmpty ? "␣" : separator.trimmingCharacters(in: .whitespaces))
                        .scaledFont(.callout, design: .monospaced).foregroundStyle(.tertiary)
                }
                SegmentChip(segment: editing == index ? draft : segment, selected: editing == index)
                    .background(GeometryReader { g in Color.clear.preference(key: ChipFrames.self, value: [index: g.frame(in: .named("zone"))]) })
                    .onTapGesture { open(index) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(segment == "/" ? String(localized: "New folder level") : SegmentChip(segment: segment, selected: false).spoken))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { if segment != "/" { open(index) } }
                    .accessibilityAction(named: Text("Move Left")) { move(index, by: -1) }
                    .accessibilityAction(named: Text("Move Right")) { move(index, by: 1) }
                    .accessibilityAction(named: Text("Remove")) { delete(index) }
                    .onDrag { drag = .from(index); return Self.blockProvider() } preview: { SegmentChip(segment: segment, selected: false) }
                    .contextMenu {
                        if segment != "/" { Button("Edit") { open(index) } }
                        Button("Move Left") { move(index, by: -1) }.disabled(index == 0)
                        Button("Move Right") { move(index, by: 1) }.disabled(index == segments.count - 1)
                        Divider()
                        Button("Remove", role: .destructive) { delete(index) }
                    }
            }
            if segments.isEmpty { Text(emptyText).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(rowTargeted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(rowTargeted ? Color.accentColor : Color.secondary.opacity(0.45),
                              style: StrokeStyle(lineWidth: rowTargeted ? 2 : 1, dash: rowTargeted ? [] : [5, 3]))
        }
        .coordinateSpace(name: "zone")
        .overlay { insertionLine }
        .onPreferenceChange(ChipFrames.self) { frames = $0 }
        .animation(.spring(duration: 0.3), value: segments)
        .animation(.easeOut(duration: 0.1), value: rowTargeted)
        .onDrop(of: [.text], delegate: BlockRowDrop(frames: frames, count: segments.count, drag: $drag, dropIndex: $dropIndex, targeted: $rowTargeted) { src, at in
            editing = nil
            withAnimation(.spring(duration: 0.3)) {
                switch src {
                case .from(let from): edit { segs, ids in
                    segs.moveBlock(from: from, before: at)
                    guard ids.indices.contains(from), (0...ids.count).contains(at) else { return }
                    let id = ids.remove(at: from); ids.insert(id, at: at > from ? at - 1 : at)
                }
                case .add(let s): edit { $0.insertBlock(s, at: at); $1.insert(UUID(), at: min(max(at, 0), $1.count)) }
                }
            }
        })
        .popover(isPresented: Binding(get: { editing != nil }, set: { if !$0 { commit() } }),
                 attachmentAnchor: .rect(.rect(anchor)), arrowEdge: .bottom) {
            if let i = editing {
                SegmentPopover(draft: $draft, sampleDate: sampleDate,
                               canMoveLeft: i > 0, canMoveRight: i < segments.count - 1,
                               onMove: { move(i, by: $0) }, onDelete: { delete(i) }, onDone: commit)
            }
        }
        .onChange(of: draft) { _, v in
            // Edits show in the row and in "Next save" as you make them.
            if let i = editing, segments.indices.contains(i), !v.trimmingCharacters(in: .whitespaces).isEmpty { segments[i] = v }
        }
    }

    /// The accent line between two blocks where the dragged block will land (same look as reordering scanned pages).
    @ViewBuilder var insertionLine: some View {
        if let at = dropIndex, !segments.isEmpty, drag != .from(at), drag != .from(at - 1) {
            GeometryReader { _ in
                let last = frames.keys.max() ?? 0
                if let f = frames[min(at, last)] {
                    Capsule().fill(Color.accentColor)
                        .frame(width: 4, height: f.height + 10)
                        .shadow(color: Color.accentColor.opacity(0.6), radius: 4)
                        .position(x: at > last ? f.maxX + 5 : f.minX - 5, y: f.midY)
                }
            }.allowsHitTesting(false)
        }
    }

    // MARK: Palette (the drop zone for removing)

    var palettes: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(folderBlock ? "Add a block — click or drag it into the folders; “/” starts a new folder level"
                                 : "Add a block — click or drag it into the name").scaledFont(.caption).foregroundStyle(.secondary)
                FlowLayout(spacing: 6) {
                    ForEach(palette, id: \.self) { token in paletteButton(token) }
                    if folderBlock {
                        Button { withAnimation(.spring(duration: 0.3)) { edit { $0.insertBlock("/"); $1.append(UUID()) } } } label: {
                            Label("Folder level  /", systemImage: "folder").labelStyle(.titleAndIcon).scaledFont(.callout).lineLimit(1)
                        }
                        .buttonStyle(.bordered).controlSize(.small).fixedSize()
                        .onDrag { drag = .add("/"); return Self.blockProvider() }
                        .help("Starts a new folder level: [Year] / [Month]")
                    }
                    Button {
                        edit { $0.insertBlock("text"); $1.append(UUID()) }; open(segments.count - 1)
                    } label: {
                        Label("Text", systemImage: "character.cursor.ibeam").labelStyle(.titleAndIcon).scaledFont(.callout).lineLimit(1)
                    }
                    .buttonStyle(.bordered).controlSize(.small).fixedSize()
                    .onDrag { drag = .add("text"); return Self.blockProvider() }
                    .help("Fixed text, like a prefix or a client name")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "apple.intelligence")
                    Text("From the document — read on this Mac with Apple Intelligence")
                }.scaledFont(.caption).foregroundStyle(.secondary)
                FlowLayout(spacing: 6) { ForEach(documentPalette, id: \.self) { token in paletteButton(token) } }
                if let why = DocAnalyzer.unavailableReason {
                    Text(why + " " + String(localized: "Dates and RNC are still read without it; other details stay empty until you type them."))
                        .scaledFont(.caption2).foregroundStyle(.orange)
                }
            }
            if !segments.isEmpty {
                Text("Drag a block from above onto this area to remove it.").scaledFont(.caption2).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(paletteTargeted ? Color.red.opacity(0.10) : Color.clear)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(paletteTargeted ? Color.red : (dragFromRow ? Color.red.opacity(0.45) : Color.clear),
                              style: StrokeStyle(lineWidth: paletteTargeted ? 2 : 1, dash: paletteTargeted ? [] : [5, 3]))
        }
        .overlay {
            if paletteTargeted {
                Label("Drop here to remove", systemImage: "minus.circle.fill")
                    .scaledFont(.callout, weight: .semibold).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6).background(Color.red, in: .capsule)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.1), value: paletteTargeted)
        .onDrop(of: [.text], delegate: BlockRemoveDrop(drag: $drag, targeted: $paletteTargeted) { i in delete(i) })
    }

    func paletteButton(_ token: NamingToken) -> some View {
        Button { withAnimation(.spring(duration: 0.3)) { edit { $0.insertBlock(token.placeholder); $1.append(UUID()) } } } label: {
            Label(token.title, systemImage: token.systemImage).labelStyle(.titleAndIcon).scaledFont(.callout).lineLimit(1)
        }
        .buttonStyle(.bordered).controlSize(.small).fixedSize()
        .onDrag { drag = .add(token.placeholder); return Self.blockProvider() }
        .help(token.help)
    }

    // MARK: Editing

    func open(_ index: Int) {
        guard segments.indices.contains(index), segments[index] != "/" else { return }
        if let f = frames[index] { anchor = f }
        draft = segments[index]; editing = index
    }
    func commit() {
        guard let i = editing, segments.indices.contains(i) else { editing = nil; return }
        let v = draft.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { edit { $0.remove(at: i); $1.remove(at: i) } } else { segments[i] = v }
        editing = nil
    }
    /// Arrow buttons: the block moves, the popover stays open where it is and follows the block's new position.
    func move(_ i: Int, by d: Int) {
        let j = i + d
        guard segments.indices.contains(i), segments.indices.contains(j) else { return }
        // Same spring as dragging: the two blocks glide past each other.
        withAnimation(.spring(duration: 0.3)) { edit { $0.swapAt(i, j); $1.swapAt(i, j) } }
        if editing == i { editing = j }
    }
    func delete(_ i: Int) {
        guard segments.indices.contains(i) else { return }
        editing = nil
        withAnimation(.spring(duration: 0.3)) { edit { $0.remove(at: i); $1.remove(at: i) } }
    }
}

struct SegmentChip: View {
    var segment: String
    var selected: Bool
    var body: some View {
        if segment == "/" {
            Label("/", systemImage: "folder").labelStyle(.titleAndIcon).scaledFont(.callout, weight: .semibold).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.secondary.opacity(0.14), in: .capsule)
                .help("New folder level")
        } else { chipBody }
    }

    var chipBody: some View {
        HStack(spacing: 2) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                if part.isToken, let token = NamingToken(rawValue: part.name) {
                    Label(part.format.map { "\(token.title) (\($0))" } ?? token.title, systemImage: token.systemImage)
                        .labelStyle(.titleAndIcon).scaledFont(.callout, weight: .medium).foregroundStyle(.tint)
                } else if part.isToken {
                    Text(verbatim: "{\(part.name)}").foregroundStyle(.red).scaledFont(.callout)
                } else {
                    Text(part.name).scaledFont(.callout, design: .monospaced)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(selected ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.tint.opacity(0.1)), in: .capsule)
        .overlay { Capsule().strokeBorder(.tint.opacity(selected ? 0.6 : 0.2)) }
        .contentShape(.capsule)
        .help("Click to edit")
    }
    /// The block as one phrase for VoiceOver: «Date (yyyy)», «Supplier», or the fixed text.
    var spoken: String {
        parts.map { part in
            if part.isToken, let token = NamingToken(rawValue: part.name) { return part.format.map { "\(token.title) (\($0))" } ?? token.title }
            return part.name
        }.joined(separator: " ").split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }
    struct Part { var name: String; var format: String?; var isToken: Bool }
    var parts: [Part] {
        var out: [Part] = []; var rest = Substring(segment)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            if open > rest.startIndex { out.append(Part(name: String(rest[..<open]), isToken: false)) }
            let inner = rest[rest.index(after: open)..<close]
            let p = inner.split(separator: ":", maxSplits: 1)
            out.append(Part(name: String(p.first ?? ""), format: p.count > 1 ? String(p[1]) : nil, isToken: true))
            rest = rest[rest.index(after: close)...]
        }
        if !rest.isEmpty { out.append(Part(name: String(rest), isToken: false)) }
        return out
    }
}

struct SegmentPopover: View {
    @Binding var draft: String
    var sampleDate: Date = Date()
    var canMoveLeft: Bool, canMoveRight: Bool
    var onMove: (Int) -> Void, onDelete: () -> Void, onDone: () -> Void
    @State private var showCode = false

    var isDate: Bool { DateBlockSpec(segment: draft) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Block").scaledFont(.headline)
            if isDate {
                DateBlockControls(draft: $draft, sample: sampleDate).frame(width: 320, alignment: .leading)
                DisclosureGroup("Advanced: type the text", isExpanded: $showCode) { codeField }.frame(width: 320)
            } else {
                codeField
            }
            if draft.contains("{docnumber") { docNumberField }
            if !isDate {
                FlowLayout(spacing: 4) {
                    ForEach(NamingToken.palette, id: \.self) { t in Button(t.title) { draft += t.placeholder }.controlSize(.small) }
                    Button("dd-MM-yyyy") { draft += "{date:dd-MM-yyyy}" }.controlSize(.small)
                    Button("yyyyMMdd") { draft += "{date:yyyyMMdd}" }.controlSize(.small)
                }.frame(width: 320)
            }
            HStack {
                Button { onMove(-1) } label: { Image(systemName: "arrow.left") }.disabled(!canMoveLeft).help("Move the block left")
                Button { onMove(1) } label: { Image(systemName: "arrow.right") }.disabled(!canMoveRight).help("Move the block right")
                Spacer()
                Button("Remove", role: .destructive, action: onDelete)
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
        }.padding(16)
    }

    var codeField: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Block", text: $draft).textFieldStyle(.roundedBorder).scaledFont(.body, design: .monospaced).frame(width: 320).onSubmit(onDone)
            Text("Mix text and blocks, e.g. Invoice {date:dd-MM-yyyy}. Date formats: yyyy-MM-dd, dd-MM-yyyy, yyyyMMdd, MMMM (month name).")
                .scaledFont(.caption).foregroundStyle(.secondary).frame(width: 320, alignment: .leading)
        }
    }

    var docNumberField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Field name on the invoice").scaledFont(.caption, weight: .medium)
            TextField("e.g. NCF, e-NCF, No. Factura, Conduce", text: Binding(
                get: { NamingTemplate.docNumberLabel(in: draft) ?? "" },
                set: { draft = NamingTemplate.settingDocNumberLabel($0, in: draft) }))
                .textFieldStyle(.roundedBorder).frame(width: 320)
            FlowLayout(spacing: 4) {
                ForEach(["NCF", "e-NCF", "No. Factura", "Factura No.", "Conduce"], id: \.self) { l in
                    Button(l) { draft = NamingTemplate.settingDocNumberLabel(l, in: draft) }.controlSize(.small)
                }
                Button("Automatic") { draft = NamingTemplate.settingDocNumberLabel("", in: draft) }.controlSize(.small)
            }.frame(width: 320, alignment: .leading)
            Text("Looks for this name in the recognized text and takes the value next to it. If it isn't found, the number read automatically is used.")
                .scaledFont(.caption).foregroundStyle(.secondary).frame(width: 320, alignment: .leading)
        }
    }
}

/// Pick which date, which parts, their order and separator; see the result. No format codes to learn.
struct DateBlockControls: View {
    @Binding var draft: String
    var sample: Date

    private var spec: DateBlockSpec { DateBlockSpec(segment: draft) ?? DateBlockSpec() }
    private func edit(_ f: (inout DateBlockSpec) -> Void) { var s = spec; f(&s); draft = s.segment }
    private func binding<T>(_ kp: WritableKeyPath<DateBlockSpec, T>) -> Binding<T> {
        Binding(get: { spec[keyPath: kp] }, set: { v in edit { $0[keyPath: kp] = v } })
    }
    private static func kindTitle(_ k: DateBlockSpec.Kind) -> String {
        switch k { case .date: String(localized: "Date"); case .docdate: String(localized: "Document date"); case .scandate: String(localized: "Scan date") }
    }
    private static func sepTitle(_ s: String) -> String {
        switch s { case ".": String(localized: "Dot ( . )"); case "-": String(localized: "Hyphen ( - )"); case "_": String(localized: "Underscore ( _ )")
        case " ": String(localized: "Space"); default: String(localized: "None") }
    }
    private func orderTitle(_ o: DateBlockSpec.Order) -> String {
        switch o { case .ymd: String(localized: "Year, month, day"); case .dmy: String(localized: "Day, month, year"); case .mdy: String(localized: "Month, day, year") }
    }
    private func monthTitle(_ m: DateBlockSpec.MonthStyle) -> String {
        switch m { case .number: String(localized: "Number") + " (\(Naming.date(sample, "MM")))"
        case .name: String(localized: "Name") + " (\(Naming.date(sample, "MMMM")))"
        case .short: String(localized: "Short") + " (\(Naming.date(sample, "MMM")))" }
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Date").foregroundStyle(.secondary)
                Picker("", selection: binding(\.kind)) { ForEach(DateBlockSpec.Kind.allCases, id: \.self) { Text(Self.kindTitle($0)).tag($0) } }
                    .labelsHidden().pickerStyle(.menu).fixedSize().accessibilityLabel(Text("Date"))
                    .help("Date follows the Date choice (Today, From document, Choose); Document date is the one printed on the page; Scan date is always the scan day.")
            }
            GridRow {
                Text("Show").foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    partToggle("Year", \.year); partToggle("Month", \.month); partToggle("Day", \.day)
                }
            }
            GridRow {
                Text("Order").foregroundStyle(.secondary)
                Picker("", selection: binding(\.order)) { ForEach(DateBlockSpec.Order.allCases, id: \.self) { Text(orderTitle($0)).tag($0) } }
                    .labelsHidden().pickerStyle(.menu).fixedSize().accessibilityLabel(Text("Order"))
            }
            GridRow {
                Text("Month").foregroundStyle(.secondary)
                Picker("", selection: binding(\.monthStyle)) { ForEach(DateBlockSpec.MonthStyle.allCases, id: \.self) { Text(monthTitle($0)).tag($0) } }
                    .labelsHidden().pickerStyle(.menu).fixedSize().disabled(!spec.month).accessibilityLabel(Text("Month"))
            }
            GridRow {
                Text("Year").foregroundStyle(.secondary)
                Picker("", selection: binding(\.shortYear)) {
                    Text(Naming.date(sample, "yyyy")).tag(false); Text(Naming.date(sample, "yy")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(!spec.year).accessibilityLabel(Text("Year"))
            }
            GridRow {
                Text("Separator").foregroundStyle(.secondary)
                Picker("", selection: binding(\.separator)) { ForEach(DateBlockSpec.separators, id: \.self) { Text(Self.sepTitle($0)).tag($0) } }
                    .labelsHidden().pickerStyle(.menu).fixedSize().accessibilityLabel(Text("Separator"))
            }
            GridRow {
                Text("Preview").foregroundStyle(.secondary)
                Text(Naming.date(sample, spec.format)).scaledFont(.body, weight: .semibold, design: .monospaced)
            }
        }
    }

    private func partToggle(_ title: LocalizedStringKey, _ kp: WritableKeyPath<DateBlockSpec, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { spec[keyPath: kp] }, set: { on in
            // At least one part stays on.
            edit { if !on, [$0.year, $0.month, $0.day].filter({ $0 }).count == 1 { return }; $0[keyPath: kp] = on }
        })).toggleStyle(.button).controlSize(.small)
    }
}

/// Wraps children onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    private struct Row { var items: [(index: Int, size: CGSize)] = []; var height: CGFloat = 0 }
    private func rows(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]; var x: CGFloat = 0
        for (i, s) in subviews.enumerated() {
            var size = s.sizeThatFits(.unspecified)
            if size.width > width { size = s.sizeThatFits(ProposedViewSize(width: width, height: nil)); size.width = min(size.width, width) }
            if x > 0 && x + size.width > width { rows.append(Row()); x = 0 }
            rows[rows.count - 1].items.append((i, size))
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
            x += size.width + spacing
        }
        return rows.filter { !$0.items.isEmpty }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rs = rows(subviews, width: width)
        let maxX = rs.map { r in r.items.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(r.items.count - 1, 0)) }.max() ?? 0
        let h = rs.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rs.count - 1, 0))
        return CGSize(width: min(maxX, width), height: h)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y + (row.height - item.size.height) / 2), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.height + spacing
        }
    }
}
