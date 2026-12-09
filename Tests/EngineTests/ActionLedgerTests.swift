import Foundation
import GRDB
import Testing
@testable import Engine

@Test("Move batch undoes by moving files back")
func moveBatchUndo() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let source = workspace.appendingPathComponent("move-me.txt")
        let destinationDirectory = workspace.appendingPathComponent("Destination", isDirectory: true)
        let destination = destinationDirectory.appendingPathComponent("move-me.txt")
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try writeTestFile(source, contents: "move me")

        let batchID = try ledger.executeMoves(
            [MovePlan(source: source, destination: destination)],
            intentDescription: "Move one file"
        )
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(FileManager.default.fileExists(atPath: destination.path))

        try ledger.undo(batchID: batchID)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try String(contentsOf: source, encoding: .utf8) == "move me")
    }
}

@Test("Trash batch uses Trash and undo restores the file")
func trashBatchUndo() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let source = workspace.appendingPathComponent("trash-me-\(UUID().uuidString).txt")
        try writeTestFile(source, contents: "trash me")

        let batchID = try ledger.executeTrash(
            [TrashPlan(source: source)],
            intentDescription: "Trash one file"
        )
        #expect(!FileManager.default.fileExists(atPath: source.path))

        try ledger.undo(batchID: batchID)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try String(contentsOf: source, encoding: .utf8) == "trash me")
    }
}

@Test("Content change clones first and undo restores original bytes")
func contentChangeCloneAndUndo() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let snapshotRoot = workspace.appendingPathComponent("snapshots", isDirectory: true)
        let ledger = ActionLedger(database: database, snapshotRoot: snapshotRoot)
        let file = workspace.appendingPathComponent("change-me.txt")
        try writeTestFile(file, contents: "original bytes")

        let batchID = try ledger.performContentChange(
            at: file,
            intentDescription: "Change bytes"
        ) { url in
            try Data("changed bytes".utf8).write(to: url)
        }

        #expect(try String(contentsOf: file, encoding: .utf8) == "changed bytes")
        let snapshotFiles = try FileManager.default.contentsOfDirectory(
            at: snapshotRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        #expect(snapshotFiles.isEmpty == false)

        try ledger.undo(batchID: batchID)
        #expect(try String(contentsOf: file, encoding: .utf8) == "original bytes")
    }
}

@Test("Non-APFS fallback makes a full copy without calling clonefile")
func nonAPFSFallbackUsesFullCopy() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(
            database: database,
            snapshotRoot: workspace.appendingPathComponent("snapshots"),
            fileSystemTypeProvider: { _ in "exfat" },
            cloneFileHandler: { _, _ in -1 }
        )
        let file = workspace.appendingPathComponent("copy-first.txt")
        try writeTestFile(file, contents: "original")

        let batchID = try ledger.performContentChange(
            at: file,
            intentDescription: "Change on non-APFS"
        ) { url in
            try Data("changed".utf8).write(to: url)
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "changed")

        try ledger.undo(batchID: batchID)
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
    }
}


@Test("Safety-copy creation refuses when free space is short")
func insufficientSpacePreventsContentChange() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let snapshotRoot = workspace.appendingPathComponent("snapshots")
        let ledger = ActionLedger(
            database: database,
            snapshotRoot: snapshotRoot,
            fileSystemTypeProvider: { _ in "exfat" },
            availableCapacityProvider: { _ in 0 }
        )
        let file = workspace.appendingPathComponent("low-space.txt")
        try writeTestFile(file, contents: "important")

        #expect(throws: LedgerError.self) {
            _ = try ledger.performContentChange(at: file, intentDescription: "Edit without space") { url in
                try Data("changed".utf8).write(to: url)
            }
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "important")
        let snapshotFiles = try FileManager.default.contentsOfDirectory(atPath: snapshotRoot.path)
        #expect(snapshotFiles.isEmpty)
    }
}

