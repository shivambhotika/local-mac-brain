import Foundation
import GRDB
import CryptoKit

public struct FileRecord: Equatable, Sendable {
    public var id: String
    public var fileInode: Int64
    public var volumeUUID: String
    public var currentPath: String
    public var fileName: String
    public var fileExtension: String?
    public var byteSize: Int64
    public var createdAt: Double
    public var modifiedAt: Double
    public var sha256: String?
    public var sourceURL: String?
    public var sourceApp: String?
    public var isDeleted: Bool
    public var bookmarkData: Data?
    public var needsReindex: Bool

    public init(
        id: String,
        fileInode: Int64,
        volumeUUID: String,
        currentPath: String,
        fileName: String,
        fileExtension: String?,
        byteSize: Int64,
        createdAt: Double,
        modifiedAt: Double,
        sha256: String? = nil,
        sourceURL: String? = nil,
        sourceApp: String? = nil,
        isDeleted: Bool = false,
        bookmarkData: Data? = nil,
        needsReindex: Bool = false
    ) {
        self.id = id
        self.fileInode = fileInode
        self.volumeUUID = volumeUUID
        self.currentPath = currentPath
        self.fileName = fileName
        self.fileExtension = fileExtension
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.sha256 = sha256
        self.sourceURL = sourceURL
        self.sourceApp = sourceApp
        self.isDeleted = isDeleted
        self.bookmarkData = bookmarkData
        self.needsReindex = needsReindex
    }

    init(row: Row) {
        self.init(
            id: row["id"],
            fileInode: row["file_inode"],
            volumeUUID: row["volume_uuid"],
            currentPath: row["current_path"],
            fileName: row["file_name"],
            fileExtension: row["file_extension"],
            byteSize: row["byte_size"],
            createdAt: row["created_at"],
            modifiedAt: row["modified_at"],
            sha256: row["sha256"],
            sourceURL: row["source_url"],
            sourceApp: row["source_app"],
            isDeleted: row["is_deleted"],
            bookmarkData: row["bookmark_data"],
            needsReindex: row["needs_reindex"]
        )
    }
}

public enum FileIdentityError: Error, Equatable, Sendable {
    case unreadableHash(String)
}

public final class FileIdentityStore: @unchecked Sendable {
    private let database: BrainDatabase

    /// Session cache of resolved bookmark paths keyed by record id (review bug 4).
    /// Amortizes bookmark resolution to at most once per record per session.
    private var bookmarkPathCache: [String: String?] = [:]
    private var bookmarkCachePopulated = false

    public init(database: BrainDatabase) {
        self.database = database
    }

    @discardableResult
    public func registerFile(at url: URL) throws -> FileRecord {
        try registerFiles(at: [url])[0]
    }

    /// Batch registration: bulk matching in memory plus one write transaction, so 10k+ files
    /// stay fast (review bug 4). Identity layers are unchanged: inode+volume first, then path,
    /// then bookmark. Bookmark resolution only runs when bookmarked rows exist at all.
    @discardableResult
    public func registerFiles(at urls: [URL]) throws -> [FileRecord] {
        guard !urls.isEmpty else {
            return []
        }

        // Capture identities. Volume attributes are cached per parent directory: files in one
        // folder share a volume in the overwhelming majority of cases, so this collapses
        // thousands of resourceValues calls into a handful.
        struct Capture {
            var inode: Int64
            var volumeUUID: String
            var volumeLabel: String?
            var path: String
            var fileName: String
            var fileExtension: String?
            var byteSize: Int64
            var createdAt: Date
            var modifiedAt: Date
            var url: URL
        }
        var volumeByDirectory: [String: (uuid: String, label: String?)] = [:]
        var captures: [Capture] = []
        captures.reserveCapacity(urls.count)
        for url in urls {
            let fileURL = url.standardizedFileURL
            var status = stat()
            guard stat(fileURL.path, &status) == 0 else {
                throw FileSystemIdentityError.missingFile(fileURL.path)
            }
            let directory = fileURL.deletingLastPathComponent().path
            let volume: (uuid: String, label: String?)
            if let cached = volumeByDirectory[directory] {
                volume = cached
            } else {
                let values = try fileURL.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
                guard let uuid = values.volumeUUIDString else {
                    throw FileSystemIdentityError.missingVolumeUUID(fileURL.path)
                }
                volume = (uuid, values.volumeName)
                volumeByDirectory[directory] = volume
            }
            captures.append(Capture(
                inode: Int64(status.st_ino),
                volumeUUID: volume.uuid,
                volumeLabel: volume.label,
                path: fileURL.path,
                fileName: fileURL.lastPathComponent,
                fileExtension: fileURL.pathExtension.isEmpty ? nil : fileURL.pathExtension,
                byteSize: Int64(status.st_size),
                createdAt: Date(timeIntervalSince1970: TimeInterval(status.st_birthtimespec.tv_sec) + TimeInterval(status.st_birthtimespec.tv_nsec) / 1_000_000_000),
                modifiedAt: Date(timeIntervalSince1970: TimeInterval(status.st_mtimespec.tv_sec) + TimeInterval(status.st_mtimespec.tv_nsec) / 1_000_000_000),
                url: fileURL
            ))
        }

        // Upsert each distinct volume once.
        var seenVolumes = Set<String>()
        for capture in captures where seenVolumes.insert(capture.volumeUUID).inserted {
            try upsertVolume(uuid: capture.volumeUUID, label: capture.volumeLabel, isMounted: true)
        }

        // Bulk-load existing records for in-memory matching: two indexed queries total
        // instead of three queries per file.
        var byInodeVolume: [String: FileRecord] = [:]
        var byPath: [String: FileRecord] = [:]
        var hasBookmarkedRows = false
        try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM files WHERE is_deleted = 0")
            for row in rows {
                let record = FileRecord(row: row)
                byInodeVolume["\(record.volumeUUID):\(record.fileInode)"] = record
                byPath[record.currentPath] = record
                if record.bookmarkData != nil {
                    hasBookmarkedRows = true
                }
            }
        }

