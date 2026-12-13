import ScanCore
import SwiftUI

/// Where a preset saves: the parent folder (chosen with a button) and the subfolder structure below it, edited
/// in place with the same blocks as the file name.
struct DestinationSection: View {
    @EnvironmentObject var model: ScannerModel
    var chooseFolder: () -> Void
    @State private var editing = false
    @State private var blocks: [String] = []

    private var parentName: String { FileManager.default.displayName(atPath: model.output.folder) }
    private var parentLast: String { (model.output.folder as NSString).lastPathComponent }

    /// The parent folder already ends in the first block of the subfolder (e.g. «Facturas 2026» twice).
    private var repeatsParent: Bool { NamingTemplate.subfolderRepeatsParent(folder: model.output.folder, subfolder: model.output.subfolder) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Destination").foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label {
                    Text(verbatim: parentName).scaledFont(.callout, weight: .medium).lineLimit(1).truncationMode(.middle)
                } icon: { Image(systemName: "folder.fill").foregroundStyle(model.destinationWarning == nil ? Color.secondary : Color.orange) }
                    .help(model.output.folder)
                Spacer(minLength: 0)
                Button("Choose folder…") { chooseFolder() }
                    .controlSize(.small).fixedSize()
                    .help("Choose the folder this preset saves into. Saved with the preset.")
            }
            Text("Folder: the parent folder, chosen above.").scaledFont(.caption2).foregroundStyle(.tertiary)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label {
                    Text(verbatim: model.output.subfolder.isEmpty ? String(localized: "No subfolders") : model.subfolderPreview)
                        .scaledFont(.callout, design: .monospaced).lineLimit(2).truncationMode(.middle)
                        .foregroundStyle(model.output.subfolder.isEmpty ? .secondary : .primary)
                } icon: { Image(systemName: "folder.badge.plus").foregroundStyle(.tint) }
                    .help(model.output.subfolder.isEmpty ? "" : model.output.subfolder)
                Spacer(minLength: 0)
                if !editing {
                    Button("Edit…") { blocks = NamingTemplate.pathBlocks(model.output.subfolder); withAnimation { editing = true } }
                        .controlSize(.small).fixedSize()
                        .help("Choose the subfolders inside the folder, with blocks like the file name.")
                }
            }
            Text("Subfolders: created inside the folder, one level for each “/”.").scaledFont(.caption2).foregroundStyle(.tertiary)

            if repeatsParent {
                Label("The folder is already called “\(parentLast)”: the first subfolder repeats it, so the path has it twice.",
                      systemImage: "exclamationmark.triangle.fill").scaledFont(.caption).foregroundStyle(.orange)
            }
            if editing { editor.transition(.opacity.combined(with: .move(edge: .top))) }
            Color.clear.frame(height: 0).onChange(of: model.selectedPresetID) { _, _ in editing = false }   // a new preset has its own subfolder
        }
    }

    var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            TemplateEditor(segments: $blocks, sampleDate: model.namingDate,
                           palette: [.year, .month, .day, .date, .title, .preset],
                           documentPalette: [.docdate, .supplier, .doctype, .customer],
                           folderBlock: true, emptyText: "No subfolders: files go straight into the folder")
            HStack {
                Spacer()
                Button("Cancel") { withAnimation { editing = false } }
                Button("Done") {
                    model.output.subfolder = NamingTemplate.pathString(blocks)
                    withAnimation { editing = false }
                }.keyboardShortcut(.defaultAction)
            }.controlSize(.small)
        }
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
