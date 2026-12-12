import Foundation
import FoundationModels

/// Facts read from a scanned document, used by the name builder ({supplier}, {docdate}, …).
/// Filled by `DocAnalyzer` (Apple Intelligence on-device model + deterministic rules) and editable by the user.
public struct DocDetails: Codable, Sendable, Equatable {
    public enum Origin: String, Codable, Sendable { case detected, user }
    public var supplier = ""
    public var customer = ""
    public var docType = ""
    public var number = ""
    public var total = ""
    /// Issuer tax ID (RNC / cédula). Used to remember supplier names the user corrects.
    public var taxID = ""
    public var date: Date?
    /// The text the date was read from (e.g. "29 de noviembre del 2026"), shown to the user.
    public var dateText: String?
    /// True when only the month and year were found (the day is set to 1).
    public var dateIsMonthOnly: Bool?
    public var origin: Origin = .detected
    /// True when the user typed the document number: it then wins over the field looked up for {docnumber:Label}.
    /// (Correcting another detail, such as the supplier, must not change the number in the file name.)
    public var numberTyped: Bool?
    /// True when the on-device model was used (false: rules only, e.g. Apple Intelligence off).
    public var usedModel = false
    public init() {}
    public var isEmpty: Bool { supplier.isEmpty && customer.isEmpty && docType.isEmpty && number.isEmpty && total.isEmpty && date == nil }
}

/// Supplier names the user typed, keyed by tax ID, so the next invoice from the same RNC is named the same way.
public enum SupplierMemory {
    static var url: URL { AppPaths.support.appendingPathComponent("suppliers.json") }
    public static func load() -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))) ?? [:]
    }
    public static func remember(taxID: String, name: String) {
        let id = taxID.filter(\.isNumber), n = name.trimmingCharacters(in: .whitespaces)
        guard id.count >= 9, !n.isEmpty else { return }
        var m = load(); m[id] = n
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? e.encode(m).write(to: url, options: .atomic)
    }
    public static func name(for taxID: String) -> String? {
        let id = taxID.filter(\.isNumber); return id.isEmpty ? nil : load()[id]
    }
}

@Generable(description: "Key details of a scanned business document.")
struct ModelDetails {
    @Guide(description: "Kind of document, in the document's language, e.g. Factura, Factura de crédito fiscal, Recibo de pago, Reporte de ventas, Carta, Contrato")
    var documentType: String
    @Guide(description: "The SELLER / issuer: the business or person that issued the document, normally printed at the top. A name, never a number. Never the customer. Empty if not printed.")
    var issuer: String
    @Guide(description: "The customer / buyer / recipient (after words like Cliente, Comprador, Razón social, Recibido de). Empty if none.")
    var customer: String
    @Guide(description: "The document (issue) date: copy EXACTLY one of the listed date candidates, or empty. Never an expiry date.")
    var date: String
    @Guide(description: "Invoice / NCF / e-CF / receipt number exactly as printed, or empty. A day of the month is not a number.")
    var number: String
    @Guide(description: "Grand total exactly as printed including decimals, or empty")
    var total: String
}

public enum DocAnalyzer {
    /// Whether the on-device Apple Intelligence model can be used now.
    public static var modelAvailable: Bool { SystemLanguageModel.default.availability == .available }