@Test("A 1000-file move batch undoes in one call", .timeLimit(.minutes(1)))
func thousandFileBatchUndo() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let sourceDirectory = workspace.appendingPathComponent("Sources", isDirectory: true)
        let destinationDirectory = workspace.appendingPathComponent("Destinations", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        var plans: [MovePlan] = []
        plans.reserveCapacity(1000)
        for index in 0..<1000 {
            let source = sourceDirectory.appendingPathComponent("file-\(index).txt")
            try Data("x".utf8).write(to: source)
            plans.append(MovePlan(
                source: source,
                destination: destinationDirectory.appendingPathComponent("file-\(index).txt")
            ))
        }

        let batchID = try ledger.executeMoves(plans, intentDescription: "Move 1000 files")
        #expect(try FileManager.default.contentsOfDirectory(atPath: destinationDirectory.path).count == 1000)

        try ledger.undo(batchID: batchID)
        #expect(try FileManager.default.contentsOfDirectory(atPath: sourceDirectory.path).count == 1000)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destinationDirectory.path).isEmpty)
    }
}

@Test("Crash between move and completion write is recoverable")
func interruptedMoveIsRecoverable() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let source = workspace.appendingPathComponent("crash-move.txt")
        let destinationDirectory = workspace.appendingPathComponent("Destination", isDirectory: true)
        let destination = destinationDirectory.appendingPathComponent("crash-move.txt")
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try writeTestFile(source, contents: "recover me")

        let batchID = UUID()
        try ledger.insertBatch(id: batchID, intentDescription: "Interrupted move", initiatedBy: "test")
        let identity = try FileSystemUtilities.captureFileIdentity(at: source)
        try ledger.insertEntry(
            batchID: batchID,
            operationType: .moveIntent,
            sourcePath: source.path,
            destinationPath: destination.path,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
        )

        try FileManager.default.moveItem(at: source, to: destination)
        #expect(try ledger.recoverIncompleteOperations() == 1)

        try ledger.undo(batchID: batchID)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }
}

@Test("Crash before move starts is recovered as cancelled")
func interruptedMoveBeforeExecutionIsCancelled() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let source = workspace.appendingPathComponent("not-yet-moved.txt")
        let destination = workspace.appendingPathComponent("destination.txt")
        try writeTestFile(source, contents: "still here")

        let batchID = UUID()
        try ledger.insertBatch(id: batchID, intentDescription: "Interrupted before move", initiatedBy: "test")
        let identity = try FileSystemUtilities.captureFileIdentity(at: source)
        try ledger.insertEntry(
            batchID: batchID,
            operationType: .moveIntent,
            sourcePath: source.path,
            destinationPath: destination.path,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
        )

        #expect(try ledger.recoverIncompleteOperations() == 1)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }
}

func requireBatchID(_ error: Error, fileID: String = #fileID, line: Int = #line) throws -> UUID {
    guard case LedgerError.batchOperationFailed(let batchIDString, _, _) = error,
          let batchID = UUID(uuidString: batchIDString) else {
        throw error
    }
    return batchID
}

@Test("Mid-batch move failure throws an error containing the batch ID and the batch can be undone")
func midBatchMoveFailureIncludesBatchID() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let first = workspace.appendingPathComponent("first.txt")
        let second = workspace.appendingPathComponent("second.txt")
        let destinationDirectory = workspace.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try writeTestFile(first, contents: "first")
        try writeTestFile(second, contents: "second")

        let goodPlan = MovePlan(source: first, destination: destinationDirectory.appendingPathComponent("first.txt"))
        // The destination parent for the second move does not exist, so moveItem fails mid-batch.
        let failingPlan = MovePlan(
            source: second,
            destination: workspace.appendingPathComponent("MissingParent", isDirectory: true).appendingPathComponent("second.txt")
        )

        do {
            _ = try ledger.executeMoves([goodPlan, failingPlan], intentDescription: "Half-failing batch")
            Issue.record("Batch unexpectedly succeeded")
        } catch {
            let batchID = try requireBatchID(error)
            #expect(FileManager.default.fileExists(atPath: goodPlan.destination.path))
            #expect(!FileManager.default.fileExists(atPath: first.path))

            try ledger.undo(batchID: batchID)
            #expect(FileManager.default.fileExists(atPath: first.path))
            #expect(try String(contentsOf: first, encoding: .utf8) == "first")
        }
    }
}

