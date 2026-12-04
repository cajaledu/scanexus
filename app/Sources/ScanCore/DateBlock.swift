import Foundation

/// A date block described by choices (which parts, order, separator, month style) instead of a format code.
/// Turns into a segment like "{docdate:yyyy.MM.dd}" and reads one back, so the editor can show visual controls.
public struct DateBlockSpec: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case date, docdate, scandate }
    public enum Order: String, CaseIterable, Sendable { case ymd, dmy, mdy }
    public enum MonthStyle: String, CaseIterable, Sendable { case number, name, short }

    public var kind: Kind = .date
    public var year = true, month = true, day = true
    public var order: Order = .ymd
    public var monthStyle: MonthStyle = .number
    public var shortYear = false
    public var separator = "-"

    public static let separators: [String] = [".", "-", "_", " ", ""]

    public init(kind: Kind = .date) { self.kind = kind }

    /// The date format, e.g. "yyyy.MM.dd".
    public var format: String {
        let y = shortYear ? "yy" : "yyyy"
        let m = switch monthStyle { case .number: "MM"; case .name: "MMMM"; case .short: "MMM" }
        let parts: [(Bool, String)] = switch order {
        case .ymd: [(year, y), (month, m), (day, "dd")]
        case .dmy: [(day, "dd"), (month, m), (year, y)]
        case .mdy: [(month, m), (day, "dd"), (year, y)]
        }
        let on = parts.filter(\.0).map(\.1)
        return (on.isEmpty ? [y, m, "dd"] : on).joined(separator: separator)
    }

    public var segment: String { "{\(kind.rawValue):\(format)}" }

    /// Reads a segment that is one date block ({date:..}, {docdate:..}, {scandate:..}) or a run of
    /// {year}/{month}/{day} blocks with the same separator. Nil for anything else (free text, odd formats).
    public init?(segment: String) {
        let pieces = Naming.pieces(segment)
        if pieces.count == 1, case .token(let n, let f) = pieces[0], let k = Kind(rawValue: n) {
            guard let spec = Self.parse(format: f ?? "yyyy-MM-dd", kind: k) else { return nil }
            self = spec; return
        }
        // {year}.{month}.{day}
        var runs: [(String, String?)] = [], seps: [String] = []
        for (i, p) in pieces.enumerated() {
            if i % 2 == 0, case .token(let n, let f) = p, ["year", "month", "day"].contains(n) { runs.append((n, f)) }
            else if i % 2 == 1, case .text(let t) = p { seps.append(t) }
            else { return nil }
        }
        guard runs.count >= 2, runs.count == seps.count + 1, Set(seps).count == 1 else { return nil }
        var fmt: [String] = []
        for (n, f) in runs {
            switch n {
            case "year": fmt.append(f ?? "yyyy")
            case "month": fmt.append(f ?? "MM")
            default: fmt.append(f ?? "dd")
            }
        }
        guard fmt.allSatisfy({ !$0.contains(where: { !"yMd".contains($0) }) }),
              let spec = Self.parse(format: fmt.joined(separator: seps[0]), kind: .date) else { return nil }
        self = spec
    }

    static func parse(format rawFormat: String, kind: Kind) -> DateBlockSpec? {
        let format = Naming.normalizedFormat(rawFormat)
        var spec = DateBlockSpec(kind: kind)
        var order: [Character] = [], seps: [String] = []
        var i = format.startIndex
        var pendingSep = ""
        while i < format.endIndex {
            let ch = format[i]
            if "yMd".contains(ch) {
                var j = i; while j < format.endIndex, format[j] == ch { j = format.index(after: j) }
                let n = format.distance(from: i, to: j)
                if !order.isEmpty { seps.append(pendingSep) } else if !pendingSep.isEmpty { return nil }
                pendingSep = ""
                guard !order.contains(ch) else { return nil }
                order.append(ch)
                switch ch {
                case "y": guard n == 2 || n == 4 else { return nil }; spec.shortYear = n == 2
                case "M": switch n { case 1, 2: spec.monthStyle = .number; case 3: spec.monthStyle = .short; case 4: spec.monthStyle = .name; default: return nil }
                default: guard n == 1 || n == 2 else { return nil }
                }
                i = j
            } else if ch.isLetter || ch == "'" { return nil } else { pendingSep.append(ch); i = format.index(after: i) }
        }
        guard !order.isEmpty, pendingSep.isEmpty, Set(seps).count <= 1 else { return nil }
        spec.separator = seps.first ?? spec.separator
        spec.year = order.contains("y"); spec.month = order.contains("M"); spec.day = order.contains("d")
        let seq = String(order)
        guard let o = Order.allCases.first(where: { cand in
            let ref: String = switch cand { case .ymd: "yMd"; case .dmy: "dMy"; case .mdy: "Mdy" }
            var it = ref.makeIterator()
            return seq.allSatisfy { c in while let r = it.next() { if r == c { return true } }; return false }
        }) else { return nil }
        spec.order = o
        return spec
    }
}

