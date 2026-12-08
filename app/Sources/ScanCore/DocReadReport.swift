import Foundation

/// One detail the file name takes from the document, and what was read for it (empty: not found).
public struct DocReadItem: Equatable, Sendable {
    public var token: NamingToken
    /// What the user calls it: the field name typed in {docnumber:e-NCF}, otherwise the block's name.
    public var label: String
    public var value: String
    public var found: Bool { !value.isEmpty }
}

/// What "Read from document" reports besides the date: every block of the file name or subfolder that is read from
/// the page ({docnumber}, {supplier}, {total}…), each with its value or "not found". {docdate} is left out because
/// the date has its own line.
public enum DocReadReport {
    public static func items(pattern: String, subfolder: String, context: NamingContext) -> [DocReadItem] {
        var c = context; c.placeholders = false
        var seen = Set<String>(); var out: [DocReadItem] = []
        for segment in [pattern, subfolder] {
            for case .token(let name, let fmt) in Naming.pieces(segment) {
                guard let t = NamingToken(rawValue: name), t.isDocumentDetail, t != .docdate else { continue }
                let field = (fmt ?? "").trimmingCharacters(in: .whitespaces)
                guard seen.insert(name + ":" + field).inserted else { continue }
                let label = t == .docnumber && !field.isEmpty ? field : t.title
                out.append(DocReadItem(token: t, label: label, value: Naming.value(name, fmt, c, digits: 3)))
            }
        }
        return out
    }
}
