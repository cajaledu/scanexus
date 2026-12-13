import Foundation

public enum OutputFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case pdf, pdfPerSheet, jpeg, heic, png, tiff
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .pdf: String(localized: "PDF – one file", bundle: .main)
        case .pdfPerSheet: String(localized: "PDF – one file per sheet", bundle: .main)
        case .jpeg: String(localized: "JPEG – one per page", bundle: .main)
        case .heic: String(localized: "HEIC – one per page", bundle: .main)
        case .png: String(localized: "PNG – one per page", bundle: .main)
        case .tiff: String(localized: "TIFF – one per page", bundle: .main)
        }
    }
    public var isPDF: Bool { self == .pdf || self == .pdfPerSheet }
    public var fileExtension: String {
        switch self { case .pdf, .pdfPerSheet: "pdf"; case .jpeg: "jpg"; case .heic: "heic"; case .png: "png"; case .tiff: "tif" }
    }
}

/// Where and how files are written (the "bottom half").
public struct OutputSettings: Codable, Sendable, Equatable {
    public var folder: String = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path
    public var subfolder: String = ""            // template, e.g. "{year}/{month}"
    public var naming: NamingTemplate = .documentDefault
    public var format: OutputFormat = .pdf
    public var jpegQuality: Double = 0.8
    public var openAfterSave = true
    public var source = "DR-C225"
    /// PDF only: when a file with the same name already exists, add the new pages to the end of it instead of
    /// writing a new copy with a numbered suffix ("name (2).pdf"). Off by default.
    public var appendToExistingPDF = false
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); let def = OutputSettings()
        func v<T: Decodable>(_ k: CodingKeys, _ dv: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? dv }
        folder = v(.folder, def.folder); subfolder = v(.subfolder, def.subfolder); naming = v(.naming, def.naming)
        format = v(.format, def.format); jpegQuality = v(.jpegQuality, def.jpegQuality)
        openAfterSave = v(.openAfterSave, def.openAfterSave); source = v(.source, def.source)
        appendToExistingPDF = v(.appendToExistingPDF, def.appendToExistingPDF)
    }
    public var folderURL: URL { URL(fileURLWithPath: (folder as NSString).expandingTildeInPath) }
}

public struct Preset: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var name: String
    public var symbol: String = "doc.text"
    public var scan: ScanSettings
    public var output: OutputSettings
    /// Per-batch values remembered per preset (pre-filled next time).
    public var title: String = ""
    public var location: String = ""
    // Sequence state for {seq}
    public var seqCounter: Int = 0
    public var seqDay: String = ""

    public init(name: String, symbol: String = "doc.text", scan: ScanSettings, output: OutputSettings) {
        self.name = name; self.symbol = symbol; self.scan = scan; self.output = output
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Preset"
        symbol = (try? c.decode(String.self, forKey: .symbol)) ?? "doc.text"
        scan = (try? c.decode(ScanSettings.self, forKey: .scan)) ?? ScanSettings()
        output = (try? c.decode(OutputSettings.self, forKey: .output)) ?? OutputSettings()
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        location = (try? c.decode(String.self, forKey: .location)) ?? ""
        seqCounter = (try? c.decode(Int.self, forKey: .seqCounter)) ?? 0
        seqDay = (try? c.decode(String.self, forKey: .seqDay)) ?? ""
    }

    /// Settings-only equality (ignores remembered title and counters), for the "Modified" indicator.
    public func sameSettings(scan s: ScanSettings, output o: OutputSettings) -> Bool { scan == s && output == o }

    /// First sequence number for a save, honouring the scope. Does not mutate; call `advance` after saving.
    public func firstSequence(scope: NamingTemplate.SequenceScope, today: String) -> Int {
        switch scope {
        case .perSave: return 1
        case .perDay: return seqDay == today ? seqCounter + 1 : 1
        case .continuous: return seqCounter + 1
        }
    }
    public mutating func advance(lastUsed: Int, today: String) { seqCounter = lastUsed; seqDay = today }

    public static var starters: [Preset] {
        var doc = ScanSettings(); doc.kind = .document; doc.duplex = true; doc.mode = .gray; doc.dpi = 300; doc.docEnhance = .none
        var docOut = OutputSettings(); docOut.naming = .documentDefault

        var receipts = doc; receipts.docEnhance = .clean
        var recOut = OutputSettings(); recOut.naming = NamingTemplate(segments: ["{date:yyyy-MM-dd}", "{title}"], separator: " – ")

        var color = doc; color.mode = .color; color.docEnhance = .clean

        var photo = ScanSettings(); photo.kind = .photo; photo.duplex = false; photo.mode = .color; photo.dpi = 600
        photo.ocr = false; photo.skipBlankPages = false
        var photoOut = OutputSettings(); photoOut.naming = .photoDefault; photoOut.format = .jpeg; photoOut.jpegQuality = 0.92
        photoOut.openAfterSave = false

        return [
            Preset(name: String(localized: "Document", bundle: .main), symbol: "doc.text", scan: doc, output: docOut),
            Preset(name: String(localized: "Receipts and reports", bundle: .main), symbol: "receipt", scan: receipts, output: recOut),
            Preset(name: String(localized: "Color document", bundle: .main), symbol: "doc.richtext", scan: color, output: docOut),
            Preset(name: String(localized: "Photos", bundle: .main), symbol: "photo.on.rectangle", scan: photo, output: photoOut),
        ]
    }
}

/// Presets persisted as JSON in Application Support (portable, easy to back up).
public enum PresetStore {
    public static var url: URL {
        AppPaths.support.appendingPathComponent("presets.json")
    }
    public static func load() -> [Preset] {
        guard let d = try? Data(contentsOf: url) else { return Preset.starters }
        guard let p = try? JSONDecoder().decode([Preset].self, from: d), !p.isEmpty else {
            // A damaged file is kept next to the new one (the factory presets are saved over it on the next change).
            let stamp = Int(Date().timeIntervalSince1970)
            try? d.write(to: url.deletingLastPathComponent().appendingPathComponent("presets.damaged-\(stamp).json"))
            return Preset.starters
        }
        return p
    }
    public static func save(_ presets: [Preset]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(presets) { try? d.write(to: url, options: .atomic) }
    }
}