        struct PendingWrite {
            var record: FileRecord
        }
        var pendingWrites: [PendingWrite] = []
        var resultRecords: [FileRecord] = []
        resultRecords.reserveCapacity(captures.count)

        for capture in captures {
            var matched = byInodeVolume["\(capture.volumeUUID):\(capture.inode)"]
            if let existing = matched,
               abs(existing.createdAt - capture.createdAt.timeIntervalSince1970) > 0.001 {
                // Inode reuse after deletion: a matching inode whose creation date differs
                // is a different file (review bug 5). One millisecond of tolerance covers
                // floating-point rounding between capture paths.
                matched = nil
            }
            if matched == nil {
                matched = byPath[capture.path]
            }
            if matched == nil, hasBookmarkedRows {
                matched = try findByBookmark(for: capture.path)
            }

            if var existing = matched {
                let inodeChanged = existing.fileInode != capture.inode
                let contentChanged = inodeChanged
                    || existing.byteSize != capture.byteSize
                    || existing.modifiedAt != capture.modifiedAt.timeIntervalSince1970
                if contentChanged {
                    existing.sha256 = nil
                    existing.needsReindex = true
                }
                existing.fileInode = capture.inode
                existing.volumeUUID = capture.volumeUUID
                existing.currentPath = capture.path
                existing.fileName = capture.fileName
                existing.fileExtension = capture.fileExtension
                existing.byteSize = capture.byteSize
                existing.modifiedAt = capture.modifiedAt.timeIntervalSince1970
                existing.isDeleted = false
                pendingWrites.append(PendingWrite(record: existing))
                resultRecords.append(existing)
                byInodeVolume["\(existing.volumeUUID):\(existing.fileInode)"] = existing
                byPath[existing.currentPath] = existing
            } else {
                let record = FileRecord(
                    id: UUID().uuidString,
                    fileInode: capture.inode,
                    volumeUUID: capture.volumeUUID,
                    currentPath: capture.path,
                    fileName: capture.fileName,
                    fileExtension: capture.fileExtension,
                    byteSize: capture.byteSize,
                    createdAt: capture.createdAt.timeIntervalSince1970,
                    modifiedAt: capture.modifiedAt.timeIntervalSince1970,
                    bookmarkData: nil
                )
                pendingWrites.append(PendingWrite(record: record))
                resultRecords.append(record)
                byInodeVolume["\(record.volumeUUID):\(record.fileInode)"] = record
                byPath[record.currentPath] = record
            }
        }

