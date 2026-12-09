import Foundation
import GRDB
import SQLiteExtensions

private let sqliteExtensionsInitializationResult = initialize_sqlite3_extensions()

public enum BrainDatabaseError: Error, Equatable, Sendable {
    case sqliteExtensionInitializationFailed(Int32)
}

public final class BrainDatabase: @unchecked Sendable {
    public let queue: DatabaseQueue

    public init(path: String) throws {
        guard sqliteExtensionsInitializationResult == 0 else {
            throw BrainDatabaseError.sqliteExtensionInitializationFailed(sqliteExtensionsInitializationResult)
        }

        var configuration = Configuration()
        configuration.label = "LocalMacBrain"
        configuration.journalMode = .wal
        configuration.foreignKeysEnabled = true
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL")
        }

        queue = try DatabaseQueue(path: path, configuration: configuration)
        try migrate()
    }

    public static func inMemory() throws -> BrainDatabase {
        guard sqliteExtensionsInitializationResult == 0 else {
            throw BrainDatabaseError.sqliteExtensionInitializationFailed(sqliteExtensionsInitializationResult)
        }

        var configuration = Configuration()
        configuration.label = "LocalMacBrainTests"
        configuration.journalMode = .wal
        configuration.foreignKeysEnabled = true
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL")
        }

        let queue = try DatabaseQueue(named: nil, configuration: configuration)
        let database = try BrainDatabase(queue: queue)
        return database
    }

    private init(queue: DatabaseQueue) throws {
        self.queue = queue
        try migrate()
    }

    private func migrate() throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("schema-v1") { db in
            try db.execute(sql: Self.schemaSQL)
        }
        try migrator.migrate(queue)
    }

    public func pragmaValues() throws -> (journalMode: String, autoVacuum: Int, foreignKeys: Int) {
        try queue.read { db in
            (
                try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? "",
                try Int.fetchOne(db, sql: "PRAGMA auto_vacuum") ?? 0,
                try Int.fetchOne(db, sql: "PRAGMA foreign_keys") ?? 0
            )
        }
    }

    public static let schemaSQL = """
    CREATE TABLE granted_folders (
        id TEXT PRIMARY KEY NOT NULL,
        url_path TEXT NOT NULL UNIQUE,
        bookmark_data BLOB NOT NULL,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at REAL NOT NULL
    );

    CREATE TABLE volumes (
        volume_uuid TEXT PRIMARY KEY NOT NULL,
        label TEXT,
        is_mounted INTEGER NOT NULL DEFAULT 1,
        last_seen_at REAL NOT NULL
    );

    CREATE TABLE files (
        id TEXT PRIMARY KEY NOT NULL,
        file_inode INTEGER NOT NULL,
        volume_uuid TEXT NOT NULL,
        current_path TEXT NOT NULL,
        file_name TEXT NOT NULL,
        file_extension TEXT,
        byte_size INTEGER NOT NULL,
        created_at REAL NOT NULL,
        modified_at REAL NOT NULL,
        sha256 TEXT,
        source_url TEXT,
        source_app TEXT,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        bookmark_data BLOB
    );
    CREATE INDEX idx_files_path ON files(current_path);
    CREATE INDEX idx_files_sha ON files(sha256);
    CREATE INDEX idx_files_inode ON files(volume_uuid, file_inode);

    CREATE TABLE chunks (
        pk INTEGER PRIMARY KEY,
        id TEXT NOT NULL UNIQUE,
        file_id TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
        chunk_index INTEGER NOT NULL,
        text_content TEXT NOT NULL,
        token_count INTEGER NOT NULL,
        page_number INTEGER,
        media_timestamp_ms INTEGER,
        created_at REAL NOT NULL
    );
    CREATE INDEX idx_chunks_file ON chunks(file_id);

    CREATE VIRTUAL TABLE chunks_fts USING fts5(
        text_content,
        content='chunks',
        content_rowid='pk',
        tokenize='porter unicode61'
    );

    CREATE VIRTUAL TABLE vectors USING vec0(
        chunk_id TEXT PRIMARY KEY,
        embedding_dim INTEGER NOT NULL,
        modality TEXT NOT NULL,
        quantization TEXT NOT NULL,
        embedding INT8[512]
    );

    CREATE TRIGGER chunks_ai AFTER INSERT ON chunks BEGIN
        INSERT INTO chunks_fts(rowid, text_content) VALUES (new.pk, new.text_content);
    END;
    CREATE TRIGGER chunks_ad AFTER DELETE ON chunks BEGIN
        INSERT INTO chunks_fts(chunks_fts, rowid, text_content) VALUES ('delete', old.pk, old.text_content);
        DELETE FROM vectors WHERE chunk_id = old.id;
    END;
    CREATE TRIGGER chunks_au AFTER UPDATE OF text_content ON chunks BEGIN
        INSERT INTO chunks_fts(chunks_fts, rowid, text_content) VALUES ('delete', old.pk, old.text_content);
        INSERT INTO chunks_fts(rowid, text_content) VALUES (new.pk, new.text_content);
    END;

    CREATE TABLE labels (
        id TEXT PRIMARY KEY NOT NULL,
        chunk_id TEXT NOT NULL REFERENCES chunks(id) ON DELETE CASCADE,
        label_name TEXT NOT NULL,
        confidence REAL NOT NULL
    );
    CREATE INDEX idx_labels_name ON labels(label_name);

    CREATE TABLE inbox_items (
        id TEXT PRIMARY KEY NOT NULL,
        item_type TEXT NOT NULL,
        file_id TEXT REFERENCES files(id),
        raw_payload BLOB,
        extracted_text TEXT,
        source_origin TEXT NOT NULL,
        captured_at REAL NOT NULL,
        is_archived INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE rules (
        id TEXT PRIMARY KEY NOT NULL,
        raw_prompt TEXT NOT NULL,
        compiled_rule_json TEXT NOT NULL,
        source_folder_id TEXT NOT NULL REFERENCES granted_folders(id),
        target_folder_path TEXT NOT NULL,
        is_auto_apply INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL
    );

    CREATE TABLE ledger_batches (
        id TEXT PRIMARY KEY NOT NULL,
        intent_description TEXT NOT NULL,
        initiated_by TEXT NOT NULL,
        applied_at REAL NOT NULL,
        is_reverted INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE ledger_entries (
        id TEXT PRIMARY KEY NOT NULL,
        batch_id TEXT NOT NULL REFERENCES ledger_batches(id) ON DELETE CASCADE,
        operation_type TEXT NOT NULL,
        source_path TEXT NOT NULL,
        destination_path TEXT,
        apfs_clone_path TEXT,
        file_id TEXT REFERENCES files(id),
        volume_uuid TEXT NOT NULL,
        inode_before INTEGER NOT NULL,
        created_at REAL NOT NULL
    );
    CREATE INDEX idx_ledger_batch ON ledger_entries(batch_id);

    CREATE TABLE jobs (
        id TEXT PRIMARY KEY NOT NULL,
        job_type TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        priority INTEGER NOT NULL DEFAULT 10,
        state TEXT NOT NULL DEFAULT 'queued',
        retry_count INTEGER NOT NULL DEFAULT 0,
        scheduled_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX idx_jobs_processing ON jobs(state, priority, scheduled_at);
    """
}
