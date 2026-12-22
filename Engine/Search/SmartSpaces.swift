import Foundation

/// A dynamic, auto-updating collection inspired by mymind's Smart Spaces.
/// Zero manual filing: every space compiles down to fast predicates over indexed files.
public struct SmartSpace: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var icon: String
    public var extensions: [String]
    public var keywords: [String]
    public var maxAgeDays: Int?
    public var isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        icon: String = "sparkles",
        extensions: [String] = [],
        keywords: [String] = [],
        maxAgeDays: Int? = nil,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.extensions = extensions
        self.keywords = keywords
        self.maxAgeDays = maxAgeDays
        self.isBuiltIn = isBuiltIn
    }

    public func matches(fileName: String, ext: String, previewText: String?, modifiedAt: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        if let maxAgeDays {
            let cutoff = now - Double(maxAgeDays) * 86_400
            if modifiedAt < cutoff { return false }
        }
        let lowerExt = ext.lowercased()
        if !extensions.isEmpty && !extensions.contains(lowerExt) {
            return false
        }
        if !keywords.isEmpty {
            let haystack = (fileName + " " + (previewText ?? "")).lowercased()
            if !keywords.contains(where: { haystack.contains($0.lowercased()) }) {
                return false
            }
        }
        return true
    }

    public static let builtIns: [SmartSpace] = [
        SmartSpace(
            id: "all",
            name: "Everything",
            icon: "square.grid.2x2",
            isBuiltIn: true
        ),
        SmartSpace(
            id: "on-the-go",
            name: "On-the-Go",
            icon: "iphone",
            keywords: ["1password", "emergency", "passport", "visa", "ticket", "boarding", "invoice", "receipt", "contract", "lease", "tax", "aadhaar", "pan", "bank", "insurance", "warranty", "medical"],
            isBuiltIn: true
        ),
        SmartSpace(
            id: "receipts",
            name: "Receipts",
            icon: "doc.text.magnifyingglass",
            keywords: ["receipt", "invoice", "bill", "gst", "payment", "order", "total"],
            isBuiltIn: true
        ),
        SmartSpace(
            id: "screenshots",
            name: "Screenshots",
            icon: "camera.viewfinder",
            extensions: ["png", "jpg", "jpeg", "heic"],
            keywords: ["screenshot", "screen shot", "cleanshot"],
            isBuiltIn: true
        ),
        SmartSpace(
            id: "pdfs",
            name: "PDFs",
            icon: "doc.richtext",
            extensions: ["pdf"],
            isBuiltIn: true
        ),
        SmartSpace(
            id: "recent-7d",
            name: "Last 7 days",
            icon: "clock",
            maxAgeDays: 7,
            isBuiltIn: true
        ),
        SmartSpace(
            id: "code-specs",
            name: "Code & Specs",
            icon: "chevron.left.forwardslash.chevron.right",
            extensions: ["swift", "py", "ts", "tsx", "js", "rs", "go", "kt", "sql", "md", "json", "yaml", "yml", "toml"],
            isBuiltIn: true
        )
    ]
}

public enum SmartSpaceStore {
    private static let key = "customSmartSpacesJSON"

    public static func all(database: BrainDatabase) -> [SmartSpace] {
        SmartSpace.builtIns + custom(database: database)
    }

    public static func custom(database: BrainDatabase) -> [SmartSpace] {
        guard let json = try? database.setting(forKey: key),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([SmartSpace].self, from: data) else {
            return []
        }
        return decoded
    }

    public static func add(database: BrainDatabase, space: SmartSpace) {
        var list = custom(database: database)
        list.append(space)
        save(database: database, list: list)
    }

    public static func remove(database: BrainDatabase, id: String) {
        let updated = custom(database: database).filter { $0.id != id }
        save(database: database, list: updated)
    }

    private static func save(database: BrainDatabase, list: [SmartSpace]) {
        if let data = try? JSONEncoder().encode(list),
           let json = String(data: data, encoding: .utf8) {
            try? database.setSetting(json, forKey: key)
        }
    }
}
