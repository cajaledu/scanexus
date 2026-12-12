import Foundation

// Name builder. Logic ported from ImmiFlow's NamingTemplate (Carlos's app, MIT licence) and adapted to scans:
// a template is a list of segments joined by a separator; each segment mixes literal text and {tokens};
// a segment whose tokens all resolve to nothing is dropped together with its separator.

public struct NamingTemplate: Codable, Sendable, Hashable {
    public var segments: [String]
    public var separator: String
    public var sequenceDigits: Int
    public var sequenceScope: SequenceScope

    public init(segments: [String], separator: String = " – ", sequenceDigits: Int = 3, sequenceScope: SequenceScope = .perDay) {
        self.segments = segments; self.separator = separator
        self.sequenceDigits = sequenceDigits; self.sequenceScope = sequenceScope
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        segments = try c.decodeIfPresent([String].self, forKey: .segments) ?? ["{date}", "{title}"]
        separator = try c.decodeIfPresent(String.self, forKey: .separator) ?? " – "
        sequenceDigits = try c.decodeIfPresent(Int.self, forKey: .sequenceDigits) ?? 3
        sequenceScope = try c.decodeIfPresent(SequenceScope.self, forKey: .sequenceScope) ?? .perDay
    }

    public enum SequenceScope: String, Codable, Sendable, CaseIterable, Identifiable {
        case perSave, perDay, continuous
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .perSave: String(localized: "Restart each save", bundle: .main)
            case .perDay: String(localized: "Continue through the day", bundle: .main)
            case .continuous: String(localized: "Never restart", bundle: .main)
            }
        }
        public var help: String {
            switch self {
            case .perSave: String(localized: "Every save starts at 1.", bundle: .main)
            case .perDay: String(localized: "Numbers continue across saves made the same day with this preset; tomorrow starts at 1.", bundle: .main)
            case .continuous: String(localized: "One running number for this preset forever (photo archives).", bundle: .main)
            }
        }
    }

    public var pattern: String { segments.joined(separator: separator) }
    public var usesSequence: Bool { pattern.contains("{seq") }
    /// True when the template uses blocks read from the document (Apple Intelligence).
    public var usesDocumentDetails: Bool { NamingToken.usesDocumentDetails(pattern) }

    public static let documentDefault = NamingTemplate(segments: ["{date:yyyy-MM-dd}", "{title}"], separator: " – ")
    /// ImmiFlow's classic structure.
    public static let photoDefault = NamingTemplate(segments: ["{date:yyyy.MM.dd}", "{event}", "{location}", "{source}_{seq}"],
                                                    separator: " – ", sequenceDigits: 3, sequenceScope: .perDay)

    public static let quickPresets: [(name: String, template: NamingTemplate)] = [
        (String(localized: "Date – Title", bundle: .main), documentDefault),
        (String(localized: "Title – Date", bundle: .main), NamingTemplate(segments: ["{title}", "{date:yyyy-MM-dd}"])),
        (String(localized: "Date_Title_Number", bundle: .main), NamingTemplate(segments: ["{date:yyyyMMdd}", "{title}", "{seq}"], separator: "_")),
        (String(localized: "ImmiFlow photos", bundle: .main), photoDefault),
        (String(localized: "Date + time", bundle: .main), NamingTemplate(segments: ["{date:yyyy-MM-dd}", "{time}"], separator: " ")),
    ]
}

public enum NamingToken: String, CaseIterable, Sendable {
    case date, scandate, time, year, month, day, title, event, location, source, preset, seq, pages
    // Read from the document (Apple Intelligence + rules), per file.
    case supplier, docdate, doctype, docnumber, total, customer

    public static let documentTokens: [NamingToken] = [.supplier, .docdate, .doctype, .docnumber, .total, .customer]
    public var isDocumentDetail: Bool { Self.documentTokens.contains(self) }
    public static func usesDocumentDetails(_ pattern: String) -> Bool {
        documentTokens.contains { pattern.contains("{\($0.rawValue)") }
    }