extension NamingTemplate {
    /// Moves the block at `from` so it lands before the block that is at `before` now (`segments.count`: the end).
    public mutating func moveSegment(from: Int, before: Int) { segments.moveBlock(from: from, before: before) }

    /// Adds a block at `index` (clamped; the end by default).
    public mutating func insertSegment(_ s: String, at index: Int? = nil) { segments.insertBlock(s, at: index) }
}

extension NamingTemplate {
    /// A subfolder template as blocks: "{year}/{month}" → ["{year}", "/", "{month}"]. `pathString` is the exact inverse.
    public static func pathBlocks(_ path: String) -> [String] {
        var out: [String] = [], cur = "", depth = 0
        func flush() { if !cur.isEmpty { out.append(cur); cur = "" } }
        for ch in path {
            switch ch {
            case "/" where depth == 0: flush(); out.append("/")
            case "{": if depth == 0 { flush() }; depth += 1; cur.append(ch)
            case "}" where depth > 0: cur.append(ch); depth -= 1; if depth == 0 { flush() }
            default: cur.append(ch)
            }
        }
        flush()
        return out
    }
    /// True when the first subfolder block is plain text equal to the last component of the parent folder
    /// (the path would repeat it: «Facturas 2026/Facturas 2026/…»).
    public static func subfolderRepeatsParent(folder: String, subfolder: String) -> Bool {
        guard let first = pathBlocks(subfolder).first, first != "/", !first.contains("{") else { return false }
        let last = (folder as NSString).lastPathComponent
        return !last.isEmpty && first.trimmingCharacters(in: .whitespaces).lowercased() == last.lowercased()
    }

    public static func pathString(_ blocks: [String]) -> String { blocks.joined() }
}

extension Array where Element == String {
    public mutating func moveBlock(from: Int, before: Int) {
        guard indices.contains(from), (0...count).contains(before) else { return }
        let s = remove(at: from)
        insert(s, at: before > from ? before - 1 : before)
    }
    public mutating func insertBlock(_ s: String, at index: Int? = nil) {
        insert(s, at: Swift.min(Swift.max(index ?? count, 0), count))
    }
}

/// Where a dragged block would land in a row of chips, from the pointer position and the chips' frames.
public enum BlockDropIndex {
    public static func at(_ p: CGPoint, frames: [Int: CGRect], count: Int) -> Int {
        guard count > 0, !frames.isEmpty else { return 0 }
        // The row under the pointer first (smallest vertical distance), then the nearest block along it.
        func dy(_ r: CGRect) -> CGFloat { max(r.minY - p.y, 0, p.y - r.maxY) }
        func dx(_ r: CGRect) -> CGFloat { max(r.minX - p.x, 0, p.x - r.maxX) }
        let rowDy = frames.values.map(dy).min()!
        let (i, f) = frames.filter { dy($0.value) <= rowDy + 0.5 }.min { dx($0.value) < dx($1.value) }!
        return p.x > f.midX ? i + 1 : i
    }
}