        try database.write { db in
            // Multi-row inserts in chunks: far less per-statement overhead than one
            // INSERT per file, which matters at 10k+ files (review bug 4) now that
            // every insert also feeds the files_fts sync triggers.
            let chunkSize = 400
            var index = 0
            while index < pendingWrites.count {
                let chunk = pendingWrites[index..<min(index + chunkSize, pendingWrites.count)]
                try insertChunk(chunk.map(\.record), in: db)
                index += chunkSize
            }
        }
        return resultRecords
    }

    /// Matches an existing record using layered identity: inode+volume, then path, then bookmark.
    private func matchExistingRecord(for capture: CapturedFileIdentity, url: URL) throws -> FileRecord? {
        if let byInode = try findByInode(volumeUUID: capture.volumeUUID, inode: capture.inode, createdAt: capture.createdAt) {
            return byInode
        }
        if let byPath = try findByPath(capture.path) {
            return byPath
        }
        return try findByBookmark(for: capture.path)
    }

    private func capture2url(_ capture: CapturedFileIdentity, in matched: [(record: FileRecord, capture: CapturedFileIdentity, url: URL)]) -> URL? {
        matched.first { $0.capture.path == capture.path }?.url
    }

    @discardableResult
    public func markMissing(at url: URL) throws -> FileRecord? {
        let path = FileSystemUtilities.standardizedPath(for: url)
        guard var record = try findByPath(path) else {
            return nil
        }
        guard try isVolumeMounted(record.volumeUUID) else {
            return record
        }
        if !FileManager.default.fileExists(atPath: path) {
            record.isDeleted = true
            try saveRecord(record)
        }
        return record
    }

    public func fileRecord(id: String) throws -> FileRecord? {
        try database.queue.read { db in
            try Row.fetchOne(
                db,
                SQLRequest<Row>(literal: "SELECT * FROM files WHERE id = \(id)")
            ).map(FileRecord.init(row:))
        }
    }

    public func setVolumeMounted(_ mounted: Bool, volumeUUID: String, label: String? = nil) throws {
        try upsertVolume(uuid: volumeUUID, label: label, isMounted: mounted)
    }

    /// Compares the live file against its record and flags `needs_reindex` when content drifted
    /// while the app was not watching (review bug 10). Returns true when the flag was set.
    @discardableResult
    public func flagNeedsReindexIfChanged(at url: URL) throws -> Bool {
        let capture = try FileSystemUtilities.captureFileIdentity(at: url)
        guard var record = try findByInode(volumeUUID: capture.volumeUUID, inode: capture.inode, createdAt: capture.createdAt)
            ?? findByPath(capture.path) else {
            return false
        }
        let drifted = record.byteSize != capture.byteSize
            || abs(record.modifiedAt - capture.modifiedAt.timeIntervalSince1970) > 0.000_001
        guard drifted else {
            return false
        }
        if !record.needsReindex {
            record.needsReindex = true
            record.byteSize = capture.byteSize
            record.modifiedAt = capture.modifiedAt.timeIntervalSince1970
            record.sha256 = nil
            try saveRecord(record)
        }
        return true
    }

    public func clearNeedsReindex(id: String) throws {
        try database.write { db in
            try db.execute(literal: "UPDATE files SET needs_reindex = 0 WHERE id = \(id)")
        }
    }

    public func ensureSHA256(forFileAt url: URL) throws -> String {
        let capture = try FileSystemUtilities.captureFileIdentity(at: url)
        guard var record = try findByInode(volumeUUID: capture.volumeUUID, inode: capture.inode, createdAt: capture.createdAt)
            ?? findByPath(capture.path) else {
            throw FileSystemIdentityError.missingFile(capture.path)
        }
        if let sha256 = record.sha256 {
            return sha256
        }
        let digest = try Self.sha256Hex(for: URL(fileURLWithPath: capture.path))
        record.sha256 = digest
        try saveRecord(record)
        return digest
    }

    public static func sha256Hex(for url: URL) throws -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw FileIdentityError.unreadableHash(url.path)
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty {
                break
            }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Inode lookup filtered against deleted records and confirmed by creation date (review bug 5):
    /// a reused inode belongs to a new file with a different birth time, so it must not attach to the old record.
    private func findByInode(volumeUUID: String, inode: Int64, createdAt: Date) throws -> FileRecord? {
        let candidates = try database.queue.read { db in
            try Row.fetchAll(
                db,
                SQLRequest<Row>(literal: """
                    SELECT * FROM files
                    WHERE volume_uuid = \(volumeUUID) AND file_inode = \(inode) AND is_deleted = 0
                    """)
            ).map(FileRecord.init(row:))
        }
        for candidate in candidates {
            if abs(candidate.createdAt - createdAt.timeIntervalSince1970) < 1.0 {
                return candidate
            }
        }
        return nil
    }

    private func findByPath(_ path: String) throws -> FileRecord? {
        try database.queue.read { db in
            try Row.fetchOne(
                db,
                SQLRequest<Row>(literal: "SELECT * FROM files WHERE current_path = \(path) LIMIT 1")
            ).map(FileRecord.init(row:))
        }
    }

    /// Last-resort bookmark matching. Only runs when inode and path both miss, and resolves
    /// each stored bookmark at most once per session thanks to the cache (review bug 4).
    private func findByBookmark(for path: String) throws -> FileRecord? {
        let rows = try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM files WHERE bookmark_data IS NOT NULL")
        }

        for row in rows {
            let record = FileRecord(row: row)
            guard let bookmarkData = record.bookmarkData else {
                continue
            }
            let resolvedPath: String?
            if let cached = bookmarkPathCache[record.id] {
                resolvedPath = cached
            } else {
                resolvedPath = Self.resolveBookmark(bookmarkData).map { FileSystemUtilities.standardizedPath(for: $0) }
                bookmarkPathCache[record.id] = resolvedPath
            }
            if resolvedPath == path {
                return record
            }
        }
        return nil
    }

    private static func resolveBookmark(_ data: Data) -> URL? {
        var stale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            return url
        }
        stale = false
        return try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
    }

    private func makeBookmark(for url: URL) -> Data? {
        if let data = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return data
        }
        return try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private func saveRecord(_ record: FileRecord) throws {
        try database.write { db in
            try save(record, in: db)
        }
    }

    private func insertChunk(_ records: [FileRecord], in db: Database) throws {
        guard !records.isEmpty else {
            return
        }
        let rowSQL = "(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        let sql = """
            INSERT INTO files (
                id, file_inode, volume_uuid, current_path, file_name, file_extension,
                byte_size, created_at, modified_at, sha256, source_url, source_app,
                is_deleted, bookmark_data, needs_reindex
            ) VALUES \(Array(repeating: rowSQL, count: records.count).joined(separator: ", "))
            ON CONFLICT(id) DO UPDATE SET
                file_inode = excluded.file_inode,
                volume_uuid = excluded.volume_uuid,
                current_path = excluded.current_path,
                file_name = excluded.file_name,
                file_extension = excluded.file_extension,
                byte_size = excluded.byte_size,
                created_at = excluded.created_at,
                modified_at = excluded.modified_at,
                sha256 = excluded.sha256,
                source_url = excluded.source_url,
                source_app = excluded.source_app,
                is_deleted = excluded.is_deleted,
                bookmark_data = COALESCE(files.bookmark_data, excluded.bookmark_data),
                needs_reindex = excluded.needs_reindex
            """
        var arguments = StatementArguments()
        for record in records {
            arguments += [
                record.id, record.fileInode, record.volumeUUID, record.currentPath,
                record.fileName, record.fileExtension, record.byteSize, record.createdAt,
                record.modifiedAt, record.sha256, record.sourceURL, record.sourceApp,
                record.isDeleted, record.bookmarkData, record.needsReindex
            ]
        }
        try db.execute(sql: sql, arguments: arguments)
    }

    private func save(_ record: FileRecord, in db: Database) throws {
        try db.execute(literal: """
            INSERT INTO files (
                id, file_inode, volume_uuid, current_path, file_name, file_extension,
                byte_size, created_at, modified_at, sha256, source_url, source_app,
                is_deleted, bookmark_data, needs_reindex
            ) VALUES (
                \(record.id), \(record.fileInode), \(record.volumeUUID), \(record.currentPath),
                \(record.fileName), \(record.fileExtension), \(record.byteSize), \(record.createdAt),
                \(record.modifiedAt), \(record.sha256), \(record.sourceURL), \(record.sourceApp),
                \(record.isDeleted), \(record.bookmarkData), \(record.needsReindex)
            )
            ON CONFLICT(id) DO UPDATE SET
                file_inode = excluded.file_inode,
                volume_uuid = excluded.volume_uuid,
                current_path = excluded.current_path,
                file_name = excluded.file_name,
                file_extension = excluded.file_extension,
                byte_size = excluded.byte_size,
                created_at = excluded.created_at,
                modified_at = excluded.modified_at,
                sha256 = excluded.sha256,
                source_url = excluded.source_url,
                source_app = excluded.source_app,
                is_deleted = excluded.is_deleted,
                bookmark_data = COALESCE(files.bookmark_data, excluded.bookmark_data),
                needs_reindex = excluded.needs_reindex
            """)
    }

    private func upsertVolume(uuid: String, label: String?, isMounted: Bool) throws {
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO volumes (volume_uuid, label, is_mounted, last_seen_at)
                VALUES (\(uuid), \(label), \(isMounted), \(Date().timeIntervalSince1970))
                ON CONFLICT(volume_uuid) DO UPDATE SET
                    label = COALESCE(excluded.label, volumes.label),
                    is_mounted = excluded.is_mounted,
                    last_seen_at = excluded.last_seen_at
                """)
        }
    }

    private func isVolumeMounted(_ uuid: String) throws -> Bool {
        try database.queue.read { db in
            try SQLRequest<Bool>(
                literal: "SELECT is_mounted FROM volumes WHERE volume_uuid = \(uuid)"
            ).fetchOne(db) ?? true
        }
    }
}
