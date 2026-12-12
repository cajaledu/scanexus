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

    /// Reads the date and the other details from the first document now, and reports what it found.
    func readDocumentDate() {
        guard let id = firstDocumentLead, let page = pages.first(where: { $0.id == id })?.page else { return }
        dateRead = .reading
        detailsAttempted.insert(page.id)   // the background reader doesn't read the same page twice
        let langs = scan.ocrLanguages
        Task {
            let result: (DocDetails, [TextLine]) = await Task.detached(priority: .userInitiated) {
                // Re-read the text with Vision (accurate, language correction: copes with handwriting) when the page
                // has none or very little.
                let lines = page.text.count >= 3 ? page.text : PageProcessor.readText(page.image, languages: langs)
                return (await DocAnalyzer.analyze(lines: lines), lines)
            }.value
            let (d, lines) = result
            if let i = pages.firstIndex(where: { $0.id == id }) {
                pages[i].page.details = Self.merge(read: d, into: pages[i].page.details)
                // Keep the text read now, so blocks like {docnumber:e-NCF} find their field in it.
                if pages[i].page.text.isEmpty, !lines.isEmpty { pages[i].page.text = lines }
            }
            reportDate(d, hadText: !lines.isEmpty, switchToDocument: true)
        }
    }

    /// A fresh reading replaces what was detected before; values the user typed are kept, and only their empty
    /// fields are filled in.
    static func merge(read d: DocDetails, into old: DocDetails?) -> DocDetails {
        guard let old else { return d }
        let fields: [WritableKeyPath<DocDetails, String>] = [\.supplier, \.customer, \.docType, \.number, \.total, \.taxID]
        if old.origin == .user {
            var m = old
            if m.date == nil { m.date = d.date; m.dateText = d.dateText; m.dateIsMonthOnly = d.dateIsMonthOnly }
            for f in fields where m[keyPath: f].isEmpty { m[keyPath: f] = d[keyPath: f] }
            return m
        }
        var m = d
        for f in fields where m[keyPath: f].isEmpty { m[keyPath: f] = old[keyPath: f] }
        return m
    }

    /// Date = From document chosen before the scan: as soon as the first document is on the canvas (scan over, page
    /// finished), read it without waiting for a click. Only once per document; more pages added later don't change
    /// it, since the date comes from the first (top) page.
    func scheduleAutoRead() {
        guard let lead = firstDocumentLead else {
            if autoReadLead != nil { autoReadLead = nil; if dateRead != .reading { dateRead = .idle } }
            return
        }
        guard documentDateMode == .document, state != .scanning, state != .saving, lead != autoReadLead, dateRead != .reading,
              let item = pages.first(where: { $0.id == lead }), !item.processing else { return }
        autoReadLead = lead
        readDocumentDate()
    }

    /// Switching to From document. Before the scan (no page yet, or still scanning): the page is read on its own when
    /// it arrives. After the scan: the Read button is offered instead of reading behind the user's back.
    func chooseDocumentDate() {
        if firstDocumentLead == nil || state == .scanning {
            autoReadLead = nil
        } else {
            autoReadLead = firstDocumentLead
        }
        documentDateMode = .document
    }

    /// From document with nothing read yet for the page on the canvas: the Read button is the next step.
    var offersManualRead: Bool {
        documentDateMode == .document && dateRead == .idle && firstDocumentLead != nil && firstDocumentDate == nil
    }

    /// Each detail the file name takes from the first document, with what was read for it.
    var readItems: [DocReadItem] {
        guard let group = OutputWriter.groups(includedPages, format: output.format).first else { return [] }
        return DocReadReport.items(pattern: output.naming.pattern, subfolder: output.subfolder, context: namingContext.forFile(group))
    }

    /// Whether the first document has been read (so the per-detail lines mean something).
    var firstDocumentWasRead: Bool {
        switch dateRead {
        case .found, .notFound: return true
        case .reading: return false
        case .idle: return documentDateMode == .document && firstDocumentLead.flatMap { id in pages.first { $0.id == id }?.page.details } != nil
        }
    }

    var usesDocDate: Bool {
        (output.naming.pattern + output.subfolder).contains("{\(NamingToken.docdate.rawValue)")
    }

    /// Shows what was read. No date: warn, and with a single document switch to Choose (pre-set to today) so the
    /// user can pick the right one. With several files the choice stays as it is: Choose applies one date to every
    /// file, and one unreadable document must not replace the dates read from the others (that file gets the scan day).
    func reportDate(_ d: DocDetails, hadText: Bool, switchToDocument: Bool) {
        if let date = d.date {
            dateRead = .found(date, d.dateText ?? "", monthOnly: d.dateIsMonthOnly ?? false)
            if switchToDocument { documentDateMode = .document }
        } else {
            dateRead = .notFound(hadText: hadText)
            let files = OutputWriter.groups(includedPages, format: output.format).count
            if documentDateMode != .custom, files <= 1 { customDocumentDate = Date(); documentDateMode = .custom }
        }
    }

    /// Back to the default after a save: the next document starts with today's date.
    func resetDocumentDate() {
        documentDateMode = .today; dateRead = .idle; customDocumentDate = Date(); autoReadLead = nil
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
                    if m == .document, model.documentDateMode != .document { model.chooseDocumentDate() } else { model.documentDateMode = m }
                })) {
                    Text("Today").tag(DocumentDateMode.today)
                    Text("From document").tag(DocumentDateMode.document)
                    Text("Choose").tag(DocumentDateMode.custom)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize(horizontal: !compact, vertical: false)
                if model.documentDateMode == .custom {
                    DatePicker("", selection: $model.customDocumentDate, displayedComponents: .date).labelsHidden().fixedSize().accessibilityLabel(Text("Choose"))
                }
            }
            layout {
                readButton
                status
            }
            if model.firstDocumentWasRead { detailLines }
        }
    }

    @ViewBuilder var readButton: some View {
        let button = Button {
            model.readDocumentDate()
        } label: {
            Label("Read from document", systemImage: "text.viewfinder")
        }
        .controlSize(.small)
        .disabled(model.firstDocumentLead == nil || model.dateRead == .reading)
        .help("Reads the text of the first page (Apple Vision, handwriting included) and looks for its date and the other details the file name uses.")
        if model.offersManualRead { button.buttonStyle(.borderedProminent) } else { button }
    }

    /// One line per detail the name takes from the document: green with the value read, orange when it wasn't found.
    @ViewBuilder var detailLines: some View {
        let items = model.readItems
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(items, id: \.label) { item in
                    if item.found {
                        Label("\(item.label): \(item.value)", systemImage: "checkmark.circle.fill")
                            .scaledFont(.caption).foregroundStyle(Color.green)
                    } else {
                        Label("\(item.label): not found in the document", systemImage: "exclamationmark.triangle.fill")
                            .scaledFont(.caption).foregroundStyle(Color.orange)
                    }
                }
            }
            .lineLimit(compact ? 2 : 3)
        }
    }

    @ViewBuilder var status: some View {
        switch model.dateRead {
        case .idle:
            if model.firstDocumentLead == nil {
                Text("Scan or import a page first.").scaledFont(.caption).foregroundStyle(.secondary)
            } else if model.documentDateMode == .document, let d = model.firstDocumentDate {
                Text("Read: \(d, format: .dateTime.day().month(.wide).year())").scaledFont(.caption).foregroundStyle(.secondary)
            } else if model.offersManualRead {
                Text("Click Read from document to read this page.").scaledFont(.caption).foregroundStyle(.secondary)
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
