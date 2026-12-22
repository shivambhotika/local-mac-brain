import Foundation

/// Persists user-granted watched folders as security-scoped bookmarks inside the
/// SQLite `settings` table so access survives app restarts without ever requesting
/// Full Disk Access unnecessarily.
public struct StoredWatchedFolder: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var path: String
    public var bookmarkBase64: String?
    public var addedAt: TimeInterval

    public init(id: String = UUID().uuidString, name: String, path: String, bookmarkBase64: String?, addedAt: TimeInterval = Date().timeIntervalSince1970) {
        self.id = id
        self.name = name
        self.path = path
        self.bookmarkBase64 = bookmarkBase64
        self.addedAt = addedAt
    }
}

public final class FolderBookmarkStore: @unchecked Sendable {
    private static let settingsKey = "watchedFoldersJSON"
    private let database: BrainDatabase
    private var activeScopedURLs: [String: URL] = [:]
    private let lock = NSLock()

    public init(database: BrainDatabase) {
        self.database = database
    }

    public func loadFolders() -> [StoredWatchedFolder] {
        guard let json = try? database.setting(forKey: Self.settingsKey),
              let data = json.data(using: .utf8),
              let folders = try? JSONDecoder().decode([StoredWatchedFolder].self, from: data) else {
            return []
        }
        return folders
    }

    public func saveFolders(_ folders: [StoredWatchedFolder]) throws {
        let data = try JSONEncoder().encode(folders)
        if let json = String(data: data, encoding: .utf8) {
            try database.setSetting(json, forKey: Self.settingsKey)
        }
    }

    @discardableResult
    public func addFolder(url: URL) throws -> StoredWatchedFolder {
        var folders = loadFolders()
        let standardized = url.standardizedFileURL.path
        if let existing = folders.first(where: { $0.path == standardized }) {
            return existing
        }
        let bookmarkData = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let entry = StoredWatchedFolder(
            name: url.lastPathComponent,
            path: standardized,
            bookmarkBase64: bookmarkData?.base64EncodedString()
        )
        folders.append(entry)
        try saveFolders(folders)
        return entry
    }

    public func removeFolder(id: String) throws {
        lock.lock()
        if let scoped = activeScopedURLs.removeValue(forKey: id) {
            scoped.stopAccessingSecurityScopedResource()
        }
        lock.unlock()

        let updated = loadFolders().filter { $0.id != id }
        try saveFolders(updated)
    }

    /// Resolves persisted folders into `FolderWatcher.WatchRoot`s, marking unplugged
    /// external volumes without deleting any indexed rows.
    public func resolveWatchRoots() -> [(folder: StoredWatchedFolder, root: FolderWatcher.WatchRoot, isAccessible: Bool)] {
        let folders = loadFolders()
        var output: [(StoredWatchedFolder, FolderWatcher.WatchRoot, Bool)] = []
        let fm = FileManager.default

        for folder in folders {
            var resolvedURL = URL(fileURLWithPath: folder.path, isDirectory: true)
            if let base64 = folder.bookmarkBase64,
               let data = Data(base64Encoded: base64) {
                var isStale = false
                if let url = try? URL(
                    resolvingBookmarkData: data,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ) {
                    if url.startAccessingSecurityScopedResource() {
                        lock.lock()
                        activeScopedURLs[folder.id] = url
                        lock.unlock()
                    }
                    resolvedURL = url
                }
            }
            let accessible = fm.fileExists(atPath: resolvedURL.path)
            let root = FolderWatcher.WatchRoot(id: folder.id, path: resolvedURL.path)
            output.append((folder, root, accessible))
        }
        return output
    }

    public func stopAccessingAll() {
        lock.lock()
        let urls = activeScopedURLs.values
        activeScopedURLs.removeAll()
        lock.unlock()
        for url in urls {
            url.stopAccessingSecurityScopedResource()
        }
    }

    deinit {
        stopAccessingAll()
    }
}