@Test("Mid-batch trash failure throws an error containing the batch ID")
func midBatchTrashFailureIncludesBatchID() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let file = workspace.appendingPathComponent("trash-twice-\(UUID().uuidString).txt")
        try writeTestFile(file, contents: "trash me")

        // The same file twice: validation passes, the first trash succeeds, the second fails mid-batch.
        let plans = [TrashPlan(source: file), TrashPlan(source: file)]
        do {
            _ = try ledger.executeTrash(plans, intentDescription: "Half-failing trash batch")
            Issue.record("Batch unexpectedly succeeded")
        } catch {
            let batchID = try requireBatchID(error)
            try ledger.undo(batchID: batchID)
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }
}

@Test("Content-change mutation failure throws an error containing the batch ID and leaves original bytes")
func contentChangeFailureIncludesBatchID() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let file = workspace.appendingPathComponent("mutate.txt")
        try writeTestFile(file, contents: "original")

        struct MutationFailure: Error {}
        do {
            _ = try ledger.performContentChange(at: file, intentDescription: "Failing mutation") { _ in
                throw MutationFailure()
            }
            Issue.record("Content change unexpectedly succeeded")
        } catch {
            _ = try requireBatchID(error)
            #expect(try String(contentsOf: file, encoding: .utf8) == "original")
        }
    }
}

@Test("Crash before trash starts is recovered as cancelled")
func interruptedTrashBeforeExecutionIsCancelled() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let source = workspace.appendingPathComponent("not-yet-trashed.txt")
        try writeTestFile(source, contents: "still here")

        let batchID = UUID()
        try ledger.insertBatch(id: batchID, intentDescription: "Interrupted before trash", initiatedBy: "test")
        let identity = try FileSystemUtilities.captureFileIdentity(at: source)
        try ledger.insertEntry(
            batchID: batchID,
            operationType: .trashIntent,
            sourcePath: source.path,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
        )

        #expect(try ledger.recoverIncompleteOperations() == 1)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try String(contentsOf: source, encoding: .utf8) == "still here")
    }
}

@Test("Crash after trash but before completion entry recovers and undoes")
func interruptedTrashAfterExecutionRecoversAndUndoes() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let simulatedTrash = workspace.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: simulatedTrash, withIntermediateDirectories: true)
        let ledger = ActionLedger(
            database: database,
            snapshotRoot: workspace.appendingPathComponent("snapshots"),
            trashScanRootOverride: simulatedTrash
        )
        let source = workspace.appendingPathComponent("crash-trash-\(UUID().uuidString).txt")
        try writeTestFile(source, contents: "trash recovery")

        let batchID = UUID()
        try ledger.insertBatch(id: batchID, intentDescription: "Interrupted trash", initiatedBy: "test")
        let identity = try FileSystemUtilities.captureFileIdentity(at: source)
        try ledger.insertEntry(
            batchID: batchID,
            operationType: .trashIntent,
            sourcePath: source.path,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
        )

        // Simulate the file reaching the Trash before the crash. A move preserves the inode,
        // which is exactly what the recovery scan matches on.
        try FileManager.default.moveItem(at: source, to: simulatedTrash.appendingPathComponent(source.lastPathComponent))
        #expect(!FileManager.default.fileExists(atPath: source.path))

        #expect(try ledger.recoverIncompleteOperations() == 1)

        try ledger.undo(batchID: batchID)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try String(contentsOf: source, encoding: .utf8) == "trash recovery")
    }
}

@Test("Crash before content change starts is recovered as cancelled")
func interruptedContentChangeBeforeExecutionIsCancelled() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let source = workspace.appendingPathComponent("not-yet-changed.txt")
        try writeTestFile(source, contents: "original")

        let batchID = UUID()
        try ledger.insertBatch(id: batchID, intentDescription: "Interrupted before clone", initiatedBy: "test")
        let identity = try FileSystemUtilities.captureFileIdentity(at: source)
        let clonePath = workspace.appendingPathComponent("snapshots").appendingPathComponent(batchID.uuidString).appendingPathComponent("never-created.clone").path
        try ledger.insertEntry(
            batchID: batchID,
            operationType: .cloneIntent,
            sourcePath: source.path,
            apfsClonePath: clonePath,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
        )

        #expect(try ledger.recoverIncompleteOperations() == 1)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try String(contentsOf: source, encoding: .utf8) == "original")
    }
}

