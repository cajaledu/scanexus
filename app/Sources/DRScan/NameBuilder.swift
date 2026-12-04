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
                TemplateEditor(template: $model.output.naming, sampleDate: model.namingDate)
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
                        }.labelsHidden().frame(width: 180)
                        TextField("custom", text: $customSeparator)
                            .frame(width: 70)
                            .onSubmit { model.output.naming.separator = customSeparator }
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
                            }.labelsHidden().frame(width: 220)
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
                GridRow {
                    Text("Subfolder").foregroundStyle(.secondary)
                    TextField("none, or e.g. {year}/{month} or {supplier}/{docdate:yyyy}", text: $model.output.subfolder).frame(maxWidth: 360)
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

/// What a block drag carries: an existing block (by position) or a new block from the palette.
struct BlockDrag: Codable, Transferable {
    var from: Int?
    var add: String?
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .data) { try JSONEncoder().encode($0) } importing: { try JSONDecoder().decode(BlockDrag.self, from: $0) }
    }
}

private struct ChipFrames: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Edits a template as a row of segment chips plus a palette of blocks.
/// Drag a chip to reorder it, drag a palette block into the row to add it, drag a chip onto the palette to remove it.
struct TemplateEditor: View {
    @Binding var template: NamingTemplate
    var sampleDate: Date = Date()
    @State private var editing: Int?
    @State private var draft = ""
    @State private var frames: [Int: CGRect] = [:]
    /// Where the popover points. Fixed when it opens, so the arrows can move the block without the popover following it.
    @State private var anchor = CGRect(x: 0, y: 0, width: 1, height: 1)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FlowLayout(spacing: 6) {
                ForEach(Array(template.segments.enumerated()), id: \.offset) { index, segment in
                    if index > 0 && !template.separator.isEmpty {
                        Text(template.separator.trimmingCharacters(in: .whitespaces).isEmpty ? "␣" : template.separator.trimmingCharacters(in: .whitespaces))
                            .scaledFont(.callout, design: .monospaced).foregroundStyle(.tertiary)
                    }
                    SegmentChip(segment: editing == index ? draft : segment, selected: editing == index)
                        .background(GeometryReader { g in Color.clear.preference(key: ChipFrames.self, value: [index: g.frame(in: .named("chips"))]) })
                        .onTapGesture { open(index) }
                        .draggable(BlockDrag(from: index))
                        .dropDestination(for: BlockDrag.self) { items, loc in
                            let w = frames[index]?.width ?? 0
                            return drop(items.first, before: loc.x > w / 2 ? index + 1 : index)
                        }
                        .contextMenu {
                            Button("Edit") { open(index) }
                            Button("Move Left") { move(index, by: -1) }.disabled(index == 0)
                            Button("Move Right") { move(index, by: 1) }.disabled(index == template.segments.count - 1)
                            Divider()
                            Button("Remove", role: .destructive) { delete(index) }
                        }
                }
                Color.clear.frame(width: 36, height: 26)   // drop here to put a block last
                    .dropDestination(for: BlockDrag.self) { items, _ in drop(items.first, before: template.segments.count) }
                if template.segments.isEmpty { Text("No blocks yet — add some below").foregroundStyle(.secondary) }
            }
            .coordinateSpace(name: "chips")
            .onPreferenceChange(ChipFrames.self) { frames = $0 }
            .animation(.spring(duration: 0.3), value: template.segments)
            .popover(isPresented: Binding(get: { editing != nil }, set: { if !$0 { commit() } }),
                     attachmentAnchor: .rect(.rect(anchor)), arrowEdge: .bottom) {
                if let i = editing {
                    SegmentPopover(draft: $draft, sampleDate: sampleDate,
                                   canMoveLeft: i > 0, canMoveRight: i < template.segments.count - 1,
                                   onMove: { move(i, by: $0) }, onDelete: { delete(i) }, onDone: commit)
                }
            }
            .onChange(of: draft) { _, v in
                // Edits show in the row and in "Next save" as you make them.
                if let i = editing, template.segments.indices.contains(i), !v.trimmingCharacters(in: .whitespaces).isEmpty { template.segments[i] = v }
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Add a block — click or drag it into the name").scaledFont(.caption).foregroundStyle(.secondary)
                    FlowLayout(spacing: 6) {
                        ForEach(NamingToken.palette, id: \.self) { token in paletteButton(token) }
                        Button {
                            template.segments.append("text"); open(template.segments.count - 1)
                        } label: {
                            Label("Text", systemImage: "character.cursor.ibeam").labelStyle(.titleAndIcon).scaledFont(.callout).lineLimit(1)
                        }
                        .buttonStyle(.bordered).controlSize(.small).fixedSize()
                        .draggable(BlockDrag(add: "text"))
                        .help("Fixed text, like a prefix or a client name")
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "apple.intelligence")
                        Text("From the document — read on this Mac with Apple Intelligence")
                    }.scaledFont(.caption).foregroundStyle(.secondary)
                    FlowLayout(spacing: 6) {
                        ForEach(NamingToken.documentTokens, id: \.self) { token in paletteButton(token) }
                    }
                    if let why = DocAnalyzer.unavailableReason {
                        Text(why + " " + String(localized: "Dates and RNC are still read without it; other details stay empty until you type them."))
                            .scaledFont(.caption2).foregroundStyle(.orange)
                    }
                }
                if !template.segments.isEmpty {
                    Text("Drag a block from the name onto this area to remove it.").scaledFont(.caption2).foregroundStyle(.tertiary)
                }
            }
            .contentShape(.rect)
            .dropDestination(for: BlockDrag.self) { items, _ in
                guard let from = items.first?.from, template.segments.indices.contains(from) else { return false }
                delete(from); return true
            }
        }
    }

    func paletteButton(_ token: NamingToken) -> some View {
        Button { withAnimation(.spring(duration: 0.3)) { template.insertSegment(token.placeholder) } } label: {
            Label(token.title, systemImage: token.systemImage).labelStyle(.titleAndIcon).scaledFont(.callout).lineLimit(1)
        }
        .buttonStyle(.bordered).controlSize(.small).fixedSize()
        .draggable(BlockDrag(add: token.placeholder))
        .help(token.help)
    }

    func open(_ index: Int) {
        guard template.segments.indices.contains(index) else { return }
        if let f = frames[index] { anchor = f }
        draft = template.segments[index]; editing = index
    }
    func commit() {
        guard let i = editing, template.segments.indices.contains(i) else { editing = nil; return }
        let v = draft.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { template.segments.remove(at: i) } else { template.segments[i] = v }
        editing = nil
    }
    /// Arrow buttons: the block moves, the popover stays open where it is and follows the block's new position.
    func move(_ i: Int, by d: Int) {
        let j = i + d
        guard template.segments.indices.contains(i), template.segments.indices.contains(j) else { return }
        withAnimation(.spring(duration: 0.3)) { template.segments.swapAt(i, j) }
        if editing == i { editing = j }
    }
    func delete(_ i: Int) {
        guard template.segments.indices.contains(i) else { return }
        editing = nil; template.segments.remove(at: i)
    }
    func drop(_ item: BlockDrag?, before: Int) -> Bool {
        guard let item else { return false }
        editing = nil
        withAnimation(.spring(duration: 0.3)) {
            if let from = item.from { template.moveSegment(from: from, before: before) }
            else if let add = item.add { template.insertSegment(add, at: before) }
        }
        return true
    }
}

struct SegmentChip: View {
    var segment: String
    var selected: Bool
    var body: some View {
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
                    .labelsHidden().pickerStyle(.menu).fixedSize()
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
                    .labelsHidden().pickerStyle(.menu).fixedSize()
            }
            GridRow {
                Text("Month").foregroundStyle(.secondary)
                Picker("", selection: binding(\.monthStyle)) { ForEach(DateBlockSpec.MonthStyle.allCases, id: \.self) { Text(monthTitle($0)).tag($0) } }
                    .labelsHidden().pickerStyle(.menu).fixedSize().disabled(!spec.month)
            }
            GridRow {
                Text("Year").foregroundStyle(.secondary)
                Picker("", selection: binding(\.shortYear)) {
                    Text(Naming.date(sample, "yyyy")).tag(false); Text(Naming.date(sample, "yy")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(!spec.year)
            }
            GridRow {
                Text("Separator").foregroundStyle(.secondary)
                Picker("", selection: binding(\.separator)) { ForEach(DateBlockSpec.separators, id: \.self) { Text(Self.sepTitle($0)).tag($0) } }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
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
