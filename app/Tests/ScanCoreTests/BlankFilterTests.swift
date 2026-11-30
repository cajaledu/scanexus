import XCTest
@testable import ScanCore

final class BlankFilterTests: XCTestCase {
    // Duplex batch: fronts with content, backs blank; back 4 was rescued (selected) by the user.
    let blank    = [false, true, false, true, false, true]
    let included = [true, false, true, true, true, false]

    func testContentHidesOnlyUnselectedBlanks() {
        XCTAssertEqual(BlankFilter.content.visibleIndices(isBlank: blank, included: included), [0, 2, 3, 4])
    }
    func testAllShowsEverything() {
        XCTAssertEqual(BlankFilter.all.visibleIndices(isBlank: blank, included: included), [0, 1, 2, 3, 4, 5])
    }
    func testBlankShowsOnlyBlanksIncludingRescued() {
        XCTAssertEqual(BlankFilter.blank.visibleIndices(isBlank: blank, included: included), [1, 3, 5])
    }
    func testNothingSavedIsEverHidden() {
        for f in BlankFilter.allCases where f != .blank {
            let visible = Set(f.visibleIndices(isBlank: blank, included: included))
            for i in blank.indices where included[i] { XCTAssertTrue(visible.contains(i), "\(f) hides selected page \(i)") }
        }
    }
}