@Test("Crash after content mutation but before completion entry recovers and undoes")
func interruptedContentChangeAfterMutationRecoversAndUndoes() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let snapshotRoot = workspace.appendingPathComponent("snapshots", isDirectory: true)
        let ledger = ActionLedger(database: database, snapshotRoot: snapshotRoot)
        let source = workspace.appendingPathComponent("crash-change.txt")
        try writeTestFile(source, contents: "original bytes")

        let batchID = UUID()
        try ledger.insertBatch(id: batchID, intentDescription: "Interrupted content change", initiatedBy: "test")
        let identity = try FileSystemUtilities.captureFileIdentity(at: source)

        let cloneDirectory = snapshotRoot.appendingPathComponent(batchID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: cloneDirectory, withIntermediateDirectories: true)
        let cloneURL = cloneDirectory.appendingPathComponent("safety.clone")
        try FileManager.default.copyItem(at: source, to: cloneURL)

        try ledger.insertEntry(
            batchID: batchID,
            operationType: .cloneIntent,
            sourcePath: source.path,
            apfsClonePath: cloneURL.path,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
        )
        try ledger.insertEntry(
            batchID: batchID,
            operationType: .clone,
            sourcePath: source.path,
            apfsClonePath: cloneURL.path,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
        )
        try ledger.insertEntry(
            batchID: batchID,
            operationType: .contentChangeIntent,
            sourcePath: source.path,
            apfsClonePath: cloneURL.path,
            volumeUUID: identity.volumeUUID,
            inodeBefore: identity.inode
        )

        // The mutation lands atomically (new inode, as replaceItemAt produces), then the
        // process "crashes" before the completion entry.
        try Data("mutated bytes".utf8).write(to: source, options: [.atomic])
        #expect(try String(contentsOf: source, encoding: .utf8) == "mutated bytes")

        #expect(try ledger.recoverIncompleteOperations() == 1)

        try ledger.undo(batchID: batchID)
        #expect(try String(contentsOf: source, encoding: .utf8) == "original bytes")
    }
}

// MARK: - Milestone 2 bug-fix tests

@Test("Undo resumes after being stopped partway")
func undoResumesAfterPartialStop() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let destinationDirectory = workspace.appendingPathComponent("Dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        var plans: [MovePlan] = []
        for index in 0..<5 {
            let source = workspace.appendingPathComponent("file-\(index).txt")
            try writeTestFile(source, contents: "content-\(index)")
            plans.append(MovePlan(source: source, destination: destinationDirectory.appendingPathComponent("file-\(index).txt")))
        }
        let batchID = try ledger.executeMoves(plans, intentDescription: "Move five")

        // Simulate a stopped undo: the first two entries in undo order (seq DESC) are already undone.
        let rows = try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT id FROM ledger_entries WHERE operation_type = 'move' ORDER BY seq DESC LIMIT 2")
        }
        for row in rows {
            let id: String = row["id"]
            try database.write { db in
                try db.execute(literal: "UPDATE ledger_entries SET undo_state = 'undone' WHERE id = \(id)")
            }
        }
        // Move those two files back manually to match the simulated state.
        for index in 3..<5 {
            let original = workspace.appendingPathComponent("file-\(index).txt")
            let moved = destinationDirectory.appendingPathComponent("file-\(index).txt")
            try FileManager.default.moveItem(at: moved, to: original)
        }

        let report = try ledger.undo(batchID: batchID)
        #expect(report.undone == 3)
        #expect(report.failed == 0)
        for index in 0..<5 {
            #expect(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("file-\(index).txt").path))
        }

        // Idempotent: running undo again changes nothing and does not throw.
        let second = try ledger.undo(batchID: batchID)
        #expect(second.undone == 0)
        #expect(second.failed == 0)
    }
}

