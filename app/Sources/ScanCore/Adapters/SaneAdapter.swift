import Foundation

/// SANE adapter: `ScanSession` (one open SANE device) is Folio's USB scanner adapter.
/// Folio currently builds only the `canon_dr` backend; adding a backend means adding it to tools/build-sane.sh,
/// to the embedded dll.conf, and a model profile for each tested model.
extension ScanSession: ScannerAdapter {
    /// "sane:<backend>". Folio links SANE statically without the dll meta-backend, so device names are the backend's own
    /// ("libusb:033:004" for canon_dr) and carry no backend prefix; only canon_dr is built in today.
    static func backendLabel(_ deviceName: String) -> String {
        let first = deviceName.split(separator: ":").first.map(String.init) ?? ""
        let transports: Set<String> = ["libusb", "usb", "scsi", ""]
        return "sane:" + (transports.contains(first) ? "canon_dr" : first)
    }

    public var identity: ScannerIdentity {
        ScannerIdentity(vendor: device.info.vendor, model: device.info.model, address: device.info.name,
                        usbID: ModelProfiles.usbID(fromSaneName: device.info.name))
    }

    public func capabilities() -> ScannerCapabilities {
        queue.sync {
            let d = device
            let srcs = d.stringList("source")
            var sources: [ScanSource] = []
            if srcs.contains(where: { $0.localizedCaseInsensitiveContains("front") || $0 == "ADF" }) { sources.append(.feeder) }
            if srcs.contains(where: { $0.localizedCaseInsensitiveContains("duplex") }) { sources.append(.feederDuplex) }
            if srcs.contains(where: { $0.localizedCaseInsensitiveContains("flatbed") }) { sources.append(.flatbed) }
            let modes = d.stringList("mode").compactMap { ColorMode(rawValue: $0) }
            var caps = ScannerCapabilities(
                sources: sources, colorModes: modes.isEmpty ? ColorMode.allCases : modes,
                resolutions: d.wordList("resolution"), maxWidthMM: d.rangeMax("page-width") ?? d.rangeMax("br-x"),
                maxLengthMM: d.rangeMax("page-height") ?? d.rangeMax("br-y"), hasStartButton: d.has("start"),
                connection: .usb, backend: Self.backendLabel(device.info.name))
            if let p = ModelProfiles.match(vendor: device.info.vendor, model: device.info.model,
                                           usbID: ModelProfiles.usbID(fromSaneName: device.info.name)) {
                caps = p.refine(caps)
            }
            return caps
        }
    }
}
