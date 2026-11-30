import XCTest
@testable import ScanCore

final class DestinationCheckTests: XCTestCase {
    func testFolderStates() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("folio-dest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.appendingPathComponent("ro").path)
                try? FileManager.default.removeItem(at: base) }
        XCTAssertEqual(DestinationCheck.check(base.path), .ok)
        XCTAssertEqual(DestinationCheck.check(base.appendingPathComponent("nope").path), .missing)
        let file = base.appendingPathComponent("file.txt"); try Data().write(to: file)
        XCTAssertEqual(DestinationCheck.check(file.path), .notAFolder)
        let ro = base.appendingPathComponent("ro"); try FileManager.default.createDirectory(at: ro, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: ro.path)
        XCTAssertEqual(DestinationCheck.check(ro.path), .notWritable)
    }

    func testPresetsKeepTheirOwnFolder() throws {
        var a = OutputSettings(); a.folder = "/tmp/a"
        var b = OutputSettings(); b.folder = "/tmp/b"
        let pa = Preset(name: "A", scan: ScanSettings(), output: a), pb = Preset(name: "B", scan: ScanSettings(), output: b)
        let decoded = try JSONDecoder().decode([Preset].self, from: JSONEncoder().encode([pa, pb]))
        XCTAssertEqual(decoded.map(\.output.folder), ["/tmp/a", "/tmp/b"])
    }
}