@Test("Undo of a content chore after a later edit is a conflict, never an overwrite")
func undoContentChangeAfterLaterEditConflicts() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let file = workspace.appendingPathComponent("doc.txt")
        try writeTestFile(file, contents: "original")

        let batchID = try ledger.performContentChange(at: file, intentDescription: "chore") { url in
            try Data("chore output".utf8).write(to: url)
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "chore output")

        // The user edits the file after the chore.
        try Data("user later edit".utf8).write(to: file, options: [.atomic])

        let report = try ledger.undo(batchID: batchID)
        #expect(report.conflicts.isEmpty == false)
        #expect(report.conflicts.first?.kind == .editedSince)
        // Default resolution keeps the user's edits; the snapshot is never restored over them.
        #expect(try String(contentsOf: file, encoding: .utf8) == "user later edit")

        // An explicit replace resolution is the only way the snapshot comes back.
        guard let entryID = report.conflicts.first?.entryID else {
            Issue.record("missing conflict entry")
            return
        }
        // The first pass skipped the entry; re-mark it pending as the undo sheet would for a chosen resolution.
        try database.write { db in
            try db.execute(literal: "UPDATE ledger_entries SET undo_state = 'pending' WHERE id = \(entryID)")
        }
        let second = try ledger.undo(batchID: batchID, resolutions: [entryID: .replace])
        #expect(second.undone == 1)
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
    }
}

@Test("Undo with the original path occupied keeps both files")
func undoMoveWithOccupiedSourceKeepsBoth() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let source = workspace.appendingPathComponent("report.txt")
        let destinationDirectory = workspace.appendingPathComponent("Dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let destination = destinationDirectory.appendingPathComponent("report.txt")
        try writeTestFile(source, contents: "the original file")

        let batchID = try ledger.executeMoves(
            [MovePlan(source: source, destination: destination)],
            intentDescription: "Move report"
        )

        // A different file now sits at the original path.
        try writeTestFile(source, contents: "a newer different file")

        let report = try ledger.undo(batchID: batchID)
        #expect(report.conflicts.first?.kind == .nameTaken)
        #expect(report.undone == 1)
        // Keep both: the occupant is untouched, the moved file returns as "report 2.txt".
        #expect(try String(contentsOf: source, encoding: .utf8) == "a newer different file")
        let keptBoth = workspace.appendingPathComponent("report 2.txt")
        #expect(FileManager.default.fileExists(atPath: keptBoth.path))
        #expect(try String(contentsOf: keptBoth, encoding: .utf8) == "the original file")
    }
}

@Test("Undo order follows seq even when rowids are out of order")
func undoOrderFollowsSeq() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))

        // Two moves whose undo order matters: file1 A->B, file2 C->A.
        // Correct undo order (file2 first) frees A before file1 returns; wrong order hits a conflict.
        let pathA = workspace.appendingPathComponent("a.txt")
        let pathB = workspace.appendingPathComponent("b.txt")
        let pathC = workspace.appendingPathComponent("c.txt")
        try writeTestFile(pathA, contents: "file one")
        try writeTestFile(pathC, contents: "file two")

        let batchID = UUID()
        try ledger.insertBatch(id: batchID, intentDescription: "swap-ish", initiatedBy: "test")
        let identityA = try FileSystemUtilities.captureFileIdentity(at: pathA)
        let identityC = try FileSystemUtilities.captureFileIdentity(at: pathC)

        // Perform the moves manually.
        try FileManager.default.moveItem(at: pathA, to: pathB)
        try FileManager.default.moveItem(at: pathC, to: pathA)

        // Insert completion entries with rowids in the WRONG order:
        // seq 2 (must undo first) inserted before seq 1.
        let firstInserted = try ledger.insertEntry(
            batchID: batchID,
            operationType: .move,
            sourcePath: pathC.path,
            destinationPath: pathA.path,
            volumeUUID: identityC.volumeUUID,
            inodeBefore: identityC.inode
        )
        let secondInserted = try ledger.insertEntry(
            batchID: batchID,
            operationType: .move,
            sourcePath: pathA.path,
            destinationPath: pathB.path,
            volumeUUID: identityA.volumeUUID,
            inodeBefore: identityA.inode
        )
        // Force seqs out of rowid order: the later-rowid entry gets the LOWER seq.
        try database.write { db in
            try db.execute(literal: "UPDATE ledger_entries SET seq = 2 WHERE id = \(firstInserted.uuidString)")
            try db.execute(literal: "UPDATE ledger_entries SET seq = 1 WHERE id = \(secondInserted.uuidString)")
        }

        let report = try ledger.undo(batchID: batchID)
        // With seq ordering (2 first: c.txt goes back to c, then b.txt back to a) there is no conflict.
        #expect(report.conflicts.isEmpty)
        #expect(report.undone == 2)
        #expect(try String(contentsOf: pathA, encoding: .utf8) == "file one")
        #expect(try String(contentsOf: pathC, encoding: .utf8) == "file two")
    }
}

