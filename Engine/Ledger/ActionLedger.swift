import Foundation
import GRDB
import Darwin

public struct MovePlan: Equatable, Sendable {
    public var source: URL
    public var destination: URL

    public init(source: URL, destination: URL) {
        self.source = source.standardizedFileURL
        self.destination = destination.standardizedFileURL
    }
}

public struct TrashPlan: Equatable, Sendable {
    public var source: URL

    public init(source: URL) {
        self.source = source.standardizedFileURL
    }
}

public enum LedgerError: Error, Equatable, Sendable {
    case emptyBatch
    case sourceMissing(String)
    case destinationAlreadyExists(String)
    case duplicateDestination(String)
    case insufficientSpace(required: Int64, available: Int64)
    case cloneFailed(String, Int32)
    case batchAlreadyReverted(String)
    case missingUndoPayload(String)
    case invalidLedgerBatch(String)
    case batchOperationFailed(batchID: String, operation: String, underlying: String)
}

public enum LedgerOperationType: String, Equatable, Sendable {
    case move
    case moveIntent = "move_intent"
    case moveCancelled = "move_cancelled"
    case moveAttentionRequired = "move_attention_required"
    case trash
    case trashIntent = "trash_intent"
    case trashCancelled = "trash_cancelled"
    case trashAttentionRequired = "trash_attention_required"
    case clone
    case cloneIntent = "clone_intent"
    case cloneCancelled = "clone_cancelled"
    case cloneAttentionRequired = "clone_attention_required"
    case contentChange = "content_change"
    case contentChangeIntent = "content_change_intent"
    case contentChangeCancelled = "content_change_cancelled"
    case contentChangeAttentionRequired = "content_change_attention_required"
    case create
    case createIntent = "create_intent"
    case createCancelled = "create_cancelled"
}

/// Per-entry undo state machine (review bug 1). Terminal states: undone / skipped / failed.
public enum EntryUndoState: String, Equatable, Sendable {
    case pending
    case undone
    case skipped
    case failed
}

public enum UndoConflictKind: Equatable, Sendable {
    /// A different file now sits at the original path.
    case nameTaken
    /// The file changed after the chore ran, so restoring would wipe later edits.
    case editedSince
}

public enum UndoConflictResolution: Equatable, Sendable {
    /// Restore next to the occupant as "name 2.ext" (default for nameTaken).
    case keepBoth
    /// Trash the occupant / overwrite later edits and restore. Never applied silently.
    case replace
    /// Leave the entry as it is; counts as skipped.
    case leaveIt
    /// Keep the user's later edits; do not restore the snapshot (default for editedSince).
    case keepEdits
}

public struct UndoConflict: Equatable, Sendable {
    public var entryID: String
    public var kind: UndoConflictKind
    public var sourcePath: String
}

public enum UndoEntryStatus: Equatable, Sendable {
    case ready
    case conflict(UndoConflictKind)
    case unavailable(String)
}

public struct UndoEntryPlan: Equatable, Sendable {
    public var entryID: String
    public var operationType: String
    public var sourcePath: String
    public var status: UndoEntryStatus
}

public struct UndoPlan: Equatable, Sendable {
    public var batchID: String
    public var entries: [UndoEntryPlan]

    public var readyCount: Int {
        entries.filter { $0.status == .ready }.count
    }
}

public struct UndoReport: Equatable, Sendable {
    public var undone: Int = 0
    public var skipped: Int = 0
    public var failed: Int = 0
    public var conflicts: [UndoConflict] = []
    public var unavailable: [String] = []
}

struct LedgerEntry: Equatable, Sendable {
    var id: String
    var batchID: String
    var operationType: String
    var sourcePath: String
    var destinationPath: String?
    var apfsClonePath: String?
    var fileID: String?
    var volumeUUID: String
    var inodeBefore: Int64
    var createdAt: Double
    var seq: Int64
    var undoState: String
    var trashedURL: String?
    var postChangeSize: Int64?
    var postChangeMtime: Double?
    var postChangeSHA256: String?

    init(row: Row) {
        id = row["id"]
        batchID = row["batch_id"]
        operationType = row["operation_type"]
        sourcePath = row["source_path"]
        destinationPath = row["destination_path"]
        apfsClonePath = row["apfs_clone_path"]
        fileID = row["file_id"]
        volumeUUID = row["volume_uuid"]
        inodeBefore = row["inode_before"]
        createdAt = row["created_at"]
        seq = row["seq"] ?? 0
        undoState = row["undo_state"] ?? "pending"
        trashedURL = row["trashed_url"]
        postChangeSize = row["post_change_size"]
        postChangeMtime = row["post_change_mtime"]
        postChangeSHA256 = row["post_change_sha256"]
    }
}

private struct PendingEntry {
    var operationType: LedgerOperationType
    var sourcePath: String
    var destinationPath: String?
    var apfsClonePath: String?
    var fileID: String?
    var volumeUUID: String
    var inodeBefore: Int64
    var trashedURL: String?
    var postChangeSize: Int64?
    var postChangeMtime: Double?
    var postChangeSHA256: String?
}

public final class ActionLedger: @unchecked Sendable {
    private let database: BrainDatabase
    private let fileManager: FileManager
    private let snapshotRoot: URL
    private let fileSystemTypeProvider: @Sendable (URL) -> String?
    private let cloneFileHandler: @Sendable (String, String) -> Int32
    private let availableCapacityProvider: @Sendable (URL) -> Int64?
    private let trashScanRootOverride: URL?