    /// Human explanation when the model can't be used (nil when it can).
    public static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled):
            return String(localized: "Apple Intelligence is turned off. Turn it on in System Settings → Apple Intelligence & Siri.", bundle: .main)
        case .unavailable(.modelNotReady):
            return String(localized: "Apple Intelligence is still downloading its model. Try again in a few minutes.", bundle: .main)
        case .unavailable(.deviceNotEligible):
            return String(localized: "This Mac doesn't support Apple Intelligence.", bundle: .main)
        default:
            return String(localized: "Apple Intelligence isn't available right now.", bundle: .main)
        }
    }

    /// Reads the details of a document from its recognized text. Never throws: falls back to rules only.
    public static func analyze(lines: [TextLine], now: Date = Date()) async -> DocDetails {
        // Vision returns lines in reading order (keeps "16 / de / nov. / del / 2026" together); keep it.
        let text = lines.map(\.text).joined(separator: "\n")
        var d = DocDetails()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return d }
        d.taxID = issuerTaxID(text)
        let dates = dateCandidates(text, now: now)
        if let best = dates.first(where: { $0.score > 0 }) { d.date = best.date; d.dateText = best.text; d.dateIsMonthOnly = best.monthOnly }

        if modelAvailable {
            let session = LanguageModelSession(instructions: """
            You read OCR text from scanned business documents (often from the Dominican Republic) and extract facts.
            Use only information present in the text; never invent. Dates are day/month/year.
            In invoices the seller (issuer) is printed at the top with its RNC; the buyer follows words like Cliente, Comprador or Razón social del comprador.
            """)
            let prompt = "Date candidates found in the text: \(dates.isEmpty ? "none" : dates.map(\.text).joined(separator: " | "))\n\nOCR text:\n\(text.prefix(6000))"
            if let m = try? await session.respond(to: prompt, generating: ModelDetails.self, options: GenerationOptions(sampling: .greedy)).content {
                d.usedModel = true
                d.docType = sentenceCase(clean(m.documentType, in: text, requirePresence: false))
                let issuer = clean(m.issuer, in: text)
                if issuer.filter(\.isLetter).count >= 3, !looksLikeAddress(issuer) { d.supplier = issuer }
                let customer = clean(m.customer, in: text)
                if customer.filter(\.isLetter).count >= 3, customer != d.supplier { d.customer = customer }
                // The model sometimes swaps seller and buyer: a name printed right after "Cliente" / "Recibido de"
                // is the customer, never the supplier.
                if !d.supplier.isEmpty, isLabelledCustomer(d.supplier, lines: lines.map(\.text)) {
                    if d.customer.isEmpty { d.customer = d.supplier }
                    d.supplier = ""
                }
                let num = clean(m.number, in: text)
                if num.filter(\.isNumber).count >= 3 { d.number = num }
                d.total = cleanAmount(clean(m.total, in: text))
                // The model only chooses among candidates; a keyword-backed candidate ("Fecha:") wins.
                if !(dates.first?.keyword ?? false), let pick = dates.first(where: { $0.text == m.date.trimmingCharacters(in: .whitespaces) && $0.score > 0 }) {
                    d.date = pick.date; d.dateText = pick.text; d.dateIsMonthOnly = pick.monthOnly
                }
            }
        }
        if !d.taxID.isEmpty, let known = SupplierMemory.name(for: d.taxID) { d.supplier = known }
        if d.docType.isEmpty { d.docType = ruleDocType(text) }
        if d.docType.count > 40 { d.docType = ruleDocType(text).isEmpty ? String(d.docType.prefix(40)) : ruleDocType(text) }
        return d
    }

    // MARK: Rules

    static func norm(_ s: String) -> String { s.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter || $0.isNumber } }

    /// Keeps a model value only when it actually appears in the text (guards against invented values).
    static func clean(_ v: String, in text: String, requirePresence: Bool = true) -> String {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,:;-")))
        guard !t.isEmpty else { return "" }
        if requirePresence, !norm(text).contains(norm(t)) { return "" }
        return t
    }

    /// Value printed next to a field name ("NCF: B0100000001", or the label alone on a line and the value on the next).
    /// Case, accents, spacing and the dots/colons of the label don't matter. Returns nil when the label isn't found.
    public static func labelledValue(_ label: String, in lines: [String]) -> String? {
        func fold(_ s: String) -> String { s.folding(options: .diacriticInsensitive, locale: nil) }
        let words = fold(label).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !words.isEmpty else { return nil }
        let gap = #"[\s.:#°º_-]*"#
        let labelPattern = words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: #"[\s.-]*"#)
        // Not inside a longer word ("e-NCF" is not "NCF"), then the label, then the value: a code with a digit in it.
        guard let find = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9-])"# + labelPattern + #"(?![A-Za-z])"# + gap + #"([A-Za-z0-9][A-Za-z0-9/_-]*)?"#,
                                                  options: [.caseInsensitive]) else { return nil }
        func code(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "-/_"))
            return t.contains(where: \.isNumber) ? t : nil
        }
        let folded = lines.map(fold)
        for (i, line) in folded.enumerated() {
            let ns = line as NSString
            for m in find.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                let r = m.range(at: 1)
                if r.location != NSNotFound, let v = code(ns.substring(with: r)) { return v }
                if r.location == NSNotFound, m.range.location + m.range.length >= ns.length, i + 1 < folded.count {
                    // Label alone at the end of its line: the value is the first word of the next line.
                    let first = folded[i + 1].split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
                    if let v = code(first) { return v }
                }
            }
        }
        return nil
    }

    static func looksLikeAddress(_ v: String) -> Bool {
        let n = " " + v.lowercased().folding(options: .diacriticInsensitive, locale: nil) + " "
        return [" autopista", " calle ", " c/", " av ", " av.", " avenida", " carretera", " carr.", " km", " esq", " sector ",
                " edif", " local ", " apto", " #", "santo domingo", " no. "].contains(where: n.contains)
    }

    /// "RECIBO DE PAGO" → "Recibo de pago" (file names read better; mixed case is kept).
    static func sentenceCase(_ v: String) -> String {
        guard v.contains(where: \.isLetter), v == v.uppercased() else { return v }
        let l = v.lowercased(); return l.prefix(1).uppercased() + l.dropFirst()
    }

    static let customerLabels = ["cliente", "comprador", "recibido de", "recibimos de", "razon social del comprador", "senor", "facturar a", "bill to", "sold to"]

    /// True when the value's line sits within two lines after a customer label.
    static func isLabelledCustomer(_ value: String, lines: [String]) -> Bool {
        let key = norm(String(value.split(separator: " ").first ?? ""))
        guard key.count >= 3 else { return false }
        for (i, l) in lines.enumerated() where norm(l).contains(key) {
            for j in max(0, i - 2)...i {
                let n = lines[j].lowercased().folding(options: .diacriticInsensitive, locale: nil)
                if customerLabels.contains(where: n.contains) { return true }
            }
        }
        return false
    }

    static func cleanAmount(_ v: String) -> String {
        let kept = v.filter { $0.isNumber || $0 == "." || $0 == "," }
        return kept.trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
    }

    /// The issuer's tax ID (RNC or cédula: 9 or 11 digits): the first "RNC" that is not the customer's.
    /// - Accepts "RNC", "R.N.C." and "RNC emisor".
    /// - The digits end at 9 or 11 (dashes allowed, spaces only in the usual groupings): a phone number or a date
    ///   printed after the RNC is not part of it.
    /// - "RNC Cliente 1…", or an RNC that follows a customer label on its own line or the two lines before
    ///   ("Cliente: ACME RNC: 1…"), belongs to the customer and is skipped. When only the customer's RNC is printed
    ///   the result is empty, never the wrong one: supplier names are remembered by this number.
    static func issuerTaxID(_ text: String) -> String {
        let digits = #"([0-9](?:-?[0-9]){10}|[0-9](?:-?[0-9]){8}|[0-9]{3} [0-9]{7} [0-9]|[0-9]{3} [0-9]{5} [0-9]|[0-9] [0-9]{2} [0-9]{5} [0-9])(?![0-9])"#
        let re = try! NSRegularExpression(pattern:
            #"(?i)(?<![A-Za-z])R\.?\s?N\.?\s?C\b\.?\s*(emisor|(?:del?\s+)?(?:cliente|comprador))?\s*[:.#]?\s*"# + digits)
        let ns = text as NSString
        var from = 0   // end of the previous RNC: a customer label before that one says nothing about this one
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            defer { from = m.range.location + m.range.length }
            let label = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1)).lowercased()
            if !label.isEmpty && label != "emisor" { continue }   // "RNC Cliente …"
            if label.isEmpty {
                let before = ns.substring(with: NSRange(location: from, length: m.range.location - from))
                    .split(separator: "\n", omittingEmptySubsequences: false).suffix(3).joined(separator: "\n")
                    .lowercased().folding(options: .diacriticInsensitive, locale: nil)
                if customerLabels.contains(where: before.contains) { continue }
            }
            let n = ns.substring(with: m.range(at: 2)).filter(\.isNumber)
            if n.count == 9 || n.count == 11 { return n }
        }
        return ""
    }

    static func ruleDocType(_ text: String) -> String {
        let n = text.lowercased()
        if n.contains("crédito fiscal") || n.contains("credito fiscal") { return "Factura de crédito fiscal" }
        if n.contains("factura") { return "Factura" }
        if n.contains("recibo") { return "Recibo" }
        if n.contains("cotizaci") { return "Cotización" }
        return ""
    }

    public struct DateCandidate: Sendable {
        public var text: String; public var date: Date; public var score: Int; public var keyword: Bool
        /// Only month and year were written ("noviembre del 2026", "nov. 2026"); the date is the 1st of the month.
        public var monthOnly = false
    }

    static let months = ["ene": 1, "feb": 2, "mar": 3, "abr": 4, "may": 5, "jun": 6, "jul": 7, "ago": 8, "sep": 9, "set": 9, "oct": 10, "nov": 11, "dic": 12,
                         "jan": 1, "apr": 4, "aug": 8, "dec": 12,
                         // Common OCR misreads of handwritten abbreviations.
                         "nor": 11, "nou": 11, "dlc": 12, "oet": 10, "seb": 9]

    /// A month as people write it: Spanish and English names and abbreviations, plus the misreads above. Whole words
    /// only, so "mayonesa", "Marlboro" or "sets" on a receipt are not months. The first three letters index `months`.
    static let monthWord = #"(?<![A-Za-zñáéíóú])(ene(?:ro)?|feb(?:rero|ruary)?|mar(?:zo|ch)?|abr(?:il)?|may(?:o)?|jun(?:io|e)?|jul(?:io|y)?|ago(?:sto)?|sep(?:t(?:iembre|ember)?)?|set(?:iembre)?|oct(?:ubre|ober)?|nov(?:iembre|ember)?|dic(?:iembre)?|jan(?:uary)?|apr(?:il)?|aug(?:ust)?|dec(?:ember)?|nor|nou|dlc|oet|seb)(?![A-Za-zñáéíóú])"#

    /// Dates printed in the text (day-first), best first. Score ≤ 0: implausible (future, expiry, before 2000).
    public static func dateCandidates(_ text: String, now: Date = Date()) -> [DateCandidate] {
        let ns = text as NSString
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let thisYear = cal.component(.year, from: now)
        /// Nil for a date that does not exist (31/11, 30/02): `Calendar` would otherwise roll it into the next month.
        func make(_ d: Int?, _ m: Int?, _ y: Int?) -> Date? {
            guard let d, let m, var y else { return nil }
            if y < 100 { y += 2000 }
            guard (1...12).contains(m), (1...31).contains(d), (1990...thisYear + 1).contains(y),
                  let date = cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) else { return nil }
            let back = cal.dateComponents([.year, .month, .day], from: date)
            return back.year == y && back.month == m && back.day == d ? date : nil
        }
        // ASCII digits only ([0-9], not \d): \d also matches full-width and other scripts' digits, which Int() cannot read.
        func int(_ m: NSTextCheckingResult, _ i: Int) -> Int? { Int(ns.substring(with: m.range(at: i))) }
        func month(_ m: NSTextCheckingResult, _ i: Int) -> Int? { months[String(ns.substring(with: m.range(at: i)).lowercased().prefix(3))] }
        let pats: [(String, (NSTextCheckingResult) -> Date?)] = [
            (#"(?<![0-9])([0-9]{1,2})[/\-.]([0-9]{1,2})[/\-.]([0-9]{4}|[0-9]{2})(?![0-9])"#, { m in make(int(m, 1), int(m, 2), int(m, 3)) }),
            (#"(?<![0-9])([0-9]{4})[/\-.]([0-9]{1,2})[/\-.]([0-9]{1,2})(?![0-9])"#, { m in make(int(m, 3), int(m, 2), int(m, 1)) }),
            // "16 de nov. del 2026", "29 nov 2026", "16 nov 26". A two-digit "year" followed by a time ("12 may 10:45") is not one.
            (#"(?i)(?<![0-9])([0-9]{1,2})\s*(?:de\s+)?"# + monthWord + #"\.?\s*(?:de|del|,)?\s*([0-9]{4}|[0-9]{2}(?!\s?[:h][0-9]))(?![0-9])"#,
             { m in make(int(m, 1), month(m, 2), int(m, 3)) }),
        ]
        var out: [(DateCandidate, Int)] = []
        var fullRanges: [NSRange] = []
        for (p, build) in pats {
            let re = try! NSRegularExpression(pattern: p)
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let date = build(m) else { continue }
                // Context: the line holding the date and the line before it.
                // Context: up to 40 characters before (labels like "Fecha:" / "Vence:") and 25 after (OCR sometimes
                // returns the label after the value).
                let start = max(0, m.range.location - 40), end = min(ns.length, m.range.location + m.range.length + 25)
                let before = ns.substring(with: NSRange(location: start, length: m.range.location - start)).lowercased()
                let after = ns.substring(with: NSRange(location: m.range.location + m.range.length, length: end - m.range.location - m.range.length)).lowercased()
                let expiry = ["venc", "válid", "valid", "hasta", "expir", "caduc"]
                var score = 1; var keyword = false
                if expiry.contains(where: before.suffix(22).contains) { score = -5 }
                else if ["fecha", "emisi", "date"].contains(where: { before.contains($0) || (after.contains($0) && !expiry.contains(where: after.contains)) }) { score = 3; keyword = true }
                if date > now.addingTimeInterval(2 * 86400) { score = min(score, -1) }
                let shown = ns.substring(with: m.range).replacingOccurrences(of: "\n", with: " ")
                out.append((DateCandidate(text: shown, date: date, score: score, keyword: keyword), m.range.location))
                fullRanges.append(m.range)
            }
        }
        // Month and year only ("de noviembre del 2026", "nov. 2026"), common on handwritten receipts. Used when no
        // full date is found; the day is the 1st. Skipped where a full date already covers the text.
        let monthYear = try! NSRegularExpression(pattern: "(?i)" + monthWord + #"\.?\s*(?:de|del|,)?\s*([0-9]{4})(?![0-9])"#)
        for m in monthYear.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard !fullRanges.contains(where: { NSIntersectionRange($0, m.range).length > 0 }),
                  let date = make(1, month(m, 1), int(m, 2)) else { continue }
            var score = 1
            if date > now.addingTimeInterval(2 * 86400) { score = -1 }
            let shown = ns.substring(with: m.range).replacingOccurrences(of: "\n", with: " ")
            out.append((DateCandidate(text: shown, date: date, score: score, keyword: false, monthOnly: true), m.range.location + 1_000_000))
        }
        // Best score first; ties keep reading order.
        return out.sorted { $0.0.score != $1.0.score ? $0.0.score > $1.0.score : $0.1 < $1.1 }.map(\.0)
    }
}