@Test("A batch of 1000 moves writes in 10 or fewer transactions")
func thousandMovesUseFewTransactions() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
        let sourceDirectory = workspace.appendingPathComponent("Sources", isDirectory: true)
        let destinationDirectory = workspace.appendingPathComponent("Destinations", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        var plans: [MovePlan] = []
        for index in 0..<1000 {
            let source = sourceDirectory.appendingPathComponent("f-\(index).txt")
            try Data("x".utf8).write(to: source)
            plans.append(MovePlan(source: source, destination: destinationDirectory.appendingPathComponent("f-\(index).txt")))
        }

        database.resetWriteTransactionCount()
        _ = try ledger.executeMoves(plans, intentDescription: "Move 1000")
        let count = database.writeTransactionCount
        #expect(count <= 10, "expected <= 10 write transactions, got \(count)")
    }
}

// MARK: - DMG volume tests (bugs 7 and 11); skipped silently when hdiutil is unavailable

private func withMountedDMG<T>(_ workspace: URL, _ body: (URL) throws -> T) throws -> T? {
    let dmg = workspace.appendingPathComponent("test.dmg")
    let create = Process()
    create.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    create.arguments = ["create", "-size", "10m", "-fs", "APFS", "-volname", "DowseTestVol", dmg.path]
    create.standardOutput = FileHandle.nullDevice
    create.standardError = FileHandle.nullDevice
    do {
        try create.run()
        create.waitUntilExit()
    } catch {
        return nil
    }
    guard create.terminationStatus == 0 else { return nil }

    let attach = Process()
    attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    attach.arguments = ["attach", dmg.path, "-nobrowse", "-quiet"]
    try? attach.run()
    attach.waitUntilExit()
    guard attach.terminationStatus == 0 else { return nil }

    let mountPoint = URL(fileURLWithPath: "/Volumes/DowseTestVol", isDirectory: true)
    defer {
        let detach = Process()
        detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        detach.arguments = ["detach", mountPoint.path, "-quiet", "-force"]
        try? detach.run()
        detach.waitUntilExit()
    }
    return try body(mountPoint)
}

@Test("Snapshot of a file on an external volume is created on the same volume")
func snapshotStaysOnSameVolume() throws {
    try withTemporaryWorkspace { workspace in
        let mounted = try withMountedDMG(workspace) { mountPoint -> Bool in
            let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
            let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
            let file = mountPoint.appendingPathComponent("external.txt")
            try writeTestFile(file, contents: "external content")

            let batchID = try ledger.performContentChange(at: file, intentDescription: "change external") { url in
                try Data("changed".utf8).write(to: url)
            }
            _ = batchID
            let snapshotsDir = mountPoint.appendingPathComponent(".dowse-snapshots", isDirectory: true)
            return FileManager.default.fileExists(atPath: snapshotsDir.path)
        }
        guard let outcome = mounted else { return } // hdiutil unavailable; skip
        #expect(outcome == true)
    }
}

@Test("Trash and undo on an external volume restore from that volume's Trashes")
func trashUndoOnExternalVolume() throws {
    try withTemporaryWorkspace { workspace in
        let mounted = try withMountedDMG(workspace) { mountPoint -> Bool in
            let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
            let ledger = ActionLedger(database: database, snapshotRoot: workspace.appendingPathComponent("snapshots"))
            let file = mountPoint.appendingPathComponent("trashme-\(UUID().uuidString).txt")
            try writeTestFile(file, contents: "external trash")

            let batchID = try ledger.executeTrash([TrashPlan(source: file)], intentDescription: "trash external")
            #expect(!FileManager.default.fileExists(atPath: file.path))

            try ledger.undo(batchID: batchID)
            return FileManager.default.fileExists(atPath: file.path)
        }
        guard let outcome = mounted else { return } // hdiutil unavailable; skip
        #expect(outcome == true)
    }
}
