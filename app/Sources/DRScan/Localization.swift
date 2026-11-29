import AppKit
import SwiftUI

/// In-app language override. By default Folio follows macOS (System Settings → General → Language & Region, including
/// the per-app language list). Choosing English or Español here writes `AppleLanguages` into Folio's own defaults domain,
/// which macOS reads at the next launch; "System" removes the override again.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, en, es
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .en: "English"      // language names are shown in their own language
        case .es: "Español"
        }
    }

    /// The override stored in Folio's own domain (ignores the global list and `-AppleLanguages` launch arguments).
    static var current: AppLanguage {
        guard let id = Bundle.main.bundleIdentifier,
              let first = (UserDefaults.standard.persistentDomain(forName: id)?["AppleLanguages"] as? [String])?.first
        else { return .system }
        return first.hasPrefix("es") ? .es : first.hasPrefix("en") ? .en : .system
    }

    /// Stores the choice and offers to relaunch, since the bundle's language is fixed at launch.
    @MainActor static func choose(_ lang: AppLanguage) {
        guard lang != current else { return }
        if lang == .system { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        else { UserDefaults.standard.set([lang.rawValue], forKey: "AppleLanguages") }
        let alert = NSAlert()
        alert.messageText = String(localized: "Relaunch \(Brand.name) to change the language")
        alert.informativeText = String(localized: "The new language is used the next time \(Brand.name) opens. Scanned pages that are not saved yet will be lost.")
        alert.addButton(withTitle: String(localized: "Relaunch Now"))
        alert.addButton(withTitle: String(localized: "Later"))
        if alert.runModal() == .alertFirstButtonReturn { relaunch() }
    }

    /// Waits for this process to exit, then opens the app bundle again.
    @MainActor static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                       Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
        try? p.run()
        NSApp.terminate(nil)
    }
}

/// "Language" submenu in the Folio menu.
struct LanguageMenu: View {
    @State private var selection = AppLanguage.current
    var body: some View {
        Picker("Language", selection: Binding(get: { selection }, set: { selection = $0; AppLanguage.choose($0); selection = AppLanguage.current })) {
            ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
        }
    }
}

/// Language row for the About window.
struct LanguagePicker: View {
    @State private var selection = AppLanguage.current
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Language", selection: Binding(get: { selection }, set: { selection = $0; AppLanguage.choose($0); selection = AppLanguage.current })) {
                ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text("“System” follows macOS (System Settings → General → Language & Region). Changes apply after relaunching.")
                .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
