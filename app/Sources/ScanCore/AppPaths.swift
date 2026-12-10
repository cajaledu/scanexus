import Foundation

/// The app's name as written into the files it makes (PDF creator, image Software tag).
public enum AppInfo {
    public static let name = "Scanexus"
}

/// Folio's Application Support folder. The app used to be called DRScan; its data (presets, calibration, SANE
/// config) is copied over once on first launch so nothing is lost.
public enum AppPaths {
    nonisolated(unsafe) private static var migrated = false

    /// Under XCTest the data folder is a temporary one, new for each run: tests never read or change the user's own
    /// presets, calibration or remembered supplier names, and give the same result on every Mac.
    static let testFolder: URL? = NSClassFromString("XCTestCase") == nil ? nil
        : FileManager.default.temporaryDirectory.appendingPathComponent("scanexus-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    public static var support: URL {
        if let t = testFolder {
            try? FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
            return t
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folio = base.appendingPathComponent("Folio", isDirectory: true)
        if !migrated {
            migrated = true
            let old = base.appendingPathComponent("DRScan", isDirectory: true)
            let fm = FileManager.default
            if !fm.fileExists(atPath: folio.path) {
                try? fm.createDirectory(at: folio, withIntermediateDirectories: true)
                for name in ["presets.json", "calibration.json"] where fm.fileExists(atPath: old.appendingPathComponent(name).path) {
                    try? fm.copyItem(at: old.appendingPathComponent(name), to: folio.appendingPathComponent(name))
                }
            }
        }
        return folio
    }
}
