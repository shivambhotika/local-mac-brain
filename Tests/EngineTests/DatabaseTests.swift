import Foundation
import Testing
import GRDB
@testable import Engine

@Test("Database uses WAL incremental vacuum and foreign keys")
func databasePragmasAreCorrect() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let pragmas = try database.pragmaValues()
        #expect(pragmas.journalMode.lowercased() == "wal")
        #expect(pragmas.autoVacuum == 2)
        #expect(pragmas.foreignKeys == 1)
    }
}

@Test("Schema contains required tables indexes triggers and vector table")
func schemaContainsRequiredObjects() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        try database.queue.read { db in
            for table in [
                "granted_folders", "volumes", "files", "chunks", "chunks_fts", "vectors",
                "labels", "inbox_items", "rules", "ledger_batches", "ledger_entries", "jobs"
            ] {
                let count = try SQLRequest<Int>(
                    literal: "SELECT COUNT(*) FROM sqlite_master WHERE name = \(table)"
                ).fetchOne(db) ?? 0
                #expect(count == 1, "Missing schema object \(table)")
            }

            for trigger in ["chunks_ai", "chunks_ad", "chunks_au"] {
                let count = try SQLRequest<Int>(
                    literal: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name = \(trigger)"
                ).fetchOne(db) ?? 0
                #expect(count == 1, "Missing trigger \(trigger)")
            }

            for index in ["idx_files_path", "idx_files_sha", "idx_files_inode", "idx_chunks_file", "idx_labels_name", "idx_ledger_batch", "idx_jobs_processing"] {
                let count = try SQLRequest<Int>(
                    literal: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = \(index)"
                ).fetchOne(db) ?? 0
                #expect(count == 1, "Missing index \(index)")
            }
        }
    }
}

@Test("Chunk FTS triggers synchronize insert update and delete")
func chunkTriggersKeepFTSInSync() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        try database.queue.write { db in
            let fileID = UUID().uuidString
            try db.execute(literal: """
                INSERT INTO files (
                    id, file_inode, volume_uuid, current_path, file_name, byte_size, created_at, modified_at
                ) VALUES (
                    \(fileID), 1, 'test-volume', '/tmp/example.txt', 'example.txt', 10, 1, 1
                )
                """)
            try db.execute(literal: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                VALUES ('chunk-1', \(fileID), 0, 'alpha beta', 2, 1)
                """)

            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunks_fts WHERE chunks_fts MATCH 'alpha'") == 1)

            try db.execute(sql: "UPDATE chunks SET text_content = 'gamma delta' WHERE id = 'chunk-1'")
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunks_fts WHERE chunks_fts MATCH 'alpha'") == 0)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunks_fts WHERE chunks_fts MATCH 'gamma'") == 1)

            try db.execute(sql: "DELETE FROM chunks WHERE id = 'chunk-1'")
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chunks_fts WHERE chunks_fts MATCH 'gamma'") == 0)
        }
    }
}
