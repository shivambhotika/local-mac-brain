import Foundation
import GRDB

/// Disk usage snapshot for Settings → Storage.
public struct StorageUsageReport: Sendable, Equatable {
    public var indexBytes: Int64
    public var walBytes: Int64
    public var snapshotBytes: Int64
    public var thumbnailBytes: Int64
    public var modelBytes: Int64

    public var totalBytes: Int64 {
        indexBytes + walBytes + snapshotBytes + thumbnailBytes + modelBytes
    }
}

/// Result of running safe, reversible storage maintenance.
public struct MaintenanceResult: Sendable, Equatable {
    public var expiredSnapshotsRemoved: Int
    public var evictedThumbnailsRemoved: Int
    public var bytesReclaimed: Int64
    public var vacuumRan: Bool
}

/// Enforces Dowse's disk budgets safely:
/// - Thumbnail cache capped at 500 MB (LRU oldest-first eviction).
/// - Undo snapshots older than 14 days expired cleanly.
/// - SQLite `incremental_vacuum` + passive WAL checkpoint only when requested/idle.
public struct StorageMaintenance: Sendable {
    public static let defaultThumbnailCapBytes: Int64 = 500 * 1024 * 1024
    public static let defaultSnapshotRetentionDays: Double = 14

    private let database: BrainDatabase
    private let databasePath: String
    private let snapshotRoot: URL
    private let thumbnailRoot: URL
    private let modelRoot: URL

    public init(
        database: BrainDatabase,
        databasePath: String,
        snapshotRoot: URL,
        thumbnailRoot: URL,
        modelRoot: URL
    ) {
        self.database = database
        self.databasePath = databasePath
        self.snapshotRoot = snapshotRoot
        self.thumbnailRoot = thumbnailRoot
        self.modelRoot = modelRoot
    }

    public func usageReport() -> StorageUsageReport {
        StorageUsageReport(
            indexBytes: Self.fileSize(at: databasePath),
            walBytes: Self.fileSize(at: databasePath + "-wal"),
            snapshotBytes: Self.directorySize(at: snapshotRoot),
            thumbnailBytes: Self.directorySize(at: thumbnailRoot),
            modelBytes: Self.directorySize(at: modelRoot)
        )
    }

    public func runMaintenance(
        thumbnailCapBytes: Int64 = defaultThumbnailCapBytes,
        snapshotRetentionDays: Double = defaultSnapshotRetentionDays,
        now: Date = Date()
    ) -> MaintenanceResult {
        var reclaimed: Int64 = 0
        let expiredCount = expireOldSnapshots(olderThanDays: snapshotRetentionDays, now: now, bytesReclaimed: &reclaimed)
        let evictedCount = enforceThumbnailCap(capBytes: thumbnailCapBytes, bytesReclaimed: &reclaimed)

        var vacuumRan = false
        do {
            try database.queue.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA incremental_vacuum(200);")
                _ = try Row.fetchOne(db, sql: "PRAGMA wal_checkpoint(PASSIVE);")
            }
            vacuumRan = true
        } catch {
            vacuumRan = false
        }

        return MaintenanceResult(
            expiredSnapshotsRemoved: expiredCount,
            evictedThumbnailsRemoved: evictedCount,
            bytesReclaimed: reclaimed,
            vacuumRan: vacuumRan
        )
    }

    private func expireOldSnapshots(olderThanDays days: Double, now: Date, bytesReclaimed: inout Int64) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: snapshotRoot.path) else { return 0 }
        let cutoff = now.timeIntervalSince1970 - days * 86_400
        var removed = 0
        guard let enumerator = fm.enumerator(
            at: snapshotRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let mtime = values.contentModificationDate?.timeIntervalSince1970,
                  mtime < cutoff else { continue }
            let size = Int64(values.fileSize ?? 0)
            if (try? fm.removeItem(at: url)) != nil {
                bytesReclaimed += size
                removed += 1
            }
        }
        return removed
    }

    private func enforceThumbnailCap(capBytes: Int64, bytesReclaimed: inout Int64) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: thumbnailRoot.path) else { return 0 }
        struct Entry { let url: URL; let size: Int64; let mtime: TimeInterval }
        var entries: [Entry] = []
        var total: Int64 = 0

        guard let enumerator = fm.enumerator(
            at: thumbnailRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            entries.append(Entry(url: url, size: size, mtime: mtime))
            total += size
        }

        guard total > capBytes else { return 0 }
        var removed = 0
        for entry in entries.sorted(by: { $0.mtime < $1.mtime }) {
            guard total > capBytes else { break }
            if (try? fm.removeItem(at: entry.url)) != nil {
                total -= entry.size
                bytesReclaimed += entry.size
                removed += 1
            }
        }
        return removed
    }

    private static func fileSize(at path: String) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
    }

    private static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
