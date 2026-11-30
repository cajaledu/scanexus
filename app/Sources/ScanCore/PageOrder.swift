import Foundation

/// Page reordering for the review grid.
public enum PageOrder {
    /// The order after moving `id` next to `target`, before or after it. Nil when the move is not possible.
    public static func moving(_ id: UUID, to target: UUID, after: Bool, in order: [UUID]) -> [UUID]? {
        guard id != target, order.contains(id), order.contains(target) else { return nil }
        var o = order.filter { $0 != id }
        guard let t = o.firstIndex(of: target) else { return nil }
        o.insert(id, at: after ? t + 1 : t)
        return o
    }
}