    public var placeholder: String { "{\(rawValue)}" }
    public var title: String {
        switch self {
        case .date: String(localized: "Date", bundle: .main); case .scandate: String(localized: "Scan date", bundle: .main); case .time: String(localized: "Time", bundle: .main); case .year: String(localized: "Year", bundle: .main); case .month: String(localized: "Month", bundle: .main); case .day: String(localized: "Day", bundle: .main)
        case .title: String(localized: "Title", bundle: .main); case .event: String(localized: "Event", bundle: .main); case .location: String(localized: "Location", bundle: .main); case .source: String(localized: "Source", bundle: .main)
        case .preset: String(localized: "Preset", bundle: .main); case .seq: String(localized: "Number", bundle: .main); case .pages: String(localized: "Pages", bundle: .main)
        case .supplier: String(localized: "Supplier", bundle: .main); case .docdate: String(localized: "Document date", bundle: .main)
        case .doctype: String(localized: "Document type", bundle: .main); case .docnumber: String(localized: "Document number", bundle: .main)
        case .total: String(localized: "Total", bundle: .main); case .customer: String(localized: "Customer", bundle: .main)
        }
    }
    /// Short name for ‹…› markers in previews.
    public var placeholderTitle: String {
        switch self {
        case .docdate: String(localized: "Doc. date", bundle: .main)
        case .docnumber: String(localized: "Doc. number", bundle: .main)
        case .doctype: String(localized: "Doc. type", bundle: .main)
        default: title
        }
    }
    public var help: String {
        switch self {
        case .date: String(localized: "The date chosen in Date (Today, From document or Choose; the photo date for photos). Format: {date:yyyy-MM-dd}, {date:dd-MM-yyyy}, {date:yyyyMMdd}.", bundle: .main)
        case .scandate: String(localized: "Always the day of the scan, whatever Date says. Format: {scandate:yyyy-MM-dd}.", bundle: .main)
        case .time: String(localized: "Time of the save, 143205. Format: {time:HH.mm}.", bundle: .main)
        case .year: String(localized: "Year of the chosen Date, 2026.", bundle: .main)
        case .month: String(localized: "Month of the chosen Date, 11. {month:MMMM} gives the name (noviembre).", bundle: .main)
        case .day: String(localized: "Day of the chosen Date, 17.", bundle: .main)
        case .title: String(localized: "The Title you type for this batch (remembered per preset).", bundle: .main)
        case .event: String(localized: "Same as Title (ImmiFlow's name for it).", bundle: .main)
        case .location: String(localized: "The Location field. Dropped when empty.", bundle: .main)
        case .source: String(localized: "Source label, e.g. DR-C225 or Álbum abuela.", bundle: .main)
        case .preset: String(localized: "The preset's name.", bundle: .main)
        case .seq: String(localized: "Running number, 001. {seq:4} gives 0001.", bundle: .main)
        case .pages: String(localized: "Number of pages in the file.", bundle: .main)
        case .supplier: String(localized: "Who issued the document (store, supplier), read from the page. Corrections are remembered per RNC.", bundle: .main)
        case .docdate: String(localized: "The date printed on the document. Format: {docdate:yyyy-MM-dd}; {docdate:yyyy} for a yearly folder.", bundle: .main)
        case .doctype: String(localized: "Kind of document, e.g. Factura, Recibo.", bundle: .main)
        case .docnumber: String(localized: "Invoice, NCF or receipt number. Click the block to type the field name to look for, e.g. {docnumber:NCF}.", bundle: .main)
        case .total: String(localized: "Grand total as printed.", bundle: .main)
        case .customer: String(localized: "Who the document is addressed to.", bundle: .main)
        }
    }
    public var systemImage: String {
        switch self {
        case .date, .year, .month, .day: "calendar"
        case .scandate: "calendar.badge.checkmark"
        case .time: "clock"; case .title, .event: "character.cursor.ibeam"; case .location: "mappin.and.ellipse"
        case .source: "scanner"; case .preset: "slider.horizontal.3"; case .seq: "number"; case .pages: "doc.on.doc"
        case .supplier: "storefront"; case .docdate: "calendar.badge.clock"; case .doctype: "doc.text.magnifyingglass"
        case .docnumber: "number.square"; case .total: "dollarsign.circle"; case .customer: "person"
        }
    }
    public static let palette: [NamingToken] = [.date, .scandate, .title, .seq, .time, .year, .month, .day, .location, .source, .preset, .pages]
}

public struct NamingContext: Sendable {
    public var date: Date
    public var title: String
    public var location: String
    public var source: String
    public var preset: String
    public var sequence: Int?
    public var pages: Int?
    /// Details read from the document of this file (nil: none detected / not analysed).
    public var doc: DocDetails?
    /// A date the user chose for this document: used by {docdate} instead of the date read from the page.
    public var docDateOverride: Date?
    /// The day and time of the scan/save. {scandate} and {time} always use it. Defaults to `date`.
    public var scanDate: Date
    /// True when Date is "From document": each file takes the date read from its own page (see `forFile`).
    public var dateFollowsDocument = false
    /// Recognized text of the file's pages, for {docnumber:Label}.
    public var docText: [String] = []
    /// Used for a file whose own document has no readable date (normally the scan day), so one unreadable document
    /// never imposes a date on the others and a date block is never left empty.
    public var docDateFallback: Date?
    /// Preview before any document exists: details read from a page show as ‹Supplier›, ‹Document date›… instead of vanishing.
    public var placeholders = false
    public init(date: Date = Date(), title: String = "", location: String = "", source: String = "DR-C225",
                preset: String = "", sequence: Int? = nil, pages: Int? = nil, doc: DocDetails? = nil) {
        self.date = date; self.scanDate = date; self.title = title; self.location = location; self.source = source
        self.preset = preset; self.sequence = sequence; self.pages = pages; self.doc = doc
    }
}

