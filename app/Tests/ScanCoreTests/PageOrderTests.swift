import XCTest
@testable import ScanCore

final class PageOrderTests: XCTestCase {
    let ids = (0..<6).map { _ in UUID() }

    func testMoveForwardAndBackAcrossRows() {
        // 1 2 3 | 4 5 6 (two rows of three): drop page 1 after page 5 -> 2 3 4 5 1 6
        XCTAssertEqual(PageOrder.moving(ids[0], to: ids[4], after: true, in: ids), [ids[1], ids[2], ids[3], ids[4], ids[0], ids[5]])
        // drop page 6 before page 2 -> 1 6 2 3 4 5
        XCTAssertEqual(PageOrder.moving(ids[5], to: ids[1], after: false, in: ids), [ids[0], ids[5], ids[1], ids[2], ids[3], ids[4]])
        // to the very end and start
        XCTAssertEqual(PageOrder.moving(ids[0], to: ids[5], after: true, in: ids)?.last, ids[0])
        XCTAssertEqual(PageOrder.moving(ids[5], to: ids[0], after: false, in: ids)?.first, ids[5])
    }

    func testNoOpAndInvalid() {
        XCTAssertNil(PageOrder.moving(ids[2], to: ids[2], after: true, in: ids))
        XCTAssertNil(PageOrder.moving(UUID(), to: ids[2], after: true, in: ids))
        // dropping a page right after its left neighbour leaves the order unchanged
        XCTAssertEqual(PageOrder.moving(ids[3], to: ids[2], after: true, in: ids), ids)
    }
}
