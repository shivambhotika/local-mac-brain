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
        bookmarkData: Data? = nil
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
            bookmarkData: row["bookmark_data"]
        )
    }
}

public enum FileIdentityError: Error, Equatable, Sendable {
    case unreadableHash(String)
}

public final class FileIdentityStore: @unchecked Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    @discardableResult
    public func registerFile(at url: URL) throws -> FileRecord {
        let capture = try FileSystemUtilities.captureFileIdentity(at: url)
        try upsertVolume(uuid: capture.volumeUUID, label: capture.volumeLabel, isMounted: true)

        if var existing = try findByBookmark(for: capture.path)
            ?? findByInode(volumeUUID: capture.volumeUUID, inode: capture.inode)
            ?? findByPath(capture.path) {
            let contentIdentityChanged = existing.fileInode != capture.inode
                || existing.byteSize != capture.byteSize
                || existing.modifiedAt != capture.modifiedAt.timeIntervalSince1970
            if contentIdentityChanged {
                existing.sha256 = nil
            }
            existing.fileInode = capture.inode
            existing.volumeUUID = capture.volumeUUID
            existing.currentPath = capture.path
            existing.fileName = capture.fileName
            existing.fileExtension = capture.fileExtension
            existing.byteSize = capture.byteSize
            existing.modifiedAt = capture.modifiedAt.timeIntervalSince1970
            existing.isDeleted = false
            if existing.bookmarkData == nil {
                existing.bookmarkData = makeBookmark(for: url)
            }
            try save(existing)
            return existing
        }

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
            bookmarkData: makeBookmark(for: url)
        )
        try save(record)
        return record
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
            try save(record)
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

    public func ensureSHA256(forFileAt url: URL) throws -> String {
        let capture = try FileSystemUtilities.captureFileIdentity(at: url)
        guard var record = try findByPath(capture.path) else {
            throw FileSystemIdentityError.missingFile(capture.path)
        }
        if let sha256 = record.sha256 {
            return sha256
        }
        let digest = try Self.sha256Hex(for: URL(fileURLWithPath: capture.path))
        record.sha256 = digest
        try save(record)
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

    private func findByInode(volumeUUID: String, inode: Int64) throws -> FileRecord? {
        try database.queue.read { db in
            try Row.fetchOne(
                db,
                SQLRequest<Row>(literal: """
                    SELECT * FROM files
                    WHERE volume_uuid = \(volumeUUID) AND file_inode = \(inode)
                    LIMIT 1
                    """)
            ).map(FileRecord.init(row:))
        }
    }

    private func findByPath(_ path: String) throws -> FileRecord? {
        try database.queue.read { db in
            try Row.fetchOne(
                db,
                SQLRequest<Row>(literal: "SELECT * FROM files WHERE current_path = \(path) LIMIT 1")
            ).map(FileRecord.init(row:))
        }
    }

    private func findByBookmark(for path: String) throws -> FileRecord? {
        let rows = try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM files WHERE bookmark_data IS NOT NULL")
        }

        for row in rows {
            let record = FileRecord(row: row)
            guard let bookmarkData = record.bookmarkData else {
                continue
            }
            if let resolved = Self.resolveBookmark(bookmarkData),
               FileSystemUtilities.standardizedPath(for: resolved) == path {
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

    private func save(_ record: FileRecord) throws {
        try database.queue.write { db in
            try db.execute(literal: """
                INSERT INTO files (
                    id, file_inode, volume_uuid, current_path, file_name, file_extension,
                    byte_size, created_at, modified_at, sha256, source_url, source_app,
                    is_deleted, bookmark_data
                ) VALUES (
                    \(record.id), \(record.fileInode), \(record.volumeUUID), \(record.currentPath),
                    \(record.fileName), \(record.fileExtension), \(record.byteSize), \(record.createdAt),
                    \(record.modifiedAt), \(record.sha256), \(record.sourceURL), \(record.sourceApp),
                    \(record.isDeleted), \(record.bookmarkData)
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
                    bookmark_data = excluded.bookmark_data
                """)
        }
    }

    private func upsertVolume(uuid: String, label: String?, isMounted: Bool) throws {
        try database.queue.write { db in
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
