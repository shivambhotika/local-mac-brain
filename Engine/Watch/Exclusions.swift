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
        ".git", "node_modules", "DerivedData", ".build", "build", "target",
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
