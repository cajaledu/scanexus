import SwiftUI

/// UI extension points for local builds. Nothing is registered in this repository.
@MainActor enum AppExtensions {
    /// Extra rows shown under "Pages loaded" in the scan settings (feeder scanners only).
    static var feederOptions: [(ScannerModel) -> AnyView] = []
    /// Message for a jam right after a page that filled the whole scan window; gets the page limit in inches.
    static var overlengthMessage: ((Double) -> String?)?
}

/// Called once when the app starts, before the scanner is opened. Empty in this repository: keep it that way.
/// LOCAL-EXTENSIONS-STUB
enum LocalExtensions {
    @MainActor static func register(_ model: ScannerModel) {}
}
