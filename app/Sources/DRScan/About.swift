import AppKit
import SwiftUI

/// About Folio: what it is, who made it and how, licence, and an invitation to help support more scanners.
struct AboutView: View {
    @EnvironmentObject var model: ScannerModel
    var body: some View {
        VStack(spacing: 14) {
            FolioMark(size: 84 * model.zoom)
            VStack(spacing: 4) {
                Text(Brand.name).scaledFont(.title, weight: .bold)
                Text(Brand.tagline).scaledFont(.callout).foregroundStyle(.secondary)
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                    .scaledFont(.caption).foregroundStyle(.secondary)
                Text(Brand.edition).scaledFont(.caption, weight: .semibold).foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                credit("Product, design and layout", "Carlos (@cajaledu)")
                credit("Code", "Vibe coded: written with AI (Claude by Anthropic, in Claude Code), directed, reviewed and tested on real scanners by Carlos")
                credit("Scanner driver", "SANE canon_dr backend (GPL-2.0-or-later with the SANE linking exception), with \(Brand.name)'s fixes")
                credit("Licence", "MIT — free to use, change and share")
            }
            .frame(maxWidth: 440, alignment: .leading)
            Divider()
            LanguagePicker().frame(maxWidth: 440)
            Divider()
            VStack(spacing: 6) {
                Text("Tested with the Canon imageFORMULA DR-C225 II. Other scanners may work too — please try yours and tell us what happens, so \(Brand.name) can support more devices.")
                    .scaledFont(.callout).multilineTextAlignment(.center).frame(maxWidth: 440)
                Link("Report a scanner or contribute on GitHub", destination: Brand.repoURL)
                    .scaledFont(.callout, weight: .semibold)
                if let url = Donation.url {
                    Link("Sponsor \(Brand.name) on GitHub", destination: url).scaledFont(.callout)
                }
            }
        }
        .padding(26)
        .frame(width: 520 * min(model.zoom, 1.5))
    }

    func credit(_ title: LocalizedStringKey, _ value: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).textCase(.uppercase).scaledFont(.caption2, weight: .semibold).foregroundStyle(.secondary)
            Text(value).scaledFont(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum AboutWindow {
    @MainActor private static var window: NSWindow?
    @MainActor static func show(model: ScannerModel) {
        if window == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = String(localized: "About \(Brand.name)")
            w.isReleasedWhenClosed = false
            window = w
        }
        window?.contentView = NSHostingView(rootView: AboutView().environmentObject(model).appZoom(model.zoom))
        window?.setContentSize(window?.contentView?.fittingSize ?? NSSize(width: 520, height: 520))
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }
}
