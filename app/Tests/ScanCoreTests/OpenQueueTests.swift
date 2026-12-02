import XCTest
@testable import ScanCore

@MainActor
final class OpenQueueTests: XCTestCase {
    func testColdLaunchWaitsThenDeliversInOrder() {
        let q = OpenQueue()
        let a = URL(fileURLWithPath: "/tmp/a.pdf"), b = URL(fileURLWithPath: "/tmp/b.heic")
        q.open([a]); q.open([b, a])
        XCTAssertEqual(q.waiting, [a, b])
        var got: [[URL]] = []
        q.attach { got.append($0) }
        XCTAssertEqual(got, [[a, b]])
        XCTAssertTrue(q.waiting.isEmpty)
    }

    func testRunningAppDeliversImmediately() {
        let q = OpenQueue()
        var got: [[URL]] = []
        q.attach { got.append($0) }
        let c = URL(fileURLWithPath: "/tmp/c.jpg")
        q.open([c]); q.open([])
        XCTAssertEqual(got, [[c]])
    }

    func testDetachQueuesAgain() {
        let q = OpenQueue()
        q.attach { _ in XCTFail("detached") }
        q.detach()
        q.open([URL(fileURLWithPath: "/tmp/d.png")])
        XCTAssertEqual(q.waiting.count, 1)
    }

    func testImporterAcceptsDockTypes() {
        for ext in ["pdf", "jpg", "jpeg", "png", "heic", "tif", "tiff", "webp", "gif", "bmp"] {
            XCTAssertTrue(Importer.canImport(URL(fileURLWithPath: "/tmp/x.\(ext)")), ext)
        }
        for ext in ["txt", "docx", "zip"] { XCTAssertFalse(Importer.canImport(URL(fileURLWithPath: "/tmp/x.\(ext)")), ext) }
    }
}
