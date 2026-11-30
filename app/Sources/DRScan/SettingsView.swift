import AppKit
import ScanCore
import SwiftUI

/// Light / dark appearance: follow the system (default) or force one. Applied app-wide through NSApp.appearance.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }
    private static let key = "appearance"
    @MainActor static var current: AppAppearance {
        get { AppAppearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key); apply() }
    }
    @MainActor static func apply() {
        switch current {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Settings window (⌘,): the things set once, not on every scan. Scanning and Output belong to the selected preset,
/// like before; changing them marks the preset as modified, and the preset panel offers to save them.
struct SettingsView: View {
    @EnvironmentObject var model: ScannerModel
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ScanningSettings().tabItem { Label("Scanning", systemImage: "scanner") }
            OutputSettingsView().tabItem { Label("Output", systemImage: "tray.and.arrow.down") }
        }
        .frame(width: 560)
        .frame(minHeight: 460)
    }
}

/// Which preset the Scanning/Output tabs edit.
struct PresetNote: View {
    @EnvironmentObject var model: ScannerModel
    var body: some View {
        if let p = model.selectedPreset {
            Label(model.isModified ? "These settings belong to the preset “\(p.name)” (modified). Save them from the preset panel to keep them."
                                   : "These settings belong to the preset “\(p.name)”.", systemImage: "info.circle")
                .scaledFont(.caption).foregroundStyle(.secondary)
        }
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var model: ScannerModel
    @State private var appearance = AppAppearance.current
    var body: some View {
        Form {
            Picker("Appearance", selection: Binding(get: { appearance }, set: { appearance = $0; AppAppearance.current = $0 })) {
                ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            LanguagePicker()
            Toggle("Start scanning with the scanner's button", isOn: $model.startButtonEnabled)
            if Donation.isAvailable { DonationRow() }
        }
        .formStyle(.grouped)
    }
}

struct ScanningSettings: View {
    @EnvironmentObject var model: ScannerModel
    @AppStorage("blankFilterDefault") private var blankDefault: BlankFilter = .content
    var body: some View {
        Form {
            Section { PresetNote() }
            Section("Feeder") {
                Picker("Pages loaded", selection: $model.scan.feed) {
                    ForEach(FeedOrientation.allCases) { Text($0.label).tag($0) }
                }
                .help("The DR-C225 pulls pages in from the bottom. Load them top edge up (normal) and every page comes out upright without guessing.")
                Toggle("Double-feed detection", isOn: $model.scan.doubleFeedDetection)
                CalibrationRows()
            }
            Section("Blank pages") {
                Picker("Show by default", selection: Binding(get: { blankDefault }, set: { blankDefault = $0; model.blankFilter = $0 })) {
                    Text("With content").tag(BlankFilter.content)
                    Text("All").tag(BlankFilter.all)
                    Text("Blank").tag(BlankFilter.blank)
                }
                Text("“With content” hides blank pages (they stay in the batch, unselected, and are not saved). The control above the pages changes the view for this session only.")
                    .scaledFont(.caption).foregroundStyle(.secondary)
            }
            Section("Clean-up") {
                Toggle("Crop & straighten to the paper", isOn: $model.scan.autoCrop)
                Toggle(model.scan.kind == .photo ? "Rotate by faces" : "Rotate to match the text", isOn: $model.scan.autoRotate)
                if model.scan.kind == .document {
                    Toggle("Unselect blank pages", isOn: $model.scan.skipBlankPages)
                    Picker("Enhance", selection: $model.scan.docEnhance) {
                        ForEach(DocEnhance.allCases) { Text($0.label).tag($0) }
                    }
                    Text(model.scan.docEnhance.help).scaledFont(.caption).foregroundStyle(.secondary)
                } else {
                    Toggle("Auto enhance (exposure, tone, colour)", isOn: $model.scan.photo.autoFix)
                    Toggle("Restore faded colour", isOn: $model.scan.photo.restoreColor)
                    Toggle("Red-eye fix", isOn: $model.scan.photo.redEye)
                    Toggle("Reduce noise and grain", isOn: $model.scan.photo.denoise)
                    Toggle("Sharpen", isOn: $model.scan.photo.sharpen)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(model.state == .scanning)
    }
}

struct OutputSettingsView: View {
    @EnvironmentObject var model: ScannerModel
    var body: some View {
        Form {
            Section { PresetNote() }
            Section("File") {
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
                                ForEach(SettingsSidebar.languages, id: \.0) { code, name in
                                    Toggle(name, isOn: languageBinding(code))
                                }
                            }.fixedSize()
                        }
                    }
                }
            }
            Section("Where") {
                LabeledContent("Folder") {
                    Button(FileManager.default.displayName(atPath: model.output.folder)) { chooseFolder() }
                        .help(model.output.folder)
                }
                LabeledContent("Subfolder", value: model.output.subfolder.isEmpty ? String(localized: "None") : model.output.subfolder)
                if model.output.format.isPDF {
                    Toggle("Combine with an existing PDF of the same name", isOn: $model.output.appendToExistingPDF)
                        .help("On: new pages are added to the end of the PDF that already has this name. Off: a new copy is saved with a number, e.g. “name (2).pdf”. Saved with the preset.")
                }
                Toggle("Open after saving", isOn: $model.output.openAfterSave)
            }
        }
        .formStyle(.grouped)
        .disabled(model.state == .scanning)
    }

    var languageSummary: String {
        let names = SettingsSidebar.languages.filter { model.scan.ocrLanguages.contains($0.0) }.map(\.1)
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
