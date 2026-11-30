import Foundation

/// Which pages the review grid shows. Blank pages hidden from view stay in the batch (unselected, so they are not
/// saved) and come back with "All" or "Blank".
public enum BlankFilter: String, CaseIterable, Codable, Sendable, Identifiable {
    case content, all, blank
    public var id: String { rawValue }

    /// A page is hidden by "content" only if it is blank AND not selected: a blank page the user rescued (selected)
    /// stays visible, so nothing that will be saved is ever out of sight.
    public func shows(isBlank: Bool, included: Bool) -> Bool {
        switch self {
        case .all: true
        case .content: !(isBlank && !included)
        case .blank: isBlank
        }
    }

    /// Indices of the visible pages, in batch order.
    public func visibleIndices(isBlank: [Bool], included: [Bool]) -> [Int] {
        isBlank.indices.filter { shows(isBlank: isBlank[$0], included: included[$0]) }
    }

    /// Default from Settings (UserDefaults "blankFilterDefault"); "content" when unset.
    public static var savedDefault: BlankFilter {
        get { BlankFilter(rawValue: UserDefaults.standard.string(forKey: "blankFilterDefault") ?? "") ?? .content }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "blankFilterDefault") }
    }
}