extension NamingContext {
    /// The context for one file: its details and text, and (Date = From document) its own date.
    public func forFile(_ group: [ScannedPage], sequence: Int? = nil) -> NamingContext {
        var c = self
        if let sequence { c.sequence = sequence }
        c.pages = group.isEmpty ? pages : group.count
        c.doc = OutputWriter.details(of: group)
        c.docText = group.flatMap { $0.text.map(\.text) }
        if dateFollowsDocument, docDateOverride == nil, let d = c.doc?.date ?? docDateFallback { c.date = d }
        return c
    }
}

extension NamingTemplate {
    /// The field name typed in a {docnumber:Label} block, if the segment has one.
    public static func docNumberLabel(in segment: String) -> String? {
        for case .token(let n, let f) in Naming.pieces(segment) where n == NamingToken.docnumber.rawValue { return f }
        return nil
    }

    /// The segment with its {docnumber} block pointing at `label` (empty label: plain {docnumber}).
    public static func settingDocNumberLabel(_ label: String, in segment: String) -> String {
        let clean = label.replacingOccurrences(of: "}", with: "").trimmingCharacters(in: .whitespaces)
        var out = ""
        for p in Naming.pieces(segment) {
            switch p {
            case .text(let t): out += t
            case .token(let n, let f):
                if n == NamingToken.docnumber.rawValue { out += clean.isEmpty ? "{docnumber}" : "{docnumber:\(clean)}" }
                else { out += "{\(n)" + (f.map { ":\($0)" } ?? "") + "}" }
            }
        }
        return out
    }
}

public enum Naming {
    /// Slashes become "-" (the same in every language; "07/12/2026" reads "07-12-2026"), control chars and ":"
    /// become spaces, "*?<>| are removed, whitespace collapses, leading/trailing spaces and dots are trimmed.
    public static func sanitize(_ value: String) -> String {
        var t = value.precomposedStringWithCanonicalMapping
        t = t.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
        t = String(t.unicodeScalars.map { ($0.value < 0x20 || $0 == ":") ? " " : Character($0) })
        for bad in ["\"", "*", "?", "<", ">", "|"] { t = t.replacingOccurrences(of: bad, with: "") }
        t = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }

    /// Longest file or folder name the app writes, in UTF-8 bytes. The file system allows 255; this leaves room for
    /// the extension and a " (12)" suffix.
    public static let maxNameBytes = 200

    /// `name` cut to `maxNameBytes` without splitting a character.
    public static func clamped(_ name: String) -> String {
        guard name.utf8.count > maxNameBytes else { return name }
        var out = ""
        for ch in name { if out.utf8.count + String(ch).utf8.count > maxNameBytes { break }; out.append(ch) }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }

    enum Piece { case text(String), token(String, String?) }
    private static let tokenRegex = try! NSRegularExpression(pattern: #"\{([a-z]+)(?::([^}]*))?\}"#)

    static func pieces(_ segment: String) -> [Piece] {
        let ns = segment as NSString
        var out: [Piece] = []; var cursor = 0
        for m in tokenRegex.matches(in: segment, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor { out.append(.text(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))) }
            let name = ns.substring(with: m.range(at: 1))
            let fmt = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : nil
            out.append(.token(name, fmt)); cursor = m.range.location + m.range.length
        }
        if cursor < ns.length { out.append(.text(ns.substring(from: cursor))) }
        return out
    }

    /// Plain words people type as a date format: {docdate:month} means MM, not DateFormatter's "m-o-n-t-h".
    public static func normalizedFormat(_ pattern: String) -> String {
        switch pattern.trimmingCharacters(in: .whitespaces).lowercased() {
        case "year", "año", "ano": return "yyyy"
        case "yearshort", "shortyear": return "yy"
        case "month", "mes": return "MM"
        case "monthname", "nombremes", "mesnombre": return "MMMM"
        case "monthshort", "shortmonth": return "MMM"
        case "day", "dia", "día": return "dd"
        default: return pattern
        }
    }

