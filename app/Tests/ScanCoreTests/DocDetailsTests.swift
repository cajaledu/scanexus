import Foundation
import Testing
@testable import ScanCore

struct DocDetailsTests {
    let now = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 19))!
    func ymd(_ d: Date?) -> String { d.map { Naming.date($0, "yyyy-MM-dd") } ?? "" }

    @Test func issueDateBeatsExpiry() {
        let text = "RNC:\n130000001\nF. Vencimiento: 31/12/2027\nRuta:\n404\n6/11/2026 11:39:20 a.\nFecha:\nCliente\nPEREZ"
        let c = DocAnalyzer.dateCandidates(text, now: now)
        #expect(ymd(c.first?.date) == "2026-11-06")
        #expect(c.first?.keyword == true)
        #expect(c.contains { ymd($0.date) == "2027-12-31" && $0.score < 0 })
    }

    @Test func spanishMonthNamesAcrossLines() {
        let c = DocAnalyzer.dateCandidates("RECIBO DE PAGO\n16\nde\nnov.\ndel\n2026\nRECIBIDO DE:", now: now)
        #expect(ymd(c.first?.date) == "2026-11-16")
    }

    @Test func dayFirstShortYear() {
        #expect(ymd(DocAnalyzer.dateCandidates("FECHA: 10/11/26", now: now).first?.date) == "2026-11-10")
    }

    @Test func issuerTaxIDSkipsCustomer() {
        #expect(DocAnalyzer.issuerTaxID("RNC Cliente 130000002\nRNC: 130-00000-1") == "130000001")
        #expect(DocAnalyzer.issuerTaxID("RNC Cliente 130000002") == "")
    }

    @Test func customerLabelDetection() {
        let lines = ["Factura", "Cliente", "PEREZ", "CONSULTORIA SRL)", "Productos"]
        #expect(DocAnalyzer.isLabelledCustomer("PEREZ CONSULTORIA SRL", lines: lines))
        #expect(!DocAnalyzer.isLabelledCustomer("Factura", lines: lines))
        #expect(DocAnalyzer.looksLikeAddress("Hato Nuevo, Autopista Duarte"))
        #expect(DocAnalyzer.sentenceCase("RECIBO DE PAGO") == "Recibo de pago")
    }

    @Test func documentTokensRender() {
        var d = DocDetails(); d.supplier = "Ferreteria Ejemplo"; d.date = now; d.docType = "Factura"
        let c = NamingContext(date: now, title: "x", doc: d)
        let t = NamingTemplate(segments: ["{docdate:yyyy-MM-dd}", "{supplier}", "{docnumber}"], separator: " – ")
        #expect(t.render(c) == "2026-11-19 – Ferreteria Ejemplo")
        #expect(t.usesDocumentDetails)
        #expect(NamingTemplate.renderPath("{supplier}/{docdate:yyyy}", c) == "Ferreteria Ejemplo/2026")
        // Without details the document segments drop out.
        #expect(t.render(NamingContext(date: now)).hasPrefix("Scan "))
    }
}
