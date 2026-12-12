import XCTest
@testable import DRScan
@testable import ScanCore

/// Work that used to disappear: edits overwritten by a late re-render, and imports discarded before they finished.
@MainActor
final class LostWorkTests: ModelTestCase {
    func testALateRerenderKeepsDetailsThatArrivedMeanwhile() async throws {
        let model = makeModel()
        model.importImages([try imageFile()])
        await wait("the page", until: { model.pages.count == 1 && !model.anyProcessing })
        let id = model.pages[0].id
        model.setDocEnhance(id, .clean)            // the re-render runs in the background
        var d = DocDetails(); d.supplier = "Colmado Test"; d.origin = .user
        model.pages[0].page.details = d            // typed while it runs
        await wait("the re-render", until: { model.pages[0].page.appliedDoc == .clean })
        XCTAssertEqual(model.pages[0].page.details?.supplier, "Colmado Test")
    }

    func testUndoAfterDiscardingWhilePagesWereBeingFinishedBringsBackFinishedPages() async throws {
        let model = makeModel()
        model.importImages([try imageFile("a.png"), try imageFile("b.png")])
        await wait("pages", until: { model.pages.count == 2 })
        model.discardBatch()
        await wait("the finish", until: { model.discarded?.pages.allSatisfy { !$0.processing } ?? false })
        model.undoDiscard()
        XCTAssertEqual(model.pages.count, 2)
        XCTAssertFalse(model.anyProcessing, "no restored page may keep spinning")
    }
}

final class FinderOrderTests: XCTestCase {
    func testScan2ComesBeforeScan10() {
        let urls = ["scan10.png", "scan2.png", "scan1.png"].map { URL(fileURLWithPath: "/x/\($0)") }
        XCTAssertEqual(urls.inFinderOrder().map(\.lastPathComponent), ["scan1.png", "scan2.png", "scan10.png"])
    }
}
