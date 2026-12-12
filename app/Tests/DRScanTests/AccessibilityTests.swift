import XCTest
@testable import DRScan
@testable import ScanCore

/// What VoiceOver is told: names that read as words, not as the raw template.
final class AccessibilityTests: XCTestCase {
    func testABlockIsSpokenAsItsTitleNotAsBraces() {
        let spoken = SegmentChip(segment: "{supplier}", selected: false).spoken
        XCTAssertFalse(spoken.contains("{"))
        XCTAssertEqual(spoken, NamingToken.supplier.title)
        XCTAssertEqual(SegmentChip(segment: "Factura {docdate:yyyy}", selected: false).spoken, "Factura \(NamingToken.docdate.title) (yyyy)")
    }

    func testEveryCornerHasItsOwnName() {
        let names = CornerEditor.cornerNames
        XCTAssertEqual(names.count, 4)
        XCTAssertEqual(Set(names).count, 4)
    }
}
