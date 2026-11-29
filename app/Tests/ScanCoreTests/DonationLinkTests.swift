import XCTest
@testable import ScanCore

/// The donate controls may only ever open a GitHub Sponsors profile, and stay hidden without one.
final class DonationLinkTests: XCTestCase {
    func testAcceptsSponsorsProfile() {
        XCTAssertEqual(DonationLink.validate("https://github.com/sponsors/cajaledu")?.absoluteString, "https://github.com/sponsors/cajaledu")
        XCTAssertEqual(DonationLink.validate("  https://www.github.com/sponsors/some-user/  ")?.absoluteString, "https://github.com/sponsors/some-user")
        XCTAssertEqual(DonationLink.sponsors(username: "cajaledu")?.absoluteString, "https://github.com/sponsors/cajaledu")
    }

    func testEmptyMeansHidden() {
        XCTAssertNil(DonationLink.validate(nil))
        XCTAssertNil(DonationLink.validate(""))
        XCTAssertNil(DonationLink.validate("   "))
    }

    func testRejectsAnythingElse() {
        for bad in ["http://github.com/sponsors/cajaledu", "https://paypal.me/someone", "https://www.paypal.com/donate/?hosted_button_id=X",
                    "https://github.com/cajaledu", "https://github.com/sponsors", "https://github.com/sponsors/a/b",
                    "https://evil.example/github.com/sponsors/x", "https://github.com.evil.example/sponsors/x",
                    "https://github.com/sponsors/-bad", "https://github.com/sponsors/bad--name", "javascript:alert(1)"] {
            XCTAssertNil(DonationLink.validate(bad), bad)
        }
        XCTAssertNil(DonationLink.sponsors(username: "not valid"))
    }
}
