import Foundation

/// Directory/file exclusion rules for indexing (SPEC: `.git`, `node_modules`,
/// `DerivedData`, `.build`, `target`, Library, caches, bundle contents by default).
/// The user can edit the list in Settings; the persisted form is the JSON array of
/// pattern strings in the settings table.
public struct ExclusionRules: Sendable {
    /// Directory names matched exactly at any depth.
    public var directoryNames: Set<String>
    /// Path suffixes (e.g. bundle contents are handled by extension below).
    public var pathExtensions: Set<String>

    public init(directoryNames: Set<String>, pathExtensions: Set<String> = []) {
        self.directoryNames = directoryNames
        self.pathExtensions = pathExtensions
    }

    public static let defaults = ExclusionRules(directoryNames: [
        ".git", "node_modules", "DerivedData", ".build", "build", "dist", "target",
        ".gradle", ".kotlin", "__pycache__", ".venv", "venv", "Pods", ".next", ".turbo",
        "Library", "Caches", ".Trash", ".dowse-snapshots", ".DS_Store"
    ])

    /// Bundle contents are never indexed — a `.app` is a file for search purposes,
    /// not a folder of searchable parts.
    public static let bundleExtensions: Set<String> = ["app", "framework", "bundle", "xcodeproj", "xcworkspace", "playground", "photoslibrary"]

    public func isExcluded(path: String) -> Bool {
        let components = path.split(separator: "/").map(String.init)
        for component in components {
            if directoryNames.contains(component) {
                return true
            }
        }
        // Bundle contents are excluded wherever the bundle sits in the path —
        // "Safari.app/Contents/..." has no extension on the final component.
        for component in components {
            let componentExt = (component as NSString).pathExtension.lowercased()
            if Self.bundleExtensions.contains(componentExt) {
                return true
            }
        }
        let ext = (path as NSString).pathExtension.lowercased()
        return pathExtensions.contains(ext)
    }

    /// Serialized form for the settings table.
    public func serialized() -> String {
        (directoryNames.sorted() + pathExtensions.sorted().map { "*.\($0)" }).joined(separator: ",")
    }

    public static func deserialize(_ text: String) -> ExclusionRules {
        var names = Set<String>()
        var exts = Set<String>()
        for token in text.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !token.isEmpty {
            if token.hasPrefix("*.") {
                exts.insert(String(token.dropFirst(2)).lowercased())
            } else {
                names.insert(token)
            }
        }
        return ExclusionRules(directoryNames: names, pathExtensions: exts)
    }

    /// The persisted user override, or defaults when never edited.
    public static func load(from database: BrainDatabase) throws -> ExclusionRules {
        if let text = try database.setting(forKey: "indexExclusions") {
            return deserialize(text)
        }
        return .defaults
    }

    public func save(to database: BrainDatabase) throws {
        try database.setSetting(serialized(), forKey: "indexExclusions")
    }
}

/// Priority tiering for indexing order:
/// - **Tier 1 (on-the-go human docs, PDFs, receipts, IDs, kits, screenshots, notes):**
///   indexed FIRST so urgent personal files are immediately searchable even if older.
/// - **Tier 2 (developer/agent context — source code, README/AGENTS/specs, configs):**
///   indexed next for `dowse-mcp` coding agents.
/// - **Tier 3 (archives, installers, raw bulk):** indexed last.
public enum IndexingPriority {
    public enum Tier: Int, Sendable, Comparable {
        case bulk = 0
        case agentContext = 1
        case onTheGo = 2

        public static func < (lhs: Tier, rhs: Tier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    private static let highValueExtensions: Set<String> = [
        "pdf", "docx", "doc", "xlsx", "xls", "pptx", "ppt", "pages", "numbers", "key",
        "rtf", "csv", "md", "txt", "png", "jpg", "jpeg", "heic", "webp"
    ]

    private static let agentExtensions: Set<String> = [
        "swift", "py", "ts", "tsx", "js", "jsx", "rs", "go", "kt", "java",
        "c", "cpp", "h", "hpp", "sql", "sh", "json", "yaml", "yml", "toml"
    ]

    private static let urgentKeywords: [String] = [
        "1password", "password", "emergency", "passport", "visa", "ticket", "boarding",
        "invoice", "receipt", "contract", "lease", "tax", "aadhaar", "pan", "id",
        "warranty", "insurance", "medical", "prescription", "bank", "statement"
    ]

    private static let agentDocNames: Set<String> = [
        "readme.md", "agents.md", "claude.md", "product.md", "spec.md", "design.md",
        "decisions.md", "prd.md", "package.swift", "package.json", "cargo.toml"
    ]

    public static func tier(forPath path: String) -> Tier {
        let lowerName = (path as NSString).lastPathComponent.lowercased()
        let ext = (lowerName as NSString).pathExtension

        if urgentKeywords.contains(where: { lowerName.contains($0) }) {
            return .onTheGo
        }
        if lowerName.hasPrefix("screenshot ") || lowerName.hasPrefix("screen shot ") || lowerName.hasPrefix("cleanshot ") {
            return .onTheGo
        }
        if agentDocNames.contains(lowerName) || agentExtensions.contains(ext) {
            return .agentContext
        }
        if highValueExtensions.contains(ext) {
            return .onTheGo
        }
        return .bulk
    }

    public static func jobPriority(forPath path: String, modifiedAt: TimeInterval, now: TimeInterval) -> Int {
        let base = JobQueue.priority(forModifiedAt: modifiedAt, now: now)
        let boost: Int = switch tier(forPath: path) {
        case .onTheGo: 200
        case .agentContext: 100
        case .bulk: 0
        }
        return base + boost
    }
}