    public init(
        database: BrainDatabase,
        snapshotRoot: URL,
        fileManager: FileManager = .default,
        fileSystemTypeProvider: (@Sendable (URL) -> String?)? = nil,
        cloneFileHandler: (@Sendable (String, String) -> Int32)? = nil,
        availableCapacityProvider: (@Sendable (URL) -> Int64?)? = nil,
        trashScanRootOverride: URL? = nil
    ) {
        self.database = database
        self.snapshotRoot = snapshotRoot.standardizedFileURL
        self.fileManager = fileManager
        self.fileSystemTypeProvider = fileSystemTypeProvider ?? FileSystemUtilities.volumeFileSystemType
        self.cloneFileHandler = cloneFileHandler ?? { source, destination in
            clonefile(source, destination, 0)
        }
        self.availableCapacityProvider = availableCapacityProvider ?? FileSystemUtilities.availableCapacity
        self.trashScanRootOverride = trashScanRootOverride
    }

    private func wrapBatchError(_ error: Error, batchID: UUID, operation: String) -> Error {
        if let ledgerError = error as? LedgerError, case .batchOperationFailed = ledgerError {
            return ledgerError
        }
        return LedgerError.batchOperationFailed(
            batchID: batchID.uuidString,
            operation: operation,
            underlying: String(describing: error)
        )
    }

    // MARK: - Moves

    @discardableResult
    public func executeMoves(
        _ plans: [MovePlan],
        intentDescription: String,
        initiatedBy: String = "user"
    ) throws -> UUID {
        guard !plans.isEmpty else {
            throw LedgerError.emptyBatch
        }

        var destinations = Set<String>()
        for plan in plans {
            let sourcePath = FileSystemUtilities.standardizedPath(for: plan.source)
            let destinationPath = FileSystemUtilities.standardizedPath(for: plan.destination)
            guard fileManager.fileExists(atPath: sourcePath) else {
                throw LedgerError.sourceMissing(sourcePath)
            }
            guard !fileManager.fileExists(atPath: destinationPath) else {
                throw LedgerError.destinationAlreadyExists(destinationPath)
            }
            guard destinations.insert(destinationPath).inserted else {
                throw LedgerError.duplicateDestination(destinationPath)
            }
        }

        let batchID = UUID()
        do {
            try performValidatedMoves(plans, batchID: batchID, intentDescription: intentDescription, initiatedBy: initiatedBy)
        } catch {
            throw wrapBatchError(error, batchID: batchID, operation: "move")
        }

        return batchID
    }

    private func performValidatedMoves(
        _ plans: [MovePlan],
        batchID: UUID,
        intentDescription: String,
        initiatedBy: String
    ) throws {
        // Capture identities and write the batch plus every intent entry in ONE transaction
        // (review bug 14). Intents for the whole batch then exist even if the process dies mid-batch.
        var intents: [PendingEntry] = []
        intents.reserveCapacity(plans.count)
        for plan in plans {
            let identity = try FileSystemUtilities.captureFileIdentity(at: plan.source)
            intents.append(PendingEntry(
                operationType: .moveIntent,
                sourcePath: FileSystemUtilities.standardizedPath(for: plan.source),
                destinationPath: FileSystemUtilities.standardizedPath(for: plan.destination),
                apfsClonePath: nil,
                fileID: nil,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode,
                trashedURL: nil,
                postChangeSize: nil,
                postChangeMtime: nil,
                postChangeSHA256: nil
            ))
        }
        try insertBatchAndEntries(
            batchID: batchID,
            intentDescription: intentDescription,
            initiatedBy: initiatedBy,
            entries: intents
        )

        let completions = CompletionWriter()
        do {
        for plan in plans {
            let identity = try FileSystemUtilities.captureFileIdentity(at: plan.source)
            let sourcePath = FileSystemUtilities.standardizedPath(for: plan.source)
            let destinationPath = FileSystemUtilities.standardizedPath(for: plan.destination)

            do {
                try fileManager.moveItem(at: plan.source, to: plan.destination)
                completions.append(PendingEntry(
                    operationType: .move,
                    sourcePath: sourcePath,
                    destinationPath: destinationPath,
                    apfsClonePath: nil,
                    fileID: nil,
                    volumeUUID: identity.volumeUUID,
                    inodeBefore: identity.inode,
                    trashedURL: nil,
                    postChangeSize: nil,
                    postChangeMtime: nil,
                    postChangeSHA256: nil
                ))
                try flushCompletionsIfFull(completions, batchID: batchID)
            } catch {
                completions.append(PendingEntry(
                    operationType: .moveCancelled,
                    sourcePath: sourcePath,
                    destinationPath: destinationPath,
                    apfsClonePath: nil,
                    fileID: nil,
                    volumeUUID: identity.volumeUUID,
                    inodeBefore: identity.inode,
                    trashedURL: nil,
                    postChangeSize: nil,
                    postChangeMtime: nil,
                    postChangeSHA256: nil
                ))
                try flushAllCompletions(completions, batchID: batchID)
                throw error
            }
        }
        } catch {
            try flushAllCompletions(completions, batchID: batchID)
            throw error
        }
        try flushAllCompletions(completions, batchID: batchID)
    }

    // MARK: - Trash

    @discardableResult
    public func executeTrash(
        _ plans: [TrashPlan],
        intentDescription: String,
        initiatedBy: String = "user"
    ) throws -> UUID {
        guard !plans.isEmpty else {
            throw LedgerError.emptyBatch
        }

        for plan in plans {
            let sourcePath = FileSystemUtilities.standardizedPath(for: plan.source)
            guard fileManager.fileExists(atPath: sourcePath) else {
                throw LedgerError.sourceMissing(sourcePath)
            }
        }

        let batchID = UUID()
        do {
            try performValidatedTrash(plans, batchID: batchID, intentDescription: intentDescription, initiatedBy: initiatedBy)
        } catch {
            throw wrapBatchError(error, batchID: batchID, operation: "trash")
        }

        return batchID
    }

