import Foundation

/// Checks a preset's destination folder before scanning, so a missing or read-only folder is noticed early.
public enum DestinationCheck: Equatable, Sendable {
    case ok, missing, notAFolder, notWritable

    public static func check(_ path: String, fileManager fm: FileManager = .default) -> DestinationCheck {
        let p = (path as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: p, isDirectory: &isDir) else { return .missing }
        guard isDir.boolValue else { return .notAFolder }
        return fm.isWritableFile(atPath: p) ? .ok : .notWritable
    }
}
