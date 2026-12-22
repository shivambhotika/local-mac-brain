import Foundation
import Testing
@testable import Engine

@Test("RuleCompiler turns plain English into editable structured chips")
func ruleCompilerParsesPlainEnglish() async {
    let compiler = RuleCompiler()
    let rule = await compiler.compile(
        "Move PDFs containing invoice from Downloads to Documents/Invoices",
        homeDirectory: "/Users/test"
    )
    #expect(rule != nil)
    #expect(rule?.fileExtension == "pdf")
    #expect(rule?.nameOrTextContains == "invoice")
    #expect(rule?.sourceFolderContains == "downloads")
    #expect(rule?.destinationPath == "/Users/test/Documents/Invoices")
}

@Test("RuleCompiler returns nil for ambiguous input without destination")
func ruleCompilerRejectsAmbiguousRule() {
    let compiler = RuleCompiler()
    #expect(compiler.compileDeterministically("organize my messy files") == nil)
}

@Test("StorageMaintenance expires old snapshots and enforces thumbnail cap")
func storageMaintenanceCleansUp() throws {
    try withTemporaryWorkspace { workspace in
        let db = try BrainDatabase(path: workspace.appendingPathComponent("dowse.sqlite").path)
        let snapshots = workspace.appendingPathComponent("snapshots", isDirectory: true)
        let thumbs = workspace.appendingPathComponent("thumbs", isDirectory: true)
        let models = workspace.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thumbs, withIntermediateDirectories: true)

        let oldSnap = snapshots.appendingPathComponent("old.bak")
        let newSnap = snapshots.appendingPathComponent("new.bak")
        try Data(repeating: 1, count: 1024).write(to: oldSnap)
        try Data(repeating: 2, count: 1024).write(to: newSnap)
        let oldDate = Date().addingTimeInterval(-30 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldSnap.path)

        let thumb1 = thumbs.appendingPathComponent("t1.png")
        let thumb2 = thumbs.appendingPathComponent("t2.png")
        try Data(repeating: 3, count: 2048).write(to: thumb1)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: thumb1.path)
        try Data(repeating: 4, count: 2048).write(to: thumb2)

        let maintenance = StorageMaintenance(
            database: db,
            databasePath: workspace.appendingPathComponent("dowse.sqlite").path,
            snapshotRoot: snapshots,
            thumbnailRoot: thumbs,
            modelRoot: models
        )
        let before = maintenance.usageReport()
        #expect(before.snapshotBytes == 2048)
        #expect(before.thumbnailBytes == 4096)

        let result = maintenance.runMaintenance(thumbnailCapBytes: 2500, snapshotRetentionDays: 14)
        #expect(result.expiredSnapshotsRemoved == 1)
        #expect(result.evictedThumbnailsRemoved == 1)
        #expect(result.vacuumRan == true)
        #expect(FileManager.default.fileExists(atPath: newSnap.path))
        #expect(!FileManager.default.fileExists(atPath: oldSnap.path))
        #expect(FileManager.default.fileExists(atPath: thumb2.path))
        #expect(!FileManager.default.fileExists(atPath: thumb1.path))
    }
}

@Test("MCPAuditLog records and retrieves recent tool calls")
func mcpAuditLogRecordsAndReads() throws {
    try withTemporaryWorkspace { workspace in
        let db = try BrainDatabase(path: workspace.appendingPathComponent("dowse.sqlite").path)
        MCPAuditLog.record(database: db, tool: "search", summary: "quarterly report")
        MCPAuditLog.record(database: db, tool: "ask", summary: "when is renewal?")
        let entries = MCPAuditLog.recent(database: db)
        #expect(entries.count == 2)
        #expect(entries[0].tool == "ask")
        #expect(entries[1].tool == "search")
    }
}

@Test("CleanupAnalyzer detects near-duplicate text documents as suggestions")
func cleanupAnalyzerDetectsNearDuplicates() throws {
    try withTemporaryWorkspace { workspace in
        let db = try BrainDatabase(path: workspace.appendingPathComponent("dowse.sqlite").path)
        let shared = "quarterly financial revenue report board summary forecast budget operations staffing roadmap milestones timeline"
        let doc1 = workspace.appendingPathComponent("report-v1.txt")
        let doc2 = workspace.appendingPathComponent("report-v2.txt")
        try writeTestFile(doc1, contents: shared + " draft")
        try writeTestFile(doc2, contents: shared + " final")

        let idStore = FileIdentityStore(database: db)
        let f1 = try idStore.registerFile(at: doc1)
        let f2 = try idStore.registerFile(at: doc2)
        let now = Date().timeIntervalSince1970
        try db.write { db in
            try db.execute(sql: "INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at) VALUES (?, ?, 0, ?, 14, ?)", arguments: ["c1", f1.id, shared + " draft", now])
            try db.execute(sql: "INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at) VALUES (?, ?, 0, ?, 14, ?)", arguments: ["c2", f2.id, shared + " final", now])
        }

        let findings = try CleanupAnalyzer(database: db, installedAppNames: { [] }).analyze()
        #expect(findings.nearDuplicates.count == 1)
        #expect(findings.nearDuplicates[0].similarity >= 0.78)
    }
}
