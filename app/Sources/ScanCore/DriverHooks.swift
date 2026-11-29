import Foundation

/// Extension points for local builds. This repository registers nothing here; the defaults are the shipped behaviour.
public enum DriverHooks {
    /// Run right before SANE is initialized when a USB scanner is opened (for example, to configure the backend).
    nonisolated(unsafe) public static var willOpenUSBScanner: [() -> Void] = []
    /// Longest page, in inches, the connected sheet feeder reads in one pass. Used to explain jams on over-length pages.
    nonisolated(unsafe) public static var feederPageLimitInches: () -> Double = { 14.1 }
}
