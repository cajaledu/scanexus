import Foundation

/// The request line and headers of an HTTP/1.1 request, parsed strictly.
///
/// Used by the LAN server (`scanexus-cli serve`). A server must never trust what a client sends: anything malformed
/// is a `ParseError` that the server answers with 400, never a crash. (An empty or negative `Content-Length` used to
/// stop the whole server, before any password was checked.)
public struct HTTPRequestHead: Equatable, Sendable {
    public enum ParseError: Error, Equatable { case malformed, badContentLength, tooLarge }

    /// Largest request body the server reads.
    public static let maxBody = 1_000_000

    public var method: String
    /// The percent-decoded path, without the query string.
    public var path: String
    /// Header values by lowercased name (the last one wins).
    public var headers: [String: String]
    /// Declared body size; 0 when there is no `Content-Length`.
    public var contentLength: Int

    /// `head` is everything before the blank line that ends the headers.
    public init(_ head: String) throws {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1."), parts[1].hasPrefix("/") else { throw ParseError.malformed }
        method = String(parts[0])
        let target = String(parts[1])
        let rawPath = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        guard let decoded = rawPath.removingPercentEncoding, !Self.hasControlCharacters(decoded) else { throw ParseError.malformed }
        path = decoded

        var h: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw ParseError.malformed }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty else { throw ParseError.malformed }
            h[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        headers = h

        if let raw = h["content-length"] {
            guard !raw.isEmpty, raw.count <= 12, raw.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(raw) else {
                throw ParseError.badContentLength
            }
            guard n <= Self.maxBody else { throw ParseError.tooLarge }
            contentLength = n
        } else {
            contentLength = 0
        }
    }

    /// "user:password" from a Basic `Authorization` header, if there is one.
    public var basicCredentials: String? {
        guard let a = headers["authorization"], a.lowercased().hasPrefix("basic "),
              let raw = Data(base64Encoded: a.dropFirst(6).trimmingCharacters(in: .whitespaces)) else { return nil }
        return String(data: raw, encoding: .utf8)
    }

    /// Whether the request carries exactly these Basic credentials (compared in constant time).
    public func isAuthorized(user: String, password: String) -> Bool {
        guard let cred = basicCredentials else { return false }
        let expected = Array("\(user):\(password)".utf8), got = Array(cred.utf8)
        guard expected.count == got.count else { return false }
        return zip(expected, got).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    public var isJSON: Bool { (headers["content-type"] ?? "").lowercased().hasPrefix("application/json") }

    static func hasControlCharacters(_ s: String) -> Bool { s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f } }

    /// A file name the server may hand out from its folder: one path component, not hidden, no control characters.
    public static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") && !hasControlCharacters(name)
    }

    /// A `Content-Disposition` value for `name` that cannot break out of the header: an ASCII fallback in quotes plus
    /// the real name percent-encoded (RFC 6266).
    public static func contentDisposition(inline name: String) -> String {
        let ascii = String(name.unicodeScalars.map { s -> Character in
            (s.value >= 0x20 && s.value < 0x7f && s != "\"" && s != "\\") ? Character(s) : "_"
        })
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? ascii
        return "inline; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"
    }
}
