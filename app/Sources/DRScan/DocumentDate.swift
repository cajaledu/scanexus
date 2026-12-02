import ScanCore
import SwiftUI

/// The date used in the file name of THIS document (not saved in the preset; back to Today after each save).
/// Today: the scan date. From document: the date read from the page. Choose: any date picked by hand.
/// {date} and {docdate} follow the same choice, so both blocks always agree.
enum DocumentDateMode: String, CaseIterable, Identifiable {
    case today, document, custom
    var id: String { rawValue }
}

enum DateReadState: Equatable {
    case idle, reading
    case found(Date, String, monthOnly: Bool)
    case notFound(hadText: Bool)
}

extension ScannerModel {
    /// The lead page of the first file of the batch (the document the name is built for).
    var firstDocumentLead: PageItem.ID? {
        guard let lead = OutputWriter.groups(includedPages, format: output.format).first?.first else { return nil }
        return pages.first { $0.page.id == lead.id }?.id
    }

    var firstDocumentDate: Date? {
        firstDocumentLead.flatMap { id in pages.first { $0.id == id }?.page.details?.date }
    }

    /// Date for {date}, by the per-document choice.
    var namingDate: Date {
        if scan.kind == .photo && usePhotoDate { return photoDate }
        switch documentDateMode {
        case .today: return Date()
        case .custom: return customDocumentDate
        case .document: return firstDocumentDate ?? Date()
        }
    }

    /// Reads the date (and the other details) from the first document now, and reports what it found.
    func readDocumentDate() {
        guard let id = firstDocumentLead, let page = pages.first(where: { $0.id == id })?.page else { return }
        dateRead = .reading
        let langs = scan.ocrLanguages
        Task {
            let result: (DocDetails, Bool) = await Task.detached(priority: .userInitiated) {
                // Re-read the text with Vision (accurate, language correction: copes with handwriting) when the page
                // has none or very little.
                let lines = page.text.count >= 3 ? page.text : PageProcessor.readText(page.image, languages: langs)
                let d = await DocAnalyzer.analyze(lines: lines)
                return (d, !lines.isEmpty)
            }.value
            let (d, hadText) = result
            if let i = pages.firstIndex(where: { $0.id == id }) {
                var merged = pages[i].page.details ?? d
                if pages[i].page.details?.origin != .user || merged.date == nil {
                    merged.date = d.date; merged.dateText = d.dateText; merged.dateIsMonthOnly = d.dateIsMonthOnly
                }
                if pages[i].page.details == nil { merged = d }
                pages[i].page.details = merged
                detailsAttempted.insert(pages[i].page.id)
            }
            reportDate(d, hadText: hadText, switchToDocument: true)
        }
    }

    var usesDocDate: Bool {
        (output.naming.pattern + output.subfolder).contains("{\(NamingToken.docdate.rawValue)")
    }

    /// Shows what was read. No date: warn and switch to Choose (pre-set to today), so the name never has an empty
    /// date block and the user can pick the right one.
    func reportDate(_ d: DocDetails, hadText: Bool, switchToDocument: Bool) {
        if let date = d.date {
            dateRead = .found(date, d.dateText ?? "", monthOnly: d.dateIsMonthOnly ?? false)
            if switchToDocument { documentDateMode = .document }
        } else {
            dateRead = .notFound(hadText: hadText)
            if documentDateMode != .custom { customDocumentDate = Date(); documentDateMode = .custom }
        }
    }

    /// Back to the default after a save: the next document starts with today's date.
    func resetDocumentDate() {
        documentDateMode = .today; dateRead = .idle; customDocumentDate = Date()
    }
}

/// "Date of this document": Today / From document / Choose, with a Read button and what was found.
struct DocumentDateControl: View {
    @EnvironmentObject var model: ScannerModel
    var compact = false

    /// Dates in the app's language (the region's locale may be another one).
    private var appLocale: Locale { Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en") }

    var body: some View {
        content.environment(\.locale, appLocale)
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Picker("Date", selection: Binding(get: { model.documentDateMode }, set: { m in
                    // Choose starts from the date in use (e.g. the one read), so a small correction is one click.
                    if m == .custom, model.documentDateMode != .custom { model.customDocumentDate = model.namingDate }
                    model.documentDateMode = m
                    if m == .document, model.firstDocumentDate == nil { model.readDocumentDate() }
                })) {
                    Text("Today").tag(DocumentDateMode.today)
                    Text("From document").tag(DocumentDateMode.document)
                    Text("Choose").tag(DocumentDateMode.custom)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize(horizontal: !compact, vertical: false)
                if model.documentDateMode == .custom {
                    DatePicker("", selection: $model.customDocumentDate, displayedComponents: .date).labelsHidden().fixedSize()
                }
            }
            layout {
                Button {
                    model.readDocumentDate()
                } label: {
                    Label("Read from document", systemImage: "text.viewfinder")
                }
                .controlSize(.small)
                .disabled(model.firstDocumentLead == nil || model.dateRead == .reading)
                .help("Reads the text of the first page (Apple Vision, handwriting included) and looks for its date.")
                status
            }
        }
    }

    @ViewBuilder var status: some View {
        switch model.dateRead {
        case .idle:
            if model.firstDocumentLead == nil {
                Text("Scan or import a page first.").scaledFont(.caption).foregroundStyle(.secondary)
            } else if model.documentDateMode == .document, let d = model.firstDocumentDate {
                Text("Read: \(d, format: .dateTime.day().month(.wide).year())").scaledFont(.caption).foregroundStyle(.secondary)
            }
        case .reading:
            HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Reading…").scaledFont(.caption).foregroundStyle(.secondary) }
        case .found(let d, let text, let monthOnly):
            Label(monthOnly ? "Found “\(text)”: only month and year, using the 1st. Adjust it with Choose if needed."
                            : "Found “\(text)” → \(d, format: .dateTime.day().month(.wide).year())", systemImage: "checkmark.circle.fill")
                .scaledFont(.caption).foregroundStyle(monthOnly ? Color.orange : Color.green)
                .lineLimit(compact ? 2 : 3)
        case .notFound(let hadText):
            Label(hadText ? "No date found in the document. Pick it with Choose." : "No text could be read on the page. Pick the date with Choose.",
                  systemImage: "exclamationmark.triangle.fill")
                .scaledFont(.caption).foregroundStyle(.orange)
        }
    }
}
