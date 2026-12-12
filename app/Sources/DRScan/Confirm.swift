import AppKit

/// A plain yes/no question before something that cannot be undone. Cancel is the default button.
enum Confirm {
    @MainActor
    static func ask(_ title: String, _ message: String, confirm: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.alertStyle = .warning
        a.addButton(withTitle: String(localized: "Cancel"))
        a.addButton(withTitle: confirm)
        return a.runModal() == .alertSecondButtonReturn
    }
}