    private func performValidatedTrash(
        _ plans: [TrashPlan],
        batchID: UUID,
        intentDescription: String,
        initiatedBy: String
    ) throws {
        var intents: [PendingEntry] = []
        for plan in plans {
            let identity = try FileSystemUtilities.captureFileIdentity(at: plan.source)
            intents.append(PendingEntry(
                operationType: .trashIntent,
                sourcePath: FileSystemUtilities.standardizedPath(for: plan.source),
                destinationPath: nil,
                apfsClonePath: nil,
                fileID: nil,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode,
                trashedURL: nil,
                postChangeSize: nil,
                postChangeMtime: nil,
                postChangeSHA256: nil
            ))
        }
        try insertBatchAndEntries(
            batchID: batchID,
            intentDescription: intentDescription,
            initiatedBy: initiatedBy,
            entries: intents
        )

        let completions = CompletionWriter()
        do {
        for plan in plans {
            let identity = try FileSystemUtilities.captureFileIdentity(at: plan.source)
            let sourcePath = FileSystemUtilities.standardizedPath(for: plan.source)

            do {
                var resultingURL: NSURL?
                try fileManager.trashItem(at: plan.source, resultingItemURL: &resultingURL)
                completions.append(PendingEntry(
                    operationType: .trash,
                    sourcePath: sourcePath,
                    destinationPath: resultingURL?.path,
                    apfsClonePath: nil,
                    fileID: nil,
                    volumeUUID: identity.volumeUUID,
                    inodeBefore: identity.inode,
                    trashedURL: resultingURL?.path,
                    postChangeSize: nil,
                    postChangeMtime: nil,
                    postChangeSHA256: nil
                ))
                try flushCompletionsIfFull(completions, batchID: batchID)
            } catch {
                completions.append(PendingEntry(
                    operationType: .trashCancelled,
                    sourcePath: sourcePath,
                    destinationPath: nil,
                    apfsClonePath: nil,
                    fileID: nil,
                    volumeUUID: identity.volumeUUID,
                    inodeBefore: identity.inode,
                    trashedURL: nil,
                    postChangeSize: nil,
                    postChangeMtime: nil,
                    postChangeSHA256: nil
                ))
                try flushAllCompletions(completions, batchID: batchID)
                throw error
            }
        }
        } catch {
            try flushAllCompletions(completions, batchID: batchID)
            throw error
        }
        try flushAllCompletions(completions, batchID: batchID)
    }

    // MARK: - Content changes

    @discardableResult
    public func performContentChange(
        at url: URL,
        intentDescription: String,
        initiatedBy: String = "user",
        mutation: @Sendable (URL) throws -> Void
    ) throws -> UUID {
        let source = url.standardizedFileURL
        let sourcePath = FileSystemUtilities.standardizedPath(for: source)
        guard fileManager.fileExists(atPath: sourcePath) else {
            throw LedgerError.sourceMissing(sourcePath)
        }

        let batchID = UUID()
        do {
            try performContentChangeBatch(
                at: source,
                batchID: batchID,
                intentDescription: intentDescription,
                initiatedBy: initiatedBy,
                mutation: mutation
            )
        } catch {
            throw wrapBatchError(error, batchID: batchID, operation: "content_change")
        }

        return batchID
    }

