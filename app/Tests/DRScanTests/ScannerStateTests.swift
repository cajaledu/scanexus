import XCTest
@testable import DRScan
@testable import ScanCore

/// Finding the USB scanner, the status line, and stopping or quitting.
@MainActor
final class ScannerStateTests: ModelTestCase {
    func testFindsTheScannerWhenItIsPluggedInLater() async {
        let model = makeModel()
        XCTAssertEqual(model.state, .searching)
        await wait(until: { socket.attempts >= 3 })
        XCTAssertFalse(model.hasScanner)
        socket.plugIn(FakeScanner())
        await wait("the scanner", until: { model.hasScanner })
        XCTAssertEqual(model.state, .ready)
    }

    /// The search used to end when a retry came round during a save or a flatbed scan, and Scan stayed disabled
    /// until the app was relaunched.
    func testKeepsLookingForTheScannerDuringAndAfterASave() async {
        let model = makeModel()
        await wait(until: { socket.attempts >= 2 })
        model.state = .saving                       // a save is running
        let before = socket.attempts
        await wait("retries during the save", until: { socket.attempts >= before + 4 })
        XCTAssertEqual(model.state, .saving, "looking for the scanner does not touch a save in progress")
        model.state = model.idleState               // the save ends without a scanner
        XCTAssertEqual(model.state, .searching)
        socket.plugIn(FakeScanner())                // the scanner is switched on afterwards
        await wait("the scanner after the save", until: { model.hasScanner })
        XCTAssertEqual(model.state, .ready)
    }

    func testAScannerFoundDuringASaveLeavesTheSaveAlone() async {
        let model = makeModel()
        model.state = .saving
        socket.plugIn(FakeScanner())
        await wait(until: { model.hasScanner })
        XCTAssertEqual(model.state, .saving)
        XCTAssertEqual(model.idleState, .ready, "the save finds the scanner ready when it ends")
    }

    /// Without the USB scanner the status line was rewritten every 3 seconds, erasing "Saved…" and import progress.
    func testRetriesDoNotRewriteTheStatusLine() async {
        let model = makeModel()
        await wait(until: { socket.attempts >= 2 })
        model.message = "Saved Factura.pdf (3 pages)."
        let before = socket.attempts
        await wait(until: { socket.attempts >= before + 5 })
        XCTAssertEqual(model.message, "Saved Factura.pdf (3 pages).")
    }

    func testTheSearchSaysNothingWhileANetworkScannerIsSelected() async {
        let model = makeModel()
        model.sourceID = "a-network-scanner"
        model.message = "Flatbed: place the page on the glass."
        let before = socket.attempts
        await wait(until: { socket.attempts >= before + 5 })
        XCTAssertEqual(model.message, "Flatbed: place the page on the glass.")
        socket.plugIn(FakeScanner())
        await wait(until: { model.hasScanner })
        XCTAssertEqual(model.message, "Flatbed: place the page on the glass.", "finding the USB scanner is not news for a flatbed user")
    }

    func testScanningDeliversThePages() async {
        let model = makeModel()
        let scanner = FakeScanner(); scanner.frames = frames(3)
        socket.plugIn(scanner)
        await wait(until: { model.state == .ready })
        model.scanNow()
        XCTAssertEqual(model.state, .scanning)
        await wait("the batch", seconds: 30, until: { model.state == .ready && model.pages.count == 3 })
        XCTAssertNil(model.errorMessage)
    }

    func testAScanThatFindsNoPagesDoesNotLeaveScanningInTheStatusLine() async {
        let model = makeModel()
        let scanner = FakeScanner(); scanner.error = NoScanner()
        socket.plugIn(scanner)
        await wait(until: { model.state == .ready })
        model.scanNow()
        await wait(until: { model.state == .ready && model.errorMessage != nil })
        XCTAssertTrue(model.pages.isEmpty)
        XCTAssertNotEqual(model.message, String(localized: "Scanning…"))
    }

    /// Stop marks the batch being processed; it must not cut the text of pages imported or scanned afterwards.
    func testStopOnlyAffectsTheBatchThatWasStopped() async throws {
        let model = makeModel()
        model.stop()
        XCTAssertTrue(model.cancelProcessing)
        model.importImages([try imageFile()])
        XCTAssertFalse(model.cancelProcessing, "an import started after Stop reads its pages in full")
        await wait("the imported page", seconds: 30, until: { model.pages.count == 1 && !model.anyProcessing })
    }

    /// Closing waits for the scanner's queue; quitting must cancel first and never wait long.
    func testQuittingDoesNotWaitForAScannerThatIsSlowToClose() async {
        let model = makeModel()
        let scanner = FakeScanner(); scanner.closeDelay = 15
        socket.plugIn(scanner)
        await wait(until: { model.hasScanner })
        let t0 = Date()
        model.shutdown()
        XCTAssertLessThan(Date().timeIntervalSince(t0), 5)
        XCTAssertTrue(scanner.cancelled, "a batch in progress is cancelled before closing")
        XCTAssertFalse(model.hasScanner)
    }
}
