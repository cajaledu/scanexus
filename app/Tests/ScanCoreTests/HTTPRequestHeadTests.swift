import XCTest
@testable import ScanCore

/// The LAN server's request parser: whatever a client sends is either a valid head or a `ParseError`, never a crash.
final class HTTPRequestHeadTests: XCTestCase {
    func head(_ lines: String...) throws -> HTTPRequestHead { try HTTPRequestHead(lines.joined(separator: "\r\n")) }

    func testPlainRequest() throws {
        let h = try head("GET /files/Scan%201.pdf?x=1 HTTP/1.1", "Host: mac.local:8765", "Authorization: Basic c2NhbjpzZWNyZXQxMjM=")
        XCTAssertEqual(h.method, "GET")
        XCTAssertEqual(h.path, "/files/Scan 1.pdf")
        XCTAssertEqual(h.contentLength, 0)
        XCTAssertEqual(h.headers["host"], "mac.local:8765", "only the first colon separates name and value")
        XCTAssertEqual(h.basicCredentials, "scan:secret123")
    }

    func testContentLength() throws {
        XCTAssertEqual(try head("POST /api/scan HTTP/1.1", "Content-Length: 42").contentLength, 42)
        XCTAssertEqual(try head("POST /api/scan HTTP/1.1", "content-length:0").contentLength, 0)
    }

    /// These two requests used to stop the server, without any password.
    func testEmptyOrNegativeContentLengthIsAnErrorNotACrash() {
        XCTAssertThrowsError(try head("POST /api/scan HTTP/1.1", "Content-Length:")) { XCTAssertEqual($0 as? HTTPRequestHead.ParseError, .badContentLength) }
        XCTAssertThrowsError(try head("POST /api/scan HTTP/1.1", "Content-Length: -1")) { XCTAssertEqual($0 as? HTTPRequestHead.ParseError, .badContentLength) }
    }

    func testOtherBadContentLengths() {
        for bad in ["abc", "1 2", "+5", "1e3", "٣", "99999999999999999999999999"] {
            XCTAssertThrowsError(try head("POST / HTTP/1.1", "Content-Length: \(bad)"), bad) { XCTAssertEqual($0 as? HTTPRequestHead.ParseError, .badContentLength) }
        }
        XCTAssertThrowsError(try head("POST / HTTP/1.1", "Content-Length: \(HTTPRequestHead.maxBody + 1)")) { XCTAssertEqual($0 as? HTTPRequestHead.ParseError, .tooLarge) }
    }

    func testMalformedHeads() {
        for bad in ["", "GET", "GET /", "GET / FTP/1.0", "GET nopath HTTP/1.1", "GET /a%0d%0aSet-Cookie:x HTTP/1.1"] {
            XCTAssertThrowsError(try HTTPRequestHead(bad), bad)
        }
        XCTAssertThrowsError(try head("GET / HTTP/1.1", "no colon here"))
        XCTAssertThrowsError(try head("GET / HTTP/1.1", ": value without a name"))
    }

    func testAuthorization() throws {
        let ok = try head("GET / HTTP/1.1", "Authorization: Basic " + Data("scan:correct horse".utf8).base64EncodedString())
        XCTAssertTrue(ok.isAuthorized(user: "scan", password: "correct horse"))
        XCTAssertFalse(ok.isAuthorized(user: "scan", password: "correct horsf"))
        XCTAssertFalse(ok.isAuthorized(user: "scan", password: "correct"))
        XCTAssertFalse(try head("GET / HTTP/1.1").isAuthorized(user: "scan", password: "x"))
        XCTAssertFalse(try head("GET / HTTP/1.1", "Authorization: Basic !!!notbase64").isAuthorized(user: "scan", password: "x"))
        XCTAssertFalse(try head("GET / HTTP/1.1", "Authorization: Bearer abc").isAuthorized(user: "scan", password: "x"))
    }

    func testJSONContentType() throws {
        XCTAssertTrue(try head("POST / HTTP/1.1", "Content-Type: application/json; charset=utf-8").isJSON)
        XCTAssertFalse(try head("POST / HTTP/1.1", "Content-Type: text/plain").isJSON)
        XCTAssertFalse(try head("POST / HTTP/1.1").isJSON)
    }

    func testSafeFileNames() {
        XCTAssertTrue(HTTPRequestHead.isSafeFileName("Scan 2026-12-10 101500.pdf"))
        for bad in ["", ".hidden.pdf", "../secret.pdf", "a/b.pdf", "a\\b.pdf", "a\r\nb.pdf", "a\u{7f}.pdf"] {
            XCTAssertFalse(HTTPRequestHead.isSafeFileName(bad), bad)
        }
    }

    func testContentDispositionCannotBreakTheHeader() {
        let v = HTTPRequestHead.contentDisposition(inline: "Año \"2026\"\r\nSet-Cookie: x.pdf")
        XCTAssertFalse(v.contains("\r") || v.contains("\n"))
        XCTAssertEqual(v.components(separatedBy: "\"").count, 3, "exactly one quoted value")
        XCTAssertTrue(v.contains("filename*=UTF-8''A%C3%B1o"))
    }
}