    private func performContentChangeBatch(
        at source: URL,
        batchID: UUID,
        intentDescription: String,
        initiatedBy: String,
        mutation: @Sendable (URL) throws -> Void
    ) throws {
        let sourcePath = FileSystemUtilities.standardizedPath(for: source)
        let identity = try FileSystemUtilities.captureFileIdentity(at: source)
        let volumeSnapshotRoot = snapshotRootForFile(at: source)
        let cloneURL = volumeSnapshotRoot
            .appendingPathComponent(batchID.uuidString, isDirectory: true)
            .appendingPathComponent(UUID().uuidString + ".clone", isDirectory: false)
        let clonePath = FileSystemUtilities.standardizedPath(for: cloneURL)

        try fileManager.createDirectory(
            at: cloneURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try insertBatchAndEntries(
            batchID: batchID,
            intentDescription: intentDescription,
            initiatedBy: initiatedBy,
            entries: [PendingEntry(
                operationType: .cloneIntent,
                sourcePath: sourcePath,
                destinationPath: nil,
                apfsClonePath: clonePath,
                fileID: nil,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode,
                trashedURL: nil,
                postChangeSize: nil,
                postChangeMtime: nil,
                postChangeSHA256: nil
            )]
        )

        do {
            try createSafetyCopy(from: source, to: cloneURL)
            try insertEntry(
                batchID: batchID,
                operationType: .clone,
                sourcePath: sourcePath,
                apfsClonePath: clonePath,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode
            )
        } catch {
            cleanupFailedSafetyCopy(at: cloneURL)
            _ = try? insertEntry(
                batchID: batchID,
                operationType: .cloneCancelled,
                sourcePath: sourcePath,
                apfsClonePath: clonePath,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode
            )
            throw error
        }

        try insertEntry(
            batchID: batchID,
            operationType: .contentChangeIntent,
            sourcePath: sourcePath,
            apfsClonePath: clonePath,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
        )

        // Atomic write protocol (review bug 6): the mutation edits a working copy in the same
        // directory, which is then fsynced and atomically swapped in with replaceItemAt.
        // A crash mid-write leaves the original file untouched.
        let workingCopy = source.deletingLastPathComponent()
            .appendingPathComponent(".dowse-work-\(UUID().uuidString)", isDirectory: false)
        do {
            try fileManager.copyItem(at: source, to: workingCopy)
            try mutation(workingCopy)
            try fsyncFile(at: workingCopy)
            _ = try fileManager.replaceItemAt(source, withItemAt: workingCopy)
            if fileManager.fileExists(atPath: workingCopy.path) {
                _ = try? fileManager.removeItem(at: workingCopy)
            }

            let postIdentity = try FileSystemUtilities.captureFileIdentity(at: source)
            let postSHA = try FileIdentityStore.sha256Hex(for: source)
            try insertEntry(
                batchID: batchID,
                operationType: .contentChange,
                sourcePath: sourcePath,
                apfsClonePath: clonePath,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode,
                postChangeSize: postIdentity.byteSize,
                postChangeMtime: postIdentity.modifiedAt.timeIntervalSince1970,
                postChangeSHA256: postSHA
            )
        } catch {
            if fileManager.fileExists(atPath: workingCopy.path) {
                _ = try? fileManager.removeItem(at: workingCopy)
            }
            _ = try? insertEntry(
                batchID: batchID,
                operationType: .contentChangeCancelled,
                sourcePath: sourcePath,
                apfsClonePath: clonePath,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode
            )
            throw error
        }
    }

    private func fsyncFile(at url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        #if os(macOS)
        _ = fcntl(handle.fileDescriptor, F_FULLFSYNC)
        #else
        _ = fsync(handle.fileDescriptor)
        #endif
    }

    // MARK: - Undo

    /// Analyzes a batch for the undo sheet without changing anything on disk (DESIGN.md §6).
    /// One batch in the History view.
    public struct BatchSummary: Equatable, Sendable {
        public let id: String
        public let intentDescription: String
        public let createdAt: Double
        public let entryCount: Int
        public let isReverted: Bool
    }

    /// Recent batches, newest first, for History.
    /// A file created by a chore: content already staged atomically at `staging`,
    /// moved into `destination` by the ledger so the batch record covers placement.
    public struct CreationPlan: Equatable, Sendable {
        public var staging: URL
        public var destination: URL

        public init(staging: URL, destination: URL) {
            self.staging = staging
            self.destination = destination
        }
    }

    /// Creation batches: files that did not exist before the chore. Undo means moving
    /// the created file to the trash — but only when it still matches the fingerprint
    /// recorded at creation; a file the user edited since is a conflict, never silently
    /// destroyed (same contract as content_change).
    @discardableResult
    public func executeCreation(
        _ plans: [CreationPlan],
        intentDescription: String,
        initiatedBy: String = "user"
    ) throws -> UUID {
        guard !plans.isEmpty else {
            throw LedgerError.emptyBatch
        }
        var destinations = Set<String>()
        for plan in plans {
            let destinationPath = FileSystemUtilities.standardizedPath(for: plan.destination)
            let stagingPath = FileSystemUtilities.standardizedPath(for: plan.staging)
            guard fileManager.fileExists(atPath: stagingPath) else {
                throw LedgerError.sourceMissing(stagingPath)
            }
            guard !fileManager.fileExists(atPath: destinationPath) else {
                throw LedgerError.destinationAlreadyExists(destinationPath)
            }
            guard destinations.insert(destinationPath).inserted else {
                throw LedgerError.duplicateDestination(destinationPath)
            }
        }

        let batchID = UUID()
        do {
            try insertBatchAndEntries(
                batchID: batchID,
                intentDescription: intentDescription,
                initiatedBy: initiatedBy,
                entries: try plans.map { plan in
                    let stagingIdentity = try FileSystemUtilities.captureFileIdentity(at: plan.staging)
                    return PendingEntry(
                        operationType: .createIntent,
                        sourcePath: FileSystemUtilities.standardizedPath(for: plan.staging),
                        destinationPath: FileSystemUtilities.standardizedPath(for: plan.destination),
                        apfsClonePath: nil,
                        fileID: nil,
                        volumeUUID: stagingIdentity.volumeUUID,
                        inodeBefore: stagingIdentity.inode,
                        trashedURL: nil,
                        postChangeSize: nil,
                        postChangeMtime: nil,
                        postChangeSHA256: nil
                    )
                }
            )
            for plan in plans {
                let destinationPath = FileSystemUtilities.standardizedPath(for: plan.destination)
                try fileManager.createDirectory(at: plan.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.moveItem(at: plan.staging, to: plan.destination)
                let identity = try FileSystemUtilities.captureFileIdentity(at: plan.destination)
                let sha = try? FileIdentityStore.sha256Hex(for: plan.destination)
                try insertEntry(
                    batchID: batchID,
                    operationType: .create,
                    sourcePath: destinationPath,
                    destinationPath: destinationPath,
                    volumeUUID: identity.volumeUUID,
                    inodeBefore: identity.inode,
                    postChangeSize: identity.byteSize,
                    postChangeSHA256: sha
                )
            }
        } catch {
            throw wrapBatchError(error, batchID: batchID, operation: "create")
        }
        return batchID
    }

    public func recentBatches(limit: Int = 50) throws -> [BatchSummary] {
        try database.queue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT b.id, b.intent_description, b.applied_at, b.is_reverted,
                           COUNT(e.id) AS entry_count
                    FROM ledger_batches b
                    LEFT JOIN ledger_entries e ON e.batch_id = b.id AND e.operation_type IN ('move', 'trash', 'content_change', 'create')
                    GROUP BY b.id
                    ORDER BY b.applied_at DESC
                    LIMIT ?
                    """,
                arguments: [limit]
            ).map { row in
                BatchSummary(
                    id: row["id"],
                    intentDescription: row["intent_description"],
                    createdAt: row["applied_at"],
                    entryCount: row["entry_count"],
                    isReverted: (row["is_reverted"] as Int) != 0
                )
            }
        }
    }

    public func planUndo(batchID: UUID) throws -> UndoPlan {
        let entries = try pendingUndoableEntries(batchID: batchID)
        var plans: [UndoEntryPlan] = []
        for entry in entries {
            plans.append(UndoEntryPlan(
                entryID: entry.id,
                operationType: entry.operationType,
                sourcePath: entry.sourcePath,
                status: analyzeUndo(entry)
            ))
        }
        return UndoPlan(batchID: batchID.uuidString, entries: plans)
    }

    /// Idempotent, resumable undo (review bug 1). Entries already undone are skipped, so a
    /// stopped undo can simply be run again. Conflicts are never resolved destructively unless
    /// the caller passes an explicit resolution for that entry (review bugs 2 and 3).
    @discardableResult
    public func undo(
        batchID: UUID,
        resolutions: [String: UndoConflictResolution] = [:]
    ) throws -> UndoReport {
        let batchIDString = batchID.uuidString
        try setBatchUndoStatus("in_progress", batchID: batchIDString)
        var report = UndoReport()

        let entries = try pendingUndoableEntries(batchID: batchID)
        for entry in entries {
            let analysis = analyzeUndo(entry)
            switch analysis {
            case .unavailable(let reason):
                report.unavailable.append("\(entry.sourcePath): \(reason)")
                report.failed += 1
                try updateEntryUndoState(entry.id, state: .failed)
                continue
            case .conflict(let kind):
                report.conflicts.append(UndoConflict(entryID: entry.id, kind: kind, sourcePath: entry.sourcePath))
                let resolution = resolutions[entry.id] ?? defaultResolution(for: kind)
                if resolution == .leaveIt || resolution == .keepEdits {
                    try updateEntryUndoState(entry.id, state: .skipped)
                    report.skipped += 1
                    continue
                }
                try executeUndo(entry, resolution: resolution, report: &report)
            case .ready:
                try executeUndo(entry, resolution: nil, report: &report)
            }
        }

        let remaining = try pendingUndoableEntries(batchID: batchID)
        if remaining.isEmpty {
            try setBatchUndoStatus("completed", batchID: batchIDString)
            try database.write { db in
                try db.execute(
                    literal: "UPDATE ledger_batches SET is_reverted = 1 WHERE id = \(batchIDString)"
                )
            }
        }
        return report
    }

    private func defaultResolution(for kind: UndoConflictKind) -> UndoConflictResolution {
        switch kind {
        case .nameTaken:
            return .keepBoth
        case .editedSince:
            return .keepEdits
        }
    }

    private func analyzeUndo(_ entry: LedgerEntry) -> UndoEntryStatus {
        switch LedgerOperationType(rawValue: entry.operationType) {
        case .move, .trash:
            let currentLocation = entry.operationType == LedgerOperationType.move.rawValue
                ? entry.destinationPath
                : (entry.trashedURL ?? entry.destinationPath)
            guard let currentLocation else {
                return .unavailable("no location recorded")
            }
            let fileIsAtCurrent = fileManager.fileExists(atPath: currentLocation)
            let fileIsAtSource = fileManager.fileExists(atPath: entry.sourcePath)
            if fileIsAtCurrent {
                if fileIsAtSource,
                   FileSystemUtilities.inode(for: URL(fileURLWithPath: entry.sourcePath))
                       != FileSystemUtilities.inode(for: URL(fileURLWithPath: currentLocation)) {
                    return .conflict(.nameTaken)
                }
                return .ready
            }
            if fileIsAtSource {
                // Already back where it started; nothing left to do.
                return .ready
            }
            return .unavailable("file is gone")
        case .contentChange:
            guard fileManager.fileExists(atPath: entry.sourcePath) else {
                return .unavailable("file is gone")
            }
            guard let clonePath = entry.apfsClonePath, fileManager.fileExists(atPath: clonePath) else {
                return .unavailable("safety copy is missing")
            }
            if fingerprintMatches(entry) {
                return .ready
            }
            return .conflict(.editedSince)
        case .create:
            let createdPath = entry.destinationPath ?? entry.sourcePath
            guard fileManager.fileExists(atPath: createdPath) else {
                // Already gone — nothing left to undo, which is a successful no-op.
                return .ready
            }
            if creationFingerprintMatches(entry, path: createdPath) {
                return .ready
            }
            return .conflict(.editedSince)
        default:
            return .unavailable("unsupported operation")
        }
    }

    /// Creation fingerprints key on the destination path rather than the source.
    private func creationFingerprintMatches(_ entry: LedgerEntry, path: String) -> Bool {
        guard let size = entry.postChangeSize else {
            return true
        }
        guard let identity = try? FileSystemUtilities.captureFileIdentity(at: URL(fileURLWithPath: path)) else {
            return false
        }
        guard identity.byteSize == size else {
            return false
        }
        if let expectedSHA = entry.postChangeSHA256,
           let liveSHA = try? FileIdentityStore.sha256Hex(for: URL(fileURLWithPath: path)),
           liveSHA != expectedSHA {
            return false
        }
        return true
    }

    /// True when the live file still matches the post-chore fingerprint recorded in the ledger.
    private func fingerprintMatches(_ entry: LedgerEntry) -> Bool {
        guard let size = entry.postChangeSize else {
            return true
        }
        guard let identity = try? FileSystemUtilities.captureFileIdentity(at: URL(fileURLWithPath: entry.sourcePath)) else {
            return false
        }
        guard identity.byteSize == size else {
            return false
        }
        if let expectedSHA = entry.postChangeSHA256,
           let liveSHA = try? FileIdentityStore.sha256Hex(for: URL(fileURLWithPath: entry.sourcePath)),
           liveSHA != expectedSHA {
            return false
        }
        return true
    }

    private func executeUndo(
        _ entry: LedgerEntry,
        resolution: UndoConflictResolution?,
        report: inout UndoReport
    ) throws {
        do {
            switch LedgerOperationType(rawValue: entry.operationType) {
            case .move:
                guard let destinationPath = entry.destinationPath else {
                    throw LedgerError.missingUndoPayload(entry.id)
                }
                try undoMoveLike(entry, currentLocation: destinationPath, resolution: resolution)
            case .trash:
                guard let trashLocation = entry.trashedURL ?? entry.destinationPath else {
                    throw LedgerError.missingUndoPayload(entry.id)
                }
                try undoMoveLike(entry, currentLocation: trashLocation, resolution: resolution)
            case .contentChange:
                guard let clonePath = entry.apfsClonePath else {
                    throw LedgerError.missingUndoPayload(entry.id)
                }
                try restoreSafetyCopy(
                    from: URL(fileURLWithPath: clonePath),
                    to: URL(fileURLWithPath: entry.sourcePath)
                )
            case .create:
                let createdPath = entry.destinationPath ?? entry.sourcePath
                if fileManager.fileExists(atPath: createdPath) {
                    var resultingURL: NSURL?
                    try fileManager.trashItem(at: URL(fileURLWithPath: createdPath), resultingItemURL: &resultingURL)
                }
            default:
                break
            }
            try updateEntryUndoState(entry.id, state: .undone)
            report.undone += 1
        } catch {
            try? updateEntryUndoState(entry.id, state: .failed)
            report.failed += 1
        }
    }

    private func undoMoveLike(
        _ entry: LedgerEntry,
        currentLocation: String,
        resolution: UndoConflictResolution?
    ) throws {
        let sourceURL = URL(fileURLWithPath: entry.sourcePath)
        let currentURL = URL(fileURLWithPath: currentLocation)

        guard fileManager.fileExists(atPath: currentLocation) else {
            if fileManager.fileExists(atPath: entry.sourcePath) {
                // Already back at the original path; treat as done.
                return
            }
            throw LedgerError.missingUndoPayload(currentLocation)
        }

        var targetURL = sourceURL
        if fileManager.fileExists(atPath: entry.sourcePath),
           FileSystemUtilities.inode(for: sourceURL) != FileSystemUtilities.inode(for: currentURL) {
            switch resolution ?? .keepBoth {
            case .keepBoth:
                targetURL = uniquifiedURL(beside: sourceURL)
            case .replace:
                var resultingURL: NSURL?
                try fileManager.trashItem(at: sourceURL, resultingItemURL: &resultingURL)
            case .leaveIt, .keepEdits:
                return
            }
        } else if fileManager.fileExists(atPath: entry.sourcePath) {
            // Same inode at both paths: nothing to move.
            return
        }

        try fileManager.createDirectory(
            at: targetURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fileManager.moveItem(at: currentURL, to: targetURL)
    }

    private func uniquifiedURL(beside url: URL) -> URL {
        let directory = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var counter = 2
        while true {
            let candidateName = ext.isEmpty ? "\(name) \(counter)" : "\(name) \(counter).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }

    private func pendingUndoableEntries(batchID: UUID) throws -> [LedgerEntry] {
        try database.queue.read { db in
            try Row.fetchAll(
                db,
                SQLRequest<Row>(literal: """
                    SELECT * FROM ledger_entries
                    WHERE batch_id = \(batchID.uuidString)
                    AND operation_type IN ('move', 'trash', 'content_change', 'create')
                    AND undo_state = 'pending'
                    ORDER BY seq DESC
                    """)
            ).map(LedgerEntry.init(row:))
        }
    }

    private func updateEntryUndoState(_ entryID: String, state: EntryUndoState) throws {
        try database.write { db in
            try db.execute(
                literal: "UPDATE ledger_entries SET undo_state = \(state.rawValue) WHERE id = \(entryID)"
            )
        }
    }

    private func setBatchUndoStatus(_ status: String, batchID: String) throws {
        try database.write { db in
            try db.execute(
                literal: "UPDATE ledger_batches SET undo_status = \(status) WHERE id = \(batchID)"
            )
        }
    }

    // MARK: - Crash recovery

    @discardableResult
    public func recoverIncompleteOperations() throws -> Int {
        let entries = try database.queue.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM ledger_entries WHERE operation_type LIKE '%_intent' ORDER BY rowid"
            ).map(LedgerEntry.init(row:))
        }

        var recoveredCount = 0
        for intent in entries {
            let baseType: LedgerOperationType
            let cancelledType: LedgerOperationType
            let attentionType: LedgerOperationType

            switch LedgerOperationType(rawValue: intent.operationType) {
            case .moveIntent:
                baseType = .move
                cancelledType = .moveCancelled
                attentionType = .moveAttentionRequired
            case .trashIntent:
                baseType = .trash
                cancelledType = .trashCancelled
                attentionType = .trashAttentionRequired
            case .cloneIntent:
                baseType = .clone
                cancelledType = .cloneCancelled
                attentionType = .cloneAttentionRequired
            case .contentChangeIntent:
                baseType = .contentChange
                cancelledType = .contentChangeCancelled
                attentionType = .contentChangeAttentionRequired
            default:
                continue
            }

            if try hasTerminalEntry(for: intent, completedType: baseType, cancelledType: cancelledType, attentionType: attentionType) {
                continue
            }

            switch baseType {
            case .move:
                let sourceExists = fileManager.fileExists(atPath: intent.sourcePath)
                let destinationExists = intent.destinationPath.map { fileManager.fileExists(atPath: $0) } ?? false
                if !sourceExists && destinationExists {
                    try insertTerminalRecoveryEntry(for: intent, type: .move)
                } else if sourceExists && !destinationExists {
                    try insertTerminalRecoveryEntry(for: intent, type: .moveCancelled)
                } else {
                    try insertTerminalRecoveryEntry(for: intent, type: .moveAttentionRequired)
                }
            case .trash:
                if fileManager.fileExists(atPath: intent.sourcePath) {
                    try insertTerminalRecoveryEntry(for: intent, type: .trashCancelled)
                } else if let trashedURL = findTrashedItem(inode: intent.inodeBefore) {
                    try insertTerminalRecoveryEntry(for: intent, type: .trash, destinationPath: trashedURL.path)
                } else {
                    try insertTerminalRecoveryEntry(for: intent, type: .trashAttentionRequired)
                }
            case .clone:
                if let clonePath = intent.apfsClonePath, fileManager.fileExists(atPath: clonePath) {
                    try insertTerminalRecoveryEntry(for: intent, type: .clone)
                } else {
                    try insertTerminalRecoveryEntry(for: intent, type: .cloneCancelled)
                }
            case .contentChange:
                // Atomic-write recovery (review bug 6): with replaceItemAt the original file is
                // either untouched (same inode: the mutation never landed, so the operation is
                // cancelled and restorable from the clone) or fully swapped in (new inode: complete).
                let cloneExists = intent.apfsClonePath.map { fileManager.fileExists(atPath: $0) } ?? false
                let currentInode = FileSystemUtilities.inode(for: URL(fileURLWithPath: intent.sourcePath))
                if cloneExists, currentInode == intent.inodeBefore {
                    try insertTerminalRecoveryEntry(for: intent, type: .contentChangeCancelled)
                } else if cloneExists, currentInode != nil {
                    try insertTerminalRecoveryEntry(for: intent, type: .contentChange)
                } else {
                    try insertTerminalRecoveryEntry(for: intent, type: .contentChangeAttentionRequired)
                }
            default:
                continue
            }
            recoveredCount += 1
        }
        return recoveredCount
    }

    // MARK: - Entry insertion (batched)

    func insertBatch(id: UUID, intentDescription: String, initiatedBy: String) throws {
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO ledger_batches (id, intent_description, initiated_by, applied_at, is_reverted)
                VALUES (\(id.uuidString), \(intentDescription), \(initiatedBy), \(Date().timeIntervalSince1970), 0)
                """)
        }
    }

