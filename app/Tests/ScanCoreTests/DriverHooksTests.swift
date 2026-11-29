import XCTest
@testable import ScanCore

/// The shipped build registers no driver hooks and keeps the standard feeder limit.
final class DriverHooksTests: XCTestCase {
    func testDefaultsAreEmpty() {
        XCTAssertTrue(DriverHooks.willOpenUSBScanner.isEmpty)
        XCTAssertEqual(DriverHooks.feederPageLimitInches(), 14.1, accuracy: 0.001)
    }
}
