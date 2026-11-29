import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ScanCore

/// Hardware-free tests: the simulated scanner, the processing pipeline on its frames, and the model profiles.
final class AdapterTests: XCTestCase {
    func testSyntheticDuplexBatchProducesFrontAndBackFrames() throws {
        let sim = try SimulatedScanner(source: nil)
        sim.syntheticSheets = 3
        var s = ScanSettings(); s.duplex = true; s.dpi = 150; s.ocr = false
        var frames: [ScanFrame] = []
        let n = try sim.scanBatch(s) { frames.append($0) }
        XCTAssertEqual(n, 6)
        XCTAssertEqual(frames.map(\.side), [0, 1, 0, 1, 0, 1])
        XCTAssertTrue(frames.allSatisfy { $0.dpi == 150 })
    }

    func testPipelineCropsSyntheticPageAndFlagsBlankBack() throws {
        let sim = try SimulatedScanner(source: nil)
        sim.syntheticSheets = 1
        var s = ScanSettings(); s.duplex = true; s.dpi = 150; s.ocr = false; s.autoRotate = false
        var pages: [ScannedPage] = []
        try sim.scanBatch(s) { pages.append(PageProcessor.process($0, settings: s)) }
        XCTAssertEqual(pages.count, 2)
        // Letter at 150 dpi is 1275 x 1650; the crop should remove most of the grey backing.
        let front = pages[0]
        XCTAssertLessThan(front.image.width, 1275 + 60)
        XCTAssertGreaterThan(front.image.width, 1275 - 60)
        XCTAssertFalse(front.isBlank)
        XCTAssertTrue(pages[1].isBlank)
    }

    func testFolderReplayAlternatesSides() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folio-sim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var s = ScanSettings(); s.duplex = true; s.dpi = 100
        for (i, f) in SimulatedScanner.synthetic(sheets: 2, settings: s).enumerated() {
            let url = dir.appendingPathComponent(String(format: "frame-%02d.png", i))
            let d = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(d, f.image, nil); XCTAssertTrue(CGImageDestinationFinalize(d))
        }
        let sim = try SimulatedScanner(source: dir)
        var sides: [Int] = []
        try sim.scanBatch(s) { sides.append($0.side) }
        XCTAssertEqual(sides, [0, 1, 0, 1])
    }

    func testMissingSimulatorFolderThrows() {
        XCTAssertThrowsError(try SimulatedScanner(source: URL(fileURLWithPath: "/nonexistent/folio-frames")))
    }

    func testCancelStopsBatch() throws {
        let sim = try SimulatedScanner(source: nil)
        sim.syntheticSheets = 4
        var s = ScanSettings(); s.duplex = false; s.dpi = 75
        var n = 0
        try sim.scanBatch(s) { _ in n += 1; if n == 2 { sim.cancel() } }
        XCTAssertEqual(n, 2)
    }

    func testBundledProfilesDecodeAndMatch() throws {
        let profiles = ModelProfiles.load()
        XCTAssertGreaterThanOrEqual(profiles.count, 2, "profiles/ should be found from the checkout")
        XCTAssertEqual(Set(profiles.map(\.id)).count, profiles.count, "profile ids must be unique")
        let dr = ModelProfiles.match(vendor: "CANON", model: "DR-C225 II", usbID: nil, in: profiles)
        XCTAssertEqual(dr?.id, "canon/dr-c225")
        let byUSB = ModelProfiles.match(vendor: "?", model: "?", usbID: "1083:1658", in: profiles)
        XCTAssertEqual(byUSB?.id, "canon/dr-c225")
        XCTAssertNil(ModelProfiles.match(vendor: "Nobody", model: "Nothing", usbID: nil, in: profiles))
        // The most specific model name wins.
        var longer = profiles.first { $0.id == "canon/dr-c225" }!
        longer.id = "canon/dr-c225-x"; longer.match = .init(usbIDs: nil, vendor: "Canon", model: "DR-C225 X")
        XCTAssertEqual(ModelProfiles.match(vendor: "CANON", model: "DR-C225 X", usbID: nil, in: profiles + [longer])?.id, "canon/dr-c225-x")
        XCTAssertEqual(ModelProfiles.match(vendor: "CANON", model: "DR-C225", usbID: nil, in: profiles + [longer])?.id, "canon/dr-c225")
        XCTAssertFalse(profiles.contains { $0.id == "vendor/model" }, "the template must not load as a profile")
    }

    func testProfileRefinesCapabilities() {
        let caps = ScannerCapabilities(sources: [.feeder], colorModes: [.gray], resolutions: [300], maxLengthMM: 9999,
                                       connection: .usb, backend: "sane:test")
        let p = ModelProfile(id: "t/t", displayName: "T", kind: [.feeder], connection: [.usb], adapter: "sane:test",
                             match: .init(usbIDs: nil, vendor: "T", model: "T"), status: .tested, feedDirection: nil,
                             maxWidthMM: nil, maxLengthMM: 355.6, resolutions: nil, tested: nil, notes: nil)
        XCTAssertEqual(p.refine(caps).maxLengthMM, 355.6)
        XCTAssertEqual(p.refine(caps).resolutions, [300])
    }

    func testEveryProfileFileIsValidJSON() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("profiles")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "json" && !$0.path.contains("_template") } ?? []
        XCTAssertFalse(files.isEmpty)
        for f in files {
            XCTAssertNoThrow(try JSONDecoder().decode(ModelProfile.self, from: Data(contentsOf: f)), f.lastPathComponent)
        }
    }

    func testSaneBackendLabel() {
        XCTAssertEqual(ScanSession.backendLabel("libusb:033:004"), "sane:canon_dr")
        XCTAssertEqual(ScanSession.backendLabel("canon_dr:libusb:001:002"), "sane:canon_dr")
        XCTAssertEqual(ScanSession.backendLabel("epson2:net:10.0.0.2"), "sane:epson2")
    }
}