    /// Batch row plus all intent entries in one write transaction (review bug 14).
    private func insertBatchAndEntries(
        batchID: UUID,
        intentDescription: String,
        initiatedBy: String,
        entries: [PendingEntry]
    ) throws {
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO ledger_batches (id, intent_description, initiated_by, applied_at, is_reverted)
                VALUES (\(batchID.uuidString), \(intentDescription), \(initiatedBy), \(Date().timeIntervalSince1970), 0)
                """)
            var seq = (try SQLRequest<Int64>(
                literal: "SELECT COALESCE(MAX(seq), 0) FROM ledger_entries WHERE batch_id = \(batchID.uuidString)"
            ).fetchOne(db) ?? 0)
            for entry in entries {
                seq += 1
                try insertEntryRow(db, batchID: batchID, seq: seq, entry: entry)
            }
        }
    }

    @discardableResult
    func insertEntry(
        batchID: UUID,
        operationType: LedgerOperationType,
        sourcePath: String,
        destinationPath: String? = nil,
        apfsClonePath: String? = nil,
        fileID: String? = nil,
        volumeUUID: String,
        inodeBefore: Int64,
        trashedURL: String? = nil,
        postChangeSize: Int64? = nil,
        postChangeMtime: Double? = nil,
        postChangeSHA256: String? = nil
    ) throws -> UUID {
        let entry = PendingEntry(
            operationType: operationType,
            sourcePath: sourcePath,
            destinationPath: destinationPath,
            apfsClonePath: apfsClonePath,
            fileID: fileID,
            volumeUUID: volumeUUID,
            inodeBefore: inodeBefore,
            trashedURL: trashedURL,
            postChangeSize: postChangeSize,
            postChangeMtime: postChangeMtime,
            postChangeSHA256: postChangeSHA256
        )
        let id = UUID()
        try database.write { db in
            var seq = (try SQLRequest<Int64>(
                literal: "SELECT COALESCE(MAX(seq), 0) FROM ledger_entries WHERE batch_id = \(batchID.uuidString)"
            ).fetchOne(db) ?? 0)
            seq += 1
            try insertEntryRow(db, batchID: batchID, seq: seq, entry: entry, id: id)
        }
        return id
    }

    private func insertEntryRow(
        _ db: Database,
        batchID: UUID,
        seq: Int64,
        entry: PendingEntry,
        id: UUID = UUID()
    ) throws {
        try db.execute(literal: """
            INSERT INTO ledger_entries (
                id, batch_id, operation_type, source_path, destination_path, apfs_clone_path,
                file_id, volume_uuid, inode_before, created_at,
                seq, undo_state, trashed_url, post_change_size, post_change_mtime, post_change_sha256
            ) VALUES (
                \(id.uuidString), \(batchID.uuidString), \(entry.operationType.rawValue), \(entry.sourcePath),
                \(entry.destinationPath), \(entry.apfsClonePath), \(entry.fileID), \(entry.volumeUUID),
                \(entry.inodeBefore), \(Date().timeIntervalSince1970),
                \(seq), 'pending', \(entry.trashedURL), \(entry.postChangeSize), \(entry.postChangeMtime),
                \(entry.postChangeSHA256)
            )
            """)
    }

    /// Buffers completion entries and flushes them in chunks so large batches write few transactions.
    private final class CompletionWriter {
        var buffer: [PendingEntry] = []
        let chunkSize = 200

        func append(_ entry: PendingEntry) {
            buffer.append(entry)
        }

        var isFull: Bool {
            buffer.count >= chunkSize
        }

        var isEmpty: Bool {
            buffer.isEmpty
        }

        func drain() -> [PendingEntry] {
            let out = buffer
            buffer.removeAll(keepingCapacity: true)
            return out
        }
    }

    private func flushCompletionsIfFull(_ writer: CompletionWriter, batchID: UUID) throws {
        guard writer.isFull else {
            return
        }
        try flushAllCompletions(writer, batchID: batchID)
    }

    private func flushAllCompletions(_ writer: CompletionWriter, batchID: UUID) throws {
        guard !writer.isEmpty else {
            return
        }
        let entries = writer.drain()
        try database.write { db in
            var seq = (try SQLRequest<Int64>(
                literal: "SELECT COALESCE(MAX(seq), 0) FROM ledger_entries WHERE batch_id = \(batchID.uuidString)"
            ).fetchOne(db) ?? 0)
            for entry in entries {
                seq += 1
                try insertEntryRow(db, batchID: batchID, seq: seq, entry: entry)
            }
        }
    }

    // MARK: - Recovery helpers

    private func hasTerminalEntry(
        for intent: LedgerEntry,
        completedType: LedgerOperationType,
        cancelledType: LedgerOperationType,
        attentionType: LedgerOperationType
    ) throws -> Bool {
        try database.queue.read { db in
            let count = try SQLRequest<Int>(literal: """
                SELECT COUNT(*) FROM ledger_entries
                WHERE batch_id = \(intent.batchID)
                AND source_path = \(intent.sourcePath)
                AND operation_type IN (
                    \(completedType.rawValue), \(cancelledType.rawValue), \(attentionType.rawValue)
                )
                """).fetchOne(db) ?? 0
            return count > 0
        }
    }

    private func insertTerminalRecoveryEntry(
        for intent: LedgerEntry,
        type: LedgerOperationType,
        destinationPath: String? = nil
    ) throws {
        guard let batchID = UUID(uuidString: intent.batchID) else {
            throw LedgerError.invalidLedgerBatch(intent.batchID)
        }
        try insertEntry(
            batchID: batchID,
            operationType: type,
            sourcePath: intent.sourcePath,
            destinationPath: destinationPath ?? intent.destinationPath,
            apfsClonePath: intent.apfsClonePath,
            fileID: intent.fileID,
            volumeUUID: intent.volumeUUID,
            inodeBefore: intent.inodeBefore,
            trashedURL: type == .trash ? (destinationPath ?? intent.destinationPath) : nil
        )
    }

    // MARK: - Safety copies

    /// Snapshots live on the same volume as the file whenever possible, so clonefile actually
    /// clones instead of copying gigabytes onto the internal disk (review bug 7). Falls back to
    /// the configured snapshot root when the volume root is not writable.
    private func snapshotRootForFile(at url: URL) -> URL {
        guard let mountPoint = FileSystemUtilities.volumeMountPoint(for: url),
              let fileVolume = FileSystemUtilities.volumeUUID(for: url) else {
            return snapshotRoot
        }
        let mountURL = URL(fileURLWithPath: mountPoint, isDirectory: true)
        guard FileSystemUtilities.volumeUUID(for: mountURL) == fileVolume else {
            return snapshotRoot
        }
        let candidate = mountURL.appendingPathComponent(".dowse-snapshots", isDirectory: true)
        do {
            try fileManager.createDirectory(at: candidate, withIntermediateDirectories: true)
            return candidate
        } catch {
            return snapshotRoot
        }
    }

    private func createSafetyCopy(from source: URL, to destination: URL) throws {
        let sourcePath = source.path
        let destinationPath = destination.path
        let sourceFileSystem = fileSystemTypeProvider(source)
        let sourceVolume = FileSystemUtilities.volumeUUID(for: source)
        let destinationVolume = FileSystemUtilities.volumeUUID(for: destination.deletingLastPathComponent())

        if sourceFileSystem == "apfs", sourceVolume == destinationVolume {
            errno = 0
            if cloneFileHandler(sourcePath, destinationPath) == 0 {
                return
            }
            let code = errno
            if code != EXDEV {
                throw LedgerError.cloneFailed(sourcePath, code)
            }
        }

        let size = Int64((try? FileSystemUtilities.captureFileIdentity(at: source).byteSize) ?? 0)
        let margin = max(Int64(1_048_576), size / 20)
        let required = size + margin
        if let available = availableCapacityProvider(destination.deletingLastPathComponent()),
           available < required {
            throw LedgerError.insufficientSpace(required: required, available: available)
        }
        try fileManager.copyItem(at: source, to: destination)
    }

    private func cleanupFailedSafetyCopy(at cloneURL: URL) {
        if fileManager.fileExists(atPath: cloneURL.path) {
            _ = try? fileManager.removeItem(at: cloneURL)
        }
        let batchSnapshotDirectory = cloneURL.deletingLastPathComponent()
        if (try? fileManager.contentsOfDirectory(atPath: batchSnapshotDirectory.path).isEmpty) == true {
            _ = try? fileManager.removeItem(at: batchSnapshotDirectory)
        }
    }

    private func restoreSafetyCopy(from snapshot: URL, to destination: URL) throws {
        guard fileManager.fileExists(atPath: snapshot.path) else {
            throw LedgerError.missingUndoPayload(snapshot.path)
        }

        if fileManager.fileExists(atPath: destination.path) {
            let temporaryURL = snapshot.deletingLastPathComponent()
                .appendingPathComponent("restore-\(UUID().uuidString)")
            try createSafetyCopy(from: snapshot, to: temporaryURL)
            defer {
                if fileManager.fileExists(atPath: temporaryURL.path) {
                    _ = try? fileManager.removeItem(at: temporaryURL)
                }
            }
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporaryURL)
        } else {
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try createSafetyCopy(from: snapshot, to: destination)
        }
    }

    private func findTrashedItem(inode: Int64) -> URL? {
        let trashURL = trashScanRootOverride
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
        guard let children = try? fileManager.contentsOfDirectory(
            at: trashURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return children.first { FileSystemUtilities.inode(for: $0) == inode }
    }
}
