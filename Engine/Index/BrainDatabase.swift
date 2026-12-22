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
        configuration.busyMode = .timeout(10.0)
        configuration.prepareDatabase { db in
            let current = (try? Int.fetchOne(db, sql: "PRAGMA auto_vacuum")) ?? 0
            if current != 2 {
                try? db.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL")
            }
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
        migrator.registerMigration("schema-v2") { db in
            try db.execute(sql: Self.schemaV2SQL)
        }
        migrator.registerMigration("schema-v3") { db in
            // FTS5 over file names and paths so Command Bar lexical search is indexed
            // rather than a per-row lower() scan (perf gate: <50 ms on 50k files).
            try db.execute(sql: """
                CREATE VIRTUAL TABLE IF NOT EXISTS files_fts USING fts5(
                    file_name,
                    current_path,
                    content='files',
                    content_rowid='rowid',
                    tokenize='unicode61'
                );
                """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS files_ai AFTER INSERT ON files BEGIN
                    INSERT INTO files_fts(rowid, file_name, current_path)
                    VALUES (new.rowid, new.file_name, new.current_path);
                END;
                """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS files_ad AFTER DELETE ON files BEGIN
                    INSERT INTO files_fts(files_fts, rowid, file_name, current_path)
                    VALUES ('delete', old.rowid, old.file_name, old.current_path);
                END;
                """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS files_au AFTER UPDATE ON files BEGIN
                    INSERT INTO files_fts(files_fts, rowid, file_name, current_path)
                    VALUES ('delete', old.rowid, old.file_name, old.current_path);
                    INSERT INTO files_fts(rowid, file_name, current_path)
                    VALUES (new.rowid, new.file_name, new.current_path);
                END;
                """)
            // Rebuild covers rows created before the triggers existed.
            try db.execute(sql: "INSERT INTO files_fts(files_fts) VALUES ('rebuild');")
        }
        migrator.registerMigration("schema-v4") { db in
            // Line ranges are the citation unit for plain text and code, complementing
            // page_number (PDF) and media_timestamp_ms (audio/video) from SPEC 6.1.
            try db.execute(sql: "ALTER TABLE chunks ADD COLUMN line_start INTEGER;")
            try db.execute(sql: "ALTER TABLE chunks ADD COLUMN line_end INTEGER;")
        }
        migrator.registerMigration("schema-v5-semantic-intelligence", foreignKeyChecks: .deferred) { db in
            // Clean any orphaned chunks left from prior manual purges before FK checks run.
            try db.execute(sql: "DELETE FROM chunks WHERE file_id NOT IN (SELECT id FROM files);")
            // Structured document categories, entities, banks/vendors, and dates extracted
            // safely at index time (works even on iCloud dataless files via filename/path).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS file_entities (
                    file_id TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                    category TEXT NOT NULL,
                    entity_type TEXT NOT NULL,
                    entity_value TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    PRIMARY KEY (file_id, entity_type, entity_value)
                );
                CREATE INDEX IF NOT EXISTS idx_file_entities_file ON file_entities(file_id);
                CREATE INDEX IF NOT EXISTS idx_file_entities_category ON file_entities(category);
                CREATE INDEX IF NOT EXISTS idx_file_entities_lookup ON file_entities(entity_type, entity_value);
                """)
            // Local implicit feedback loop: remembers which files you actually open,
            // preview, download, or cite for similar queries (zero cloud telemetry).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS interaction_events (
                    id TEXT PRIMARY KEY NOT NULL,
                    query_norm TEXT NOT NULL,
                    query_tokens TEXT NOT NULL,
                    file_id TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                    action TEXT NOT NULL,
                    created_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_interaction_file ON interaction_events(file_id);
                CREATE INDEX IF NOT EXISTS idx_interaction_query ON interaction_events(query_norm);
                """)
        }
        migrator.registerMigration("schema-v6-icloud-cache") { db in
            // Cache iCloud dataless state in SQLite so search never stalls on per-hit
            // APFS/ubiquity resourceValues() stat calls.
            try db.execute(sql: "ALTER TABLE files ADD COLUMN is_icloud_offloaded INTEGER NOT NULL DEFAULT 0;")
        }
        try migrator.migrate(queue)
    }

    private let writeCounterLock = NSLock()
    private var writeTransactionCounter = 0

    /// Count of write transactions issued through `write`. Used by tests to verify ledger batching.
    public var writeTransactionCount: Int {
        writeCounterLock.lock()
        defer { writeCounterLock.unlock() }
        return writeTransactionCounter
    }

    public func resetWriteTransactionCount() {
        writeCounterLock.lock()
        writeTransactionCounter = 0
        writeCounterLock.unlock()
    }

    /// Performs a write transaction and counts it. Ledger code must use this instead of `queue.write`
    /// so transaction batching stays measurable.
    public func write<T>(_ block: (Database) throws -> T) throws -> T {
        writeCounterLock.lock()
        writeTransactionCounter += 1
        writeCounterLock.unlock()
        return try queue.write(block)
    }

    // MARK: - Settings

    public func setting(forKey key: String) throws -> String? {
        try queue.read { db in
            try SQLRequest<String>(literal: "SELECT value FROM settings WHERE key = \(key)").fetchOne(db)
        }
    }

    public func setSetting(_ value: String, forKey key: String) throws {
        try write { db in
            try db.execute(literal: """
                INSERT INTO settings (key, value, updated_at)
                VALUES (\(key), \(value), \(Date().timeIntervalSince1970))
                ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
                """)
        }
    }

    // MARK: - Network events

    public func insertNetworkEvent(id: String, occurredAt: Double, purpose: String, host: String, outcome: String, byteCount: Int64) throws {
        try write { db in
            try db.execute(literal: """
                INSERT INTO network_events (id, occurred_at, purpose, host, outcome, byte_count)
                VALUES (\(id), \(occurredAt), \(purpose), \(host), \(outcome), \(byteCount))
                """)
        }
    }

    /// Records a NetworkGate audit event (Settings -> Network live log).
    public func recordNetworkEvent(_ event: NetworkEvent) throws {
        try insertNetworkEvent(
            id: event.id,
            occurredAt: event.occurredAt,
            purpose: event.purpose.rawValue,
            host: event.host,
            outcome: event.outcome.rawValue,
            byteCount: event.byteCount
        )
    }

    /// Most recent network events, newest first.
    public func recentNetworkEvents(limit: Int = 100) throws -> [NetworkEvent] {
        try queue.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM network_events ORDER BY occurred_at DESC LIMIT ?",
                arguments: [limit]
            ).map { row in
                NetworkEvent(
                    id: row["id"],
                    occurredAt: row["occurred_at"],
                    purpose: NetworkPurpose(rawValue: row["purpose"]) ?? .updateCheck,
                    host: row["host"],
                    outcome: NetworkEventOutcome(rawValue: row["outcome"]) ?? .deniedPurpose,
                    byteCount: row["byte_count"]
                )
            }
        }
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

    /// Milestone 2 additions. Never edit schema-v1; all changes land in new migrations.
    public static let schemaV2SQL = """
    -- Per-entry ordering inside a batch and a per-entry undo state machine
    ALTER TABLE ledger_entries ADD COLUMN seq INTEGER;
    ALTER TABLE ledger_entries ADD COLUMN undo_state TEXT NOT NULL DEFAULT 'pending';
    -- The real Trash location reported by FileManager.trashItem (works for external volumes)
    ALTER TABLE ledger_entries ADD COLUMN trashed_url TEXT;
    -- Post-change fingerprint of a content chore, for undo conflict detection
    ALTER TABLE ledger_entries ADD COLUMN post_change_size INTEGER;
    ALTER TABLE ledger_entries ADD COLUMN post_change_mtime REAL;
    ALTER TABLE ledger_entries ADD COLUMN post_change_sha256 TEXT;

    -- Files changed while the app was not watching must be reindexed
    ALTER TABLE files ADD COLUMN needs_reindex INTEGER NOT NULL DEFAULT 0;

    -- Resumable undo status per batch: none / in_progress / completed / failed
    ALTER TABLE ledger_batches ADD COLUMN undo_status TEXT NOT NULL DEFAULT 'none';

    -- Persisted app settings (network kill switch, hotkey, first-run state)
    CREATE TABLE settings (
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL,
        updated_at REAL NOT NULL
    );

    -- Live network audit log for Settings → Network
    CREATE TABLE network_events (
        id TEXT PRIMARY KEY NOT NULL,
        occurred_at REAL NOT NULL,
        purpose TEXT NOT NULL,
        host TEXT NOT NULL,
        outcome TEXT NOT NULL,
        byte_count INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX idx_network_events_time ON network_events(occurred_at);
    """
}
