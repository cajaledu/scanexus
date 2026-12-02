import Foundation

/// Files the system asks the app to open (dropped on the Dock or Finder icon, "Open With", `open -a`).
/// They can arrive before the window exists (cold launch): they wait here until the window attaches its handler,
/// then go through the same import as a drop on the window, in the order received. Duplicates in one wait are dropped.
@MainActor
public final class OpenQueue {
    public static let shared = OpenQueue()
    private var pending: [URL] = []
    private var handler: (([URL]) -> Void)?

    public init() {}

    public func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let handler { handler(urls); return }
        for u in urls where !pending.contains(u) { pending.append(u) }
    }

    /// The window is ready: deliver what was waiting, then everything new straight away.
    public func attach(_ handler: @escaping ([URL]) -> Void) {
        self.handler = handler
        if !pending.isEmpty { let p = pending; pending = []; handler(p) }
    }

    public func detach() { handler = nil }
    public var waiting: [URL] { pending }
}
