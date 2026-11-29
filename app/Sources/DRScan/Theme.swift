import AppKit
import SwiftUI

// Folio look & accessibility zoom.
// macOS has no Dynamic Type, so Folio scales its own text and controls: View → Zoom In (⌘+), Zoom Out (⌘−),
// Actual Size (⌘0), like a web page. Every text style in the app goes through `scaledFont`.

enum Brand {
    /// Public app name ("Scanexus"). One place to change it: FOLIO_APP_NAME when running
    /// build-app.sh (written to Info.plist as CFBundleDisplayName). Every UI string uses this value, never a literal.
    static let defaultName = "Scanexus"
    /// Which build this is, shown in About so different copies can't be confused. `FOLIO_EDITION` at build time;
    /// empty means the public edition.
    static var edition: String {
        let e = (Bundle.main.object(forInfoDictionaryKey: "FolioEdition") as? String) ?? ""
        return e.isEmpty ? String(localized: "Public edition") : e
    }
    static var name: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? defaultName
    }
    static var tagline: String { String(localized: "Native document and photo scanning for Mac") }
    static let accent = Color(red: 0.13, green: 0.42, blue: 0.86)      // ink blue
    static let accent2 = Color(red: 0.05, green: 0.66, blue: 0.62)     // scan-light teal
    /// Public repository. Update when the repository name is final.
    static let repoURL = URL(string: "https://github.com/cajaledu/folio-app")!
    static var scannerReportURL: URL { repoURL.appendingPathComponent("issues/new").appending(queryItems: [.init(name: "template", value: "scanner_report.yml")]) }
}

enum Zoom {
    static let levels: [CGFloat] = [0.85, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0]
    static func step(_ z: CGFloat, by d: Int) -> CGFloat {
        let i = levels.firstIndex { $0 >= z - 0.001 } ?? 1
        return levels[min(max(i + d, 0), levels.count - 1)]
    }
    static func controlSize(_ z: CGFloat) -> ControlSize {
        z >= 1.6 ? .extraLarge : (z >= 1.2 ? .large : .regular)
    }
}

private struct UIScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
extension EnvironmentValues {
    var uiScale: CGFloat {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
}

enum AppTextStyle {
    case caption2, caption, footnote, callout, body, headline, title3, title2, title
    /// macOS point sizes at 100 %.
    var size: CGFloat {
        switch self {
        case .caption2: 10; case .caption: 10.5; case .footnote: 11; case .callout: 12; case .body: 13
        case .headline: 13; case .title3: 15; case .title2: 17; case .title: 22
        }
    }
    var defaultWeight: Font.Weight { self == .headline ? .semibold : .regular }
}

private struct ScaledFont: ViewModifier {
    @Environment(\.uiScale) private var scale
    let style: AppTextStyle
    let weight: Font.Weight?
    let design: Font.Design
    let digits: Bool
    func body(content: Content) -> some View {
        let f = Font.system(size: style.size * scale, weight: weight ?? style.defaultWeight, design: design)
        return content.font(digits ? f.monospacedDigit() : f)
    }
}

extension View {
    func scaledFont(_ style: AppTextStyle, weight: Font.Weight? = nil, design: Font.Design = .default, digits: Bool = false) -> some View {
        modifier(ScaledFont(style: style, weight: weight, design: design, digits: digits))
    }

    /// Applies the app zoom to everything below: default font, control sizes and the uiScale environment value.
    func appZoom(_ z: CGFloat) -> some View {
        self.environment(\.uiScale, z)
            .font(.system(size: 13 * z))
            .controlSize(Zoom.controlSize(z))
    }
}

/// The Folio mark drawn in SwiftUI (same design as the app icon): a sheet with a folded corner and a scan line.
struct FolioMark: View {
    var size: CGFloat = 28
    var body: some View {
        // Prefer the real app icon (bundle); fall back to the vector mark when running unbundled.
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") != nil {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().interpolation(.high).frame(width: size * 1.15, height: size * 1.15)
                .accessibilityHidden(true)
        } else {
            vector
        }
    }

    var vector: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
            SheetShape()
                .fill(.white)
                .frame(width: size * 0.52, height: size * 0.64)
                .shadow(color: .black.opacity(0.18), radius: size * 0.03, y: size * 0.02)
            Capsule()
                .fill(Brand.accent2.opacity(0.95))
                .frame(width: size * 0.7, height: max(1.5, size * 0.07))
                .shadow(color: Brand.accent2.opacity(0.8), radius: size * 0.06)
                .offset(y: size * 0.04)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A page with its top-right corner folded.
struct SheetShape: Shape {
    func path(in r: CGRect) -> Path {
        let fold = min(r.width, r.height) * 0.28
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
