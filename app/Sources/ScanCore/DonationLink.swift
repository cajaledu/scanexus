import Foundation

/// The donation destination: the maintainer's GitHub Sponsors page, `https://github.com/sponsors/<username>`.
/// Anything else is rejected, so a typo or a different payment site can never be shown in the app by mistake.
/// (Other providers are a possible future option; they would be added here deliberately.)
public enum DonationLink {
    /// Returns the normalized Sponsors URL, or nil when `raw` is empty or not a GitHub Sponsors profile link.
    public static func validate(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let c = URLComponents(string: raw), c.scheme == "https",
              let host = c.host?.lowercased(), host == "github.com" || host == "www.github.com" else { return nil }
        let parts = c.path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == "sponsors", isUsername(parts[1]) else { return nil }
        return URL(string: "https://github.com/sponsors/\(parts[1])")
    }

    /// Builds the Sponsors URL for a GitHub username (nil if the name isn't a valid GitHub username).
    public static func sponsors(username: String) -> URL? {
        validate("https://github.com/sponsors/\(username.trimmingCharacters(in: .whitespaces))")
    }

    /// GitHub usernames: 1–39 letters, digits or single hyphens, not starting or ending with a hyphen.
    static func isUsername(_ s: String) -> Bool {
        guard (1...39).contains(s.count), !s.hasPrefix("-"), !s.hasSuffix("-"), !s.contains("--") else { return false }
        return s.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }
    }
}
