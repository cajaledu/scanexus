import Foundation

/// A model profile: small, declarative facts about one scanner model that the adapter cannot read from the device
/// (or reads wrongly). Profiles live in `profiles/<vendor>/<model>.json` at the repository root and are bundled
/// into the app. Contributors add a profile after testing their scanner (see CONTRIBUTING.md).
///
/// Profiles are a compatibility record only (Carlos, 2026-12-13): the app does not read them to change its behaviour;
/// only `scanexus-cli probe` and the tests do.
public struct ModelProfile: Codable, Sendable, Equatable {
    public struct Match: Codable, Sendable, Equatable {
        /// USB "vvvv:pppp" ids (lowercase hex).
        public var usbIDs: [String]?
        /// Case-insensitive substrings of the vendor and model reported by the backend.
        public var vendor: String?
        public var model: String?
    }
    public enum Status: String, Codable, Sendable { case tested, partial, expected, broken }

    public var id: String                    // "canon/dr-c225-ii"
    public var displayName: String
    public var kind: [ScanSource]
    public var connection: [ScannerConnection]
    public var adapter: String               // "sane:canon_dr", "imagecapture", ...
    public var match: Match
    public var status: Status
    /// Feeder only: how pages travel. "bottomFirst" means a page loaded top edge up arrives upside down.
    public var feedDirection: String?
    /// Optional overrides when the backend reports wrong values.
    public var maxWidthMM: Double?
    public var maxLengthMM: Double?
    public var resolutions: [Int]?
    /// What was verified, by whom (GitHub handle), and on which Folio version.
    public var tested: [TestRecord]?
    public var notes: String?

    public struct TestRecord: Codable, Sendable, Equatable {
        public var by: String
        public var folioVersion: String
        public var macOS: String
        public var verified: [String]
    }

    /// Applies this profile's overrides to what the adapter reported.
    public func refine(_ c: ScannerCapabilities) -> ScannerCapabilities {
        var c = c
        if let w = maxWidthMM { c.maxWidthMM = w }
        if let l = maxLengthMM { c.maxLengthMM = l }
        if let r = resolutions, !r.isEmpty { c.resolutions = r }
        return c
    }

    public func matches(vendor: String, model: String, usbID: String?) -> Bool {
        if let id = usbID?.lowercased(), match.usbIDs?.contains(id) == true { return true }
        guard match.vendor != nil || match.model != nil else { return false }
        let v = match.vendor.map { vendor.localizedCaseInsensitiveContains($0) } ?? true
        let m = match.model.map { model.localizedCaseInsensitiveContains($0) } ?? true
        return v && m
    }
}

public enum ModelProfiles {
    /// Profiles bundled in the app (Contents/Resources/profiles) or, when running from a checkout, ../profiles.
    nonisolated(unsafe) public static var searchDirectories: [URL] = {
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("profiles", isDirectory: true)) }
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("profiles", isDirectory: true)
        dirs.append(checkout)
        return dirs
    }()

    public static func load(from dirs: [URL] = searchDirectories) -> [ModelProfile] {
        var out: [ModelProfile] = []
        var seen = Set<String>()
        let fm = FileManager.default
        for dir in dirs {
            guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in e where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(ModelProfile.self, from: data),
                      !seen.contains(p.id) else { continue }
                seen.insert(p.id); out.append(p)
            }
        }
        return out.sorted { $0.id < $1.id }
    }

    /// The most specific matching profile: a USB id match wins, then the longest matching model name
    /// (so "DR-C225 II" picks the II profile, not the original DR-C225).
    public static func match(vendor: String, model: String, usbID: String?, in profiles: [ModelProfile] = load()) -> ModelProfile? {
        func score(_ p: ModelProfile) -> Int {
            if let id = usbID?.lowercased(), p.match.usbIDs?.contains(id) == true { return 10_000 }
            let m = p.match.model.map { model.localizedCaseInsensitiveContains($0) ? $0.count : -1 } ?? 0
            let v = p.match.vendor.map { vendor.localizedCaseInsensitiveContains($0) ? 1 : -1 } ?? 0
            return m < 0 || v < 0 || (p.match.model == nil && p.match.vendor == nil) ? -1 : m * 10 + v
        }
        return profiles.map { ($0, score($0)) }.filter { $0.1 >= 0 }.max { $0.1 < $1.1 }?.0
    }

    /// SANE USB device names look like "canon_dr:libusb:001:004"; the USB id is not in the name, so it is unknown here.
    public static func usbID(fromSaneName name: String) -> String? { nil }
}
