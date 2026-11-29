import AppKit
import ScanCore
import SwiftUI

/// Donations go to the maintainer's GitHub Sponsors page. The app never handles payments or credentials: every
/// donate control only opens that page in the default browser.
///
/// The link is configured in one place: `build-app.sh` writes `FOLIO_DONATION_URL` (if set) into Info.plist as
/// `FolioDonationURL`; otherwise `fallbackURL` is used. Only `https://github.com/sponsors/<username>` is accepted
/// (see `DonationLink`). While there is no valid link, every donate control stays hidden.
enum Donation {
    /// The maintainer's GitHub Sponsors page. Empty until GitHub approves the Sponsors profile.
    static let fallbackURL = ""

    static var url: URL? {
        let configured = Bundle.main.object(forInfoDictionaryKey: "FolioDonationURL") as? String
        return DonationLink.validate(configured) ?? DonationLink.validate(fallbackURL)
    }

    static var isAvailable: Bool { url != nil }

    static func open() {
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: One-time notice

    private static let shownKey = "donationNoticeShown"

    /// True once, on a launch after the link exists. Showing it marks it as shown, whatever the answer.
    @MainActor static func shouldShowNotice(_ defaults: UserDefaults = .standard) -> Bool {
        isAvailable && !defaults.bool(forKey: shownKey)
    }

    @MainActor static func markNoticeShown(_ defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: shownKey)
    }
}

/// Shows the one-time donation notice shortly after launch. Dismissing it ("Later") is final: it never comes back.
struct DonationNotice: ViewModifier {
    @State private var show = false

    func body(content: Content) -> some View {
        content
            .task {
                guard Donation.shouldShowNotice() else { return }
                try? await Task.sleep(for: .seconds(2))
                Donation.markNoticeShown()
                show = true
            }
            .alert("\(Brand.name) is free and open source", isPresented: $show) {
                Button("Sponsor on GitHub…") { Donation.open() }
                Button("Later", role: .cancel) {}
            } message: {
                Text("If \(Brand.name) is useful to you, you can support its development through GitHub Sponsors. This message is shown only once. You can always find it in the Help menu and at the bottom of the settings.")
            }
    }
}

/// Permanent, quiet entry at the bottom of the settings sidebar.
struct DonationRow: View {
    var body: some View {
        if Donation.isAvailable {
            Button {
                Donation.open()
            } label: {
                Label("Sponsor \(Brand.name) on GitHub…", systemImage: "heart")
                    .scaledFont(.callout)
            }
            .buttonStyle(.link)
            .help("Opens the maintainer's GitHub Sponsors page in your browser. \(Brand.name) never handles payments.")
        }
    }
}
