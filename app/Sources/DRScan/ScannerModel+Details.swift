import ScanCore
import SwiftUI

// Document details for the name builder: when the file name or subfolder uses blocks such as {supplier} or
// {docdate}, the first page of every file is read in the background (Apple Intelligence on-device model plus
// rules). Nothing leaves the Mac. The user can correct the values in the page panel before saving.
extension ScannerModel {
    var needsDetails: Bool {
        scan.kind == .document && (output.naming.usesDocumentDetails || NamingToken.usesDocumentDetails(output.subfolder))
    }

    /// The page that carries the details of the file containing `id`: the first INCLUDED page of its file, because
    /// only included pages are saved and named. (A blank, unselected first page must not own the details.)
    func detailsLead(for id: PageItem.ID) -> PageItem.ID? {
        guard let page = pages.first(where: { $0.id == id })?.page else { return nil }
        let included = Set(pages.filter(\.included).map(\.page.id))
        guard let lead = OutputWriter.detailsLead(for: page.id, pages: pages.map(\.page), included: included, format: output.format) else { return nil }
        return pages.first { $0.page.id == lead }?.id
    }

    /// Details the file name needs are still being read: Save waits for them.
    var detailsPending: Bool {
        dateRead == .reading || (needsDetails && state != .scanning && (detailsBusy || nextDetailsTarget() != nil))
    }

    func scheduleDetails() {
        guard needsDetails, !detailsBusy, state != .scanning else { return }
        guard nextDetailsTarget() != nil else { return }
        detailsBusy = true
        Task { await runDetails() }
    }

    private func nextDetailsTarget() -> PageItem.ID? {
        for g in OutputWriter.groups(includedPages, format: output.format) {
            guard let lead = g.first, lead.details == nil, !detailsAttempted.contains(lead.id),
                  let item = pages.first(where: { $0.page.id == lead.id }), !item.processing else { continue }
            return item.id
        }
        return nil
    }

    private func runDetails() async {
        defer { detailsBusy = false; scheduleDetails() }
        while needsDetails, state != .scanning, let id = nextDetailsTarget(),
              let page = pages.first(where: { $0.id == id })?.page {
            detailsAttempted.insert(page.id)
            let langs = scan.ocrLanguages
            let (d, hadText): (DocDetails, Bool) = await Task.detached(priority: .utility) {
                let lines = page.text.isEmpty ? PageProcessor.readText(page.image, languages: langs) : page.text
                return (await DocAnalyzer.analyze(lines: lines), !lines.isEmpty)
            }.value
            if let i = pages.firstIndex(where: { $0.id == id }), pages[i].page.details == nil {
                pages[i].page.details = d
                // The name uses {docdate}: say what was found for the document being named, and never leave it empty.
                if id == firstDocumentLead, usesDocDate, dateRead == .idle {
                    reportDate(d, hadText: hadText, switchToDocument: false)
                }
            }
        }
    }

    /// User edit of a file's details (from the page panel). Supplier names are remembered per tax ID.
    func setDetails(_ id: PageItem.ID, _ d: DocDetails) {
        guard let lead = detailsLead(for: id), let i = pages.firstIndex(where: { $0.id == lead }) else { return }
        var d = d; d.origin = .user
        let old = pages[i].page.details
        d.numberTyped = old?.numberTyped == true || d.number != (old?.number ?? "")
        let oldSupplier = old?.supplier
        pages[i].page.details = d
        if d.supplier != oldSupplier, !d.taxID.isEmpty { SupplierMemory.remember(taxID: d.taxID, name: d.supplier) }
    }

    func redetect(_ id: PageItem.ID) {
        guard let lead = detailsLead(for: id), let i = pages.firstIndex(where: { $0.id == lead }) else { return }
        detailsAttempted.remove(pages[i].page.id)
        pages[i].page.details = nil
    }
}
