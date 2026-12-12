import ScanCore
import SwiftUI

/// Presets, shown at the top of the left sidebar (left-to-right flow: pick a preset → check its settings below →
/// scan → review in the middle → save). Click = use, double-click = use and scan.
struct PresetsSection: View {
    @EnvironmentObject var model: ScannerModel
    @State private var naming: NamingPrompt?
    /// After picking a preset the list collapses to just that preset (frees space); click it, or the chevron, to choose again.
    @State private var expanded = false

    struct NamingPrompt: Identifiable { let id = UUID(); var presetID: UUID?; var text: String }

    var body: some View {
        Section {
            ForEach(visiblePresets) { p in
                PresetCard(preset: p, selected: p.id == model.selectedPresetID, modified: p.id == model.selectedPresetID && model.isModified,
                           collapsed: !expanded && p.id == model.selectedPresetID)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { model.applyAndScan(p); withAnimation(.snappy) { expanded = false } }
                    .onTapGesture {
                        if !expanded && p.id == model.selectedPresetID {
                            withAnimation(.snappy) { expanded = true }      // show the list again
                        } else {
                            model.applyAsking(p)
                            withAnimation(.snappy) { expanded = false }     // hide the others
                        }
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAddTraits(p.id == model.selectedPresetID ? .isSelected : [])
                    .accessibilityHint("Double-click to use this preset and scan")
                    .contextMenu {
                        Button("Scan Now") { model.applyAndScan(p) }.disabled(!model.scanReady)
                        Button("Rename…") { naming = NamingPrompt(presetID: p.id, text: p.name) }
                        Menu("Icon") {
                            ForEach(Self.symbols, id: \.self) { s in Button { model.setSymbol(p.id, s) } label: { Label(s, systemImage: s) } }
                        }
                        Button("Duplicate") { model.duplicate(p.id) }
                        if p.id == model.selectedPresetID { Button("Update with Current Settings") { model.saveToSelectedPreset() } }
                        Divider()
                        Button("Move Up") { move(p.id, -1) }
                        Button("Move Down") { move(p.id, 1) }
                        Divider()
                        Button("Delete Preset", role: .destructive) { model.removePresetAsking(p.id) }
                    }
            }
            if model.isModified, let p = model.selectedPreset {
                VStack(alignment: .leading, spacing: 6) {
                    Label("“\(p.name)” has unsaved changes", systemImage: "pencil.circle.fill")
                        .scaledFont(.caption).foregroundStyle(.orange)
                    HStack(spacing: 6) {
                        Button("Save") { model.saveToSelectedPreset() }
                        Button("Save as New…") { naming = NamingPrompt(presetID: nil, text: p.name + " 2") }
                        Button("Revert") { model.revertToPreset() }
                    }
                }
            }
        } header: {
            HStack {
                SectionHeader(title: "Presets", systemImage: "square.stack.3d.up")
                Spacer()
                Button { naming = NamingPrompt(presetID: nil, text: suggestedName) } label: {
                    Label("New Preset", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("Save the settings below as a new preset")
            }
        } footer: {
            Text(expanded || model.selectedPreset == nil
                 ? "Click to use · double-click to scan · right-click for more"
                 : "Click the preset to choose another · double-click to scan").scaledFont(.caption2).foregroundStyle(.secondary)
        }
        .sheet(item: $naming) { prompt in
            PresetNameSheet(text: prompt.text, isRename: prompt.presetID != nil) { name in
                if let id = prompt.presetID { model.rename(id, to: name) } else { model.saveAsNewPreset(name: name) }
            }
            .appZoom(model.zoom)
        }
    }

    var visiblePresets: [Preset] {
        if expanded || model.selectedPreset == nil { return model.presets }
        return model.presets.filter { $0.id == model.selectedPresetID }
    }

    func move(_ id: UUID, _ d: Int) {
        guard let i = model.presets.firstIndex(where: { $0.id == id }) else { return }
        let j = i + d
        guard model.presets.indices.contains(j) else { return }
        model.movePresets(from: IndexSet(integer: i), to: d > 0 ? j + 1 : j)
    }

    var suggestedName: String { model.title.isEmpty ? (model.scan.kind == .photo ? String(localized: "Photos") : String(localized: "New preset")) : model.title }

    static let symbols = ["doc.text", "receipt", "doc.richtext", "photo.on.rectangle", "photo", "person.crop.rectangle",
                          "building.columns", "cart", "creditcard", "briefcase", "house", "heart.text.square", "graduationcap", "folder"]
}

struct PresetCard: View {
    let preset: Preset
    let selected: Bool
    let modified: Bool
    var collapsed: Bool = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: preset.symbol)
                .scaledFont(.title3).frame(width: 30, height: 30)
                .foregroundStyle(selected ? Color.white : Color.accentColor)
                .background(selected ? Color.accentColor : Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(preset.name).scaledFont(.body, weight: selected ? .semibold : .regular).lineLimit(1)
                    if modified { Circle().fill(.orange).frame(width: 6, height: 6) }
                }
                Text(preset.scan.summary).scaledFont(.caption).foregroundStyle(.secondary).lineLimit(2)
                Text("\(preset.output.format.label) → \(FileManager.default.displayName(atPath: preset.output.folder))")
                    .scaledFont(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if collapsed {
                VStack(spacing: 2) {
                    Image(systemName: "chevron.up.chevron.down").font(.body.weight(.semibold))
                    Text("Change").scaledFont(.caption2)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.top, 4)
                .help("Show all presets")
            }
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1.5))
    }
}

struct PresetNameSheet: View {
    @State var text: String
    let isRename: Bool
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isRename ? "Rename preset" : "New preset from current settings").scaledFont(.headline)
            TextField("Preset name", text: $text).textFieldStyle(.roundedBorder).frame(width: 320)
                .onSubmit { save() }
            if !isRename {
                Text("Saves both halves: how to scan (sides, colour, dpi, enhancement) and where/how to save (folder, name, format, OCR).")
                    .scaledFont(.caption).foregroundStyle(.secondary).frame(width: 320, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isRename ? "Rename" : "Create") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.padding(20)
    }
    func save() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        onSave(t); dismiss()
    }
}
