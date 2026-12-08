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
    }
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
        try insertBatch(id: batchID, intentDescription: intentDescription, initiatedBy: initiatedBy)

        for plan in plans {
            let identity = try FileSystemUtilities.captureFileIdentity(at: plan.source)
            let sourcePath = FileSystemUtilities.standardizedPath(for: plan.source)
            let destinationPath = FileSystemUtilities.standardizedPath(for: plan.destination)
            try insertEntry(
                batchID: batchID,
                operationType: .moveIntent,
                sourcePath: sourcePath,
                destinationPath: destinationPath,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode
            )

            do {
                try fileManager.moveItem(at: plan.source, to: plan.destination)
                try insertEntry(
                    batchID: batchID,
                    operationType: .move,
                    sourcePath: sourcePath,
                    destinationPath: destinationPath,
                    volumeUUID: identity.volumeUUID,
                    inodeBefore: identity.inode
                )
            } catch {
                _ = try? insertEntry(
                    batchID: batchID,
                    operationType: .moveCancelled,
                    sourcePath: sourcePath,
                    destinationPath: destinationPath,
                    volumeUUID: identity.volumeUUID,
                    inodeBefore: identity.inode
                )
                throw error
            }
        }
    }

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
        try insertBatch(id: batchID, intentDescription: intentDescription, initiatedBy: initiatedBy)

        for plan in plans {
            let identity = try FileSystemUtilities.captureFileIdentity(at: plan.source)
            let sourcePath = FileSystemUtilities.standardizedPath(for: plan.source)
            try insertEntry(
                batchID: batchID,
                operationType: .trashIntent,
                sourcePath: sourcePath,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode
            )

            do {
                var resultingURL: NSURL?
                try fileManager.trashItem(at: plan.source, resultingItemURL: &resultingURL)
                try insertEntry(
                    batchID: batchID,
                    operationType: .trash,
                    sourcePath: sourcePath,
                    destinationPath: resultingURL?.path,
                    volumeUUID: identity.volumeUUID,
                    inodeBefore: identity.inode
                )
            } catch {
                _ = try? insertEntry(
                    batchID: batchID,
                    operationType: .trashCancelled,
                    sourcePath: sourcePath,
                    volumeUUID: identity.volumeUUID,
                    inodeBefore: identity.inode
                )
                throw error
            }
        }
    }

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
        let cloneURL = snapshotRoot
            .appendingPathComponent(batchID.uuidString, isDirectory: true)
            .appendingPathComponent(UUID().uuidString + ".clone", isDirectory: false)
        let clonePath = FileSystemUtilities.standardizedPath(for: cloneURL)

        try fileManager.createDirectory(
            at: cloneURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try insertBatch(id: batchID, intentDescription: intentDescription, initiatedBy: initiatedBy)
        try insertEntry(
            batchID: batchID,
            operationType: .cloneIntent,
            sourcePath: sourcePath,
            apfsClonePath: clonePath,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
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
            if fileManager.fileExists(atPath: cloneURL.path) {
                _ = try? fileManager.removeItem(at: cloneURL)
            }
            let batchSnapshotDirectory = cloneURL.deletingLastPathComponent()
            if (try? fileManager.contentsOfDirectory(atPath: batchSnapshotDirectory.path).isEmpty) == true {
                _ = try? fileManager.removeItem(at: batchSnapshotDirectory)
            }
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

        do {
            try mutation(source)
            try insertEntry(
                batchID: batchID,
                operationType: .contentChange,
                sourcePath: sourcePath,
                apfsClonePath: clonePath,
                volumeUUID: identity.volumeUUID,
                inodeBefore: identity.inode
            )
        } catch {
            _ = try? restoreSafetyCopy(from: cloneURL, to: source)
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

    public func undo(batchID: UUID) throws {
        let batchIDString = batchID.uuidString
        let isReverted = try database.queue.read { db in
            try SQLRequest<Bool>(
                literal: "SELECT is_reverted FROM ledger_batches WHERE id = \(batchIDString)"
            ).fetchOne(db)
        }
        guard isReverted == false else {
            throw LedgerError.batchAlreadyReverted(batchIDString)
        }

        let entries = try database.queue.read { db in
            try Row.fetchAll(
                db,
                SQLRequest<Row>(literal: """
                    SELECT * FROM ledger_entries
                    WHERE batch_id = \(batchIDString)
                    AND operation_type IN ('move', 'trash', 'content_change')
                    ORDER BY rowid DESC
                    """)
            ).map(LedgerEntry.init(row:))
        }

        for entry in entries {
            switch LedgerOperationType(rawValue: entry.operationType) {
            case .move:
                guard let destinationPath = entry.destinationPath else {
                    throw LedgerError.missingUndoPayload(entry.id)
                }
                try fileManager.moveItem(
                    at: URL(fileURLWithPath: destinationPath),
                    to: URL(fileURLWithPath: entry.sourcePath)
                )
            case .trash:
                guard let destinationPath = entry.destinationPath else {
                    throw LedgerError.missingUndoPayload(entry.id)
                }
                try fileManager.moveItem(
                    at: URL(fileURLWithPath: destinationPath),
                    to: URL(fileURLWithPath: entry.sourcePath)
                )
            case .contentChange:
                guard let clonePath = entry.apfsClonePath else {
                    throw LedgerError.missingUndoPayload(entry.id)
                }
                try restoreSafetyCopy(
                    from: URL(fileURLWithPath: clonePath),
                    to: URL(fileURLWithPath: entry.sourcePath)
                )
            default:
                continue
            }
        }

        try database.queue.write { db in
            try db.execute(
                literal: "UPDATE ledger_batches SET is_reverted = 1 WHERE id = \(batchIDString)"
            )
        }
    }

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
                if let clonePath = intent.apfsClonePath, fileManager.fileExists(atPath: clonePath) {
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

    func insertBatch(id: UUID, intentDescription: String, initiatedBy: String) throws {
        try database.queue.write { db in
            try db.execute(literal: """
                INSERT INTO ledger_batches (id, intent_description, initiated_by, applied_at, is_reverted)
                VALUES (\(id.uuidString), \(intentDescription), \(initiatedBy), \(Date().timeIntervalSince1970), 0)
                """)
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
        inodeBefore: Int64
    ) throws -> UUID {
        let id = UUID()
        try database.queue.write { db in
            try db.execute(literal: """
                INSERT INTO ledger_entries (
                    id, batch_id, operation_type, source_path, destination_path, apfs_clone_path,
                    file_id, volume_uuid, inode_before, created_at
                ) VALUES (
                    \(id.uuidString), \(batchID.uuidString), \(operationType.rawValue), \(sourcePath),
                    \(destinationPath), \(apfsClonePath), \(fileID), \(volumeUUID), \(inodeBefore),
                    \(Date().timeIntervalSince1970)
                )
                """)
        }
        return id
    }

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
            inodeBefore: intent.inodeBefore
        )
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

    private func restoreSafetyCopy(from snapshot: URL, to destination: URL) throws {
        guard fileManager.fileExists(atPath: snapshot.path) else {
            throw LedgerError.missingUndoPayload(snapshot.path)
        }

        if fileManager.fileExists(atPath: destination.path) {
            let temporaryURL = snapshotRoot.appendingPathComponent("restore-\(UUID().uuidString)")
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
