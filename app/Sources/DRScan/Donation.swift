import AppKit
import SwiftUI

/// Donations. Folio never handles payments or credentials: every donate control only opens the maintainer's
/// donation page in the default browser.
///
/// The link is configurable in one place. `build-app.sh` writes `FOLIO_DONATION_URL` (if set) into Info.plist as
/// `FolioDonationURL`; otherwise `fallbackURL` is used. While both are empty, every donate control stays hidden.
enum Donation {
    /// The maintainer's donation page (https only). Empty until the maintainer publishes one.
    static let fallbackURL = ""

    static var url: URL? {
        let configured = (Bundle.main.object(forInfoDictionaryKey: "FolioDonationURL") as? String)?
            .trimmingCharacters(in: .whitespaces)
        let raw = (configured?.isEmpty == false ? configured : nil) ?? fallbackURL
        guard let u = URL(string: raw), u.scheme == "https", u.host != nil else { return nil }
        return u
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
                Button("Donate…") { Donation.open() }
                Button("Later", role: .cancel) {}
            } message: {
                Text("If \(Brand.name) is useful to you, you can support its development with a donation. This message is shown only once. You can always find Donate in the Help menu and at the bottom of the settings.")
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
                Label("Support \(Brand.name) with a donation…", systemImage: "heart")
                    .scaledFont(.callout)
            }
            .buttonStyle(.link)
            .help("Opens the donation page in your browser. \(Brand.name) never handles payments.")
        }
    }
}
