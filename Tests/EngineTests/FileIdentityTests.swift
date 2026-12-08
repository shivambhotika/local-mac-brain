import Foundation
import Testing
@testable import Engine

@Test("Rename keeps the same file record")
func renameKeepsSameFileRecord() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let store = FileIdentityStore(database: database)
        let original = workspace.appendingPathComponent("original.txt")
        let renamed = workspace.appendingPathComponent("renamed.txt")
        try writeTestFile(original, contents: "rename me")

        let first = try store.registerFile(at: original)
        try FileManager.default.moveItem(at: original, to: renamed)
        let second = try store.registerFile(at: renamed)

        #expect(second.id == first.id)
        #expect(second.currentPath == renamed.path)
        #expect(second.fileName == "renamed.txt")
        #expect(second.fileInode == first.fileInode)
    }
}

@Test("Move to another folder keeps the same file record")
func moveKeepsSameFileRecord() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let store = FileIdentityStore(database: database)
        let original = workspace.appendingPathComponent("before.txt")
        let folder = workspace.appendingPathComponent("Folder", isDirectory: true)
        let moved = folder.appendingPathComponent("before.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeTestFile(original, contents: "move me")

        let first = try store.registerFile(at: original)
        try FileManager.default.moveItem(at: original, to: moved)
        let second = try store.registerFile(at: moved)

        #expect(second.id == first.id)
        #expect(second.currentPath == moved.path)
        #expect(second.fileInode == first.fileInode)
    }
}

@Test("Atomic save with a new inode keeps the same path-based record")
func atomicSaveKeepsSameFileRecord() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let store = FileIdentityStore(database: database)
        let file = workspace.appendingPathComponent("document.txt")
        try writeTestFile(file, contents: "before")

        let first = try store.registerFile(at: file)
        let inodeBefore = try #require(FileSystemUtilities.inode(for: file))
        try Data("after".utf8).write(to: file, options: [.atomic])
        let inodeAfter = try #require(FileSystemUtilities.inode(for: file))
        #expect(inodeAfter != inodeBefore)

        let second = try store.registerFile(at: file)
        #expect(second.id == first.id)
        #expect(second.fileInode == inodeAfter)
        #expect(second.currentPath == first.currentPath)
    }
}

@Test("Missing file on unmounted volume is never marked deleted")
func unmountedVolumeDoesNotMarkDeleted() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let store = FileIdentityStore(database: database)
        let file = workspace.appendingPathComponent("external-file.txt")
        try writeTestFile(file, contents: "external")

        let first = try store.registerFile(at: file)
        try store.setVolumeMounted(false, volumeUUID: first.volumeUUID, label: "Simulated Drive")
        try FileManager.default.removeItem(at: file)

        let missingOnUnmounted = try #require(try store.markMissing(at: file))
        #expect(missingOnUnmounted.isDeleted == false)

        try store.setVolumeMounted(true, volumeUUID: first.volumeUUID, label: "Simulated Drive")
        let missingOnMounted = try #require(try store.markMissing(at: file))
        #expect(missingOnMounted.isDeleted == true)
    }
}

@Test("SHA-256 remains lazy and is stored only when requested")
func sha256IsLazy() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let store = FileIdentityStore(database: database)
        let file = workspace.appendingPathComponent("hash-me.txt")
        try writeTestFile(file, contents: "hash me")

        let first = try store.registerFile(at: file)
        #expect(first.sha256 == nil)

        let digest = try store.ensureSHA256(forFileAt: file)
        #expect(digest.count == 64)
        let second = try #require(try store.fileRecord(id: first.id))
        #expect(second.sha256 == digest)
    }
}