    public static func date(_ d: Date, _ pattern: String) -> String {
        let pattern = normalizedFormat(pattern)
        let f = DateFormatter()
        f.locale = Locale(identifier: Locale.current.language.languageCode?.identifier == "es" ? "es_DO" : "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian); f.dateFormat = pattern
        return f.string(from: d)
    }

    static func resolve(_ name: String, _ fmt: String?, _ c: NamingContext, digits: Int) -> String {
        if c.placeholders, let t = NamingToken(rawValue: name) {
            let noDocDate = c.docDateOverride == nil && c.doc?.date == nil
            /// ‹Doc. date (MM)›: what will fill in, and in which format, abbreviated like the editor's blocks.
            func marker(_ t: NamingToken, _ f: String?) -> String {
                "‹\(t.placeholderTitle)" + (f.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? "") + "›"
            }
            if t == .docdate, noDocDate { return marker(t, fmt ?? "yyyy-MM-dd") }
            if c.dateFollowsDocument, noDocDate, [.date, .year, .month, .day].contains(t) {
                let def = switch t { case .year: "yyyy"; case .month: "MM"; case .day: "dd"; default: "yyyy-MM-dd" }
                return marker(.docdate, fmt ?? def)
            }
            let v = value(name, fmt, c, digits: digits)
            return v.isEmpty && t.isDocumentDetail ? marker(t, t == .docnumber ? fmt : nil) : v
        }
        return value(name, fmt, c, digits: digits)
    }

    static func value(_ name: String, _ fmt: String?, _ c: NamingContext, digits: Int) -> String {
        switch NamingToken(rawValue: name) {
        case .date: return date(c.date, fmt ?? "yyyy-MM-dd")
        case .scandate: return date(c.scanDate, fmt ?? "yyyy-MM-dd")
        case .time: return date(c.scanDate, fmt ?? "HHmmss")
        case .year: return date(c.date, fmt ?? "yyyy")
        case .month: return date(c.date, fmt ?? "MM")
        case .day: return date(c.date, fmt ?? "dd")
        case .title, .event: return sanitize(c.title)
        case .location: return sanitize(c.location)
        case .source: return sanitize(c.source)
        case .preset: return sanitize(c.preset)
        case .seq:
            guard let n = c.sequence else { return "" }
            let w = max(1, min(8, Int(fmt ?? "") ?? digits))
            return String(format: "%0\(w)d", n)
        case .pages: return c.pages.map(String.init) ?? ""
        case .supplier: return sanitize(c.doc?.supplier ?? "")
        case .docdate: return (c.docDateOverride ?? c.doc?.date ?? c.docDateFallback).map { date($0, fmt ?? "yyyy-MM-dd") } ?? ""
        case .doctype: return sanitize(c.doc?.docType ?? "")
        case .docnumber:
            // A hand-typed number wins; otherwise look for the field name given in the block, then fall back.
            if c.doc?.numberTyped != true, let label = fmt?.trimmingCharacters(in: .whitespaces), !label.isEmpty,
               let v = DocAnalyzer.labelledValue(label, in: c.docText) { return sanitize(v) }
            return sanitize(c.doc?.number ?? "")
        case .total: return sanitize(c.doc?.total ?? "")
        case .customer: return sanitize(c.doc?.customer ?? "")
        case nil: return ""
        }
    }

    static func render(segment: String, _ c: NamingContext, digits: Int) -> String? {
        var out = ""; var anyToken = false; var anyValue = false
        for p in pieces(segment) {
            switch p {
            case .text(let t): out += t
            case .token(let n, let f):
                anyToken = true
                let v = resolve(n, f, c, digits: digits)
                if !v.isEmpty { anyValue = true }
                out += v
            }
        }
        if !anyToken { return segment }
        return anyValue ? out : nil
    }
}

extension NamingTemplate {
    /// Base name without extension. Never empty.
    public func render(_ c: NamingContext) -> String {
        let parts = segments.compactMap { Naming.render(segment: $0, c, digits: sequenceDigits) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let cleaned = Naming.clamped(Naming.sanitize(parts.joined(separator: separator)))
        return cleaned.isEmpty ? "Scan \(Naming.date(c.date, "yyyy-MM-dd HHmmss"))" : cleaned
    }

    /// Renders a folder path template like "{year}/{month}" (each component sanitized). A "/" starts a new folder
    /// only between blocks: one inside a block, as in {docdate:yyyy/MM}, is part of its format.
    public static func renderPath(_ template: String, _ c: NamingContext) -> String {
        var components = [""]
        for block in pathBlocks(template) {
            if block == "/" { components.append("") } else { components[components.count - 1] += block }
        }
        return components.map { comp in
            Naming.clamped(Naming.sanitize(Naming.render(segment: comp, c, digits: 3) ?? ""))
        }.filter { !$0.isEmpty }.joined(separator: "/")
    }
}
