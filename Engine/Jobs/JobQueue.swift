import Foundation
import GRDB

/// Durable background job queue on the `jobs` table (SPEC 6.1). Jobs survive app
/// termination: anything left in `processing` when the app died is requeued on the
/// next launch, so killing the app mid-index loses nothing.
///
/// Ordering is recency-first: files modified in the last 30 days get priority tier 0,
/// everything older lands in tier 10, and within a tier lower `scheduled_at` wins.
public enum JobType: String, Sendable, Codable {
    case indexFile
    case extractAndChunk
    case embedChunks
    case hashFile
    case removeFile
}

public enum JobState: String, Sendable {
    case queued
    case processing
    case done
    case failed
    case dead
}

public struct Job: FetchableRecord, Sendable {
    public let id: String
    public let type: JobType
    public let payload: [String: String]
    public let priority: Int
    public let state: JobState
    public let retryCount: Int

    public init(id: String, type: JobType, payload: [String: String], priority: Int, state: JobState, retryCount: Int) {
        self.id = id
        self.type = type
        self.payload = payload
        self.priority = priority
        self.state = state
        self.retryCount = retryCount
    }

    public init(row: Row) throws {
        id = row["id"]
        type = JobType(rawValue: row["job_type"]) ?? .indexFile
        let payloadJSON: String = row["payload_json"]
        payload = (try? JSONDecoder().decode([String: String].self, from: Data(payloadJSON.utf8))) ?? [:]
        priority = row["priority"]
        state = JobState(rawValue: row["state"]) ?? .queued
        retryCount = row["retry_count"]
    }
}

extension Job {
    /// Direct construction for tests; production jobs always come from table rows.
    public static func testMake(id: String, type: JobType, payload: [String: String]) -> Job {
        Job(id: id, type: type, payload: payload, priority: 0, state: .queued, retryCount: 0)
    }
}

public final class JobQueue: @unchecked Sendable {
    /// Files modified within this window are indexed first (SPEC: last 30 days first).
    public static let recencyWindow: TimeInterval = 30 * 24 * 3600
    /// A job failing more than this many times is dead rather than retried forever.
    public static let maxRetries = 3

    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Recency-first priority: 0 for files touched in the last 30 days, 10 for older.
    public static func priority(forModifiedAt modifiedAt: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970) -> Int {
        now - modifiedAt <= recencyWindow ? 0 : 10
    }

    @discardableResult
    public func enqueue(type: JobType, payload: [String: String], priority: Int) throws -> String {
        let id = UUID().uuidString
        let payloadJSON = String(data: try JSONEncoder().encode(payload), encoding: .utf8) ?? "{}"
        let now = Date().timeIntervalSince1970
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO jobs (id, job_type, payload_json, priority, state, retry_count, scheduled_at, updated_at)
                VALUES (\(id), \(type.rawValue), \(payloadJSON), \(priority), 'queued', 0, \(now), \(now))
                """)
        }
        return id
    }

    /// Enqueue only if no equivalent live job exists — indexing the same file twice
    /// because the watcher fired twice is wasted work.
    @discardableResult
    public func enqueueUnique(type: JobType, payload: [String: String], priority: Int) throws -> String {
        let payloadJSON = String(data: try JSONEncoder().encode(payload), encoding: .utf8) ?? "{}"
        let existing: String? = try database.queue.read { db in
            try SQLRequest<String>(literal: """
                SELECT id FROM jobs
                WHERE job_type = \(type.rawValue) AND payload_json = \(payloadJSON)
                  AND state IN ('queued', 'processing')
                LIMIT 1
                """).fetchOne(db)
        }
        if let existing {
            return existing
        }
        return try enqueue(type: type, payload: payload, priority: priority)
    }

    /// Claims the highest-priority queued job atomically. Returns nil when empty.
    public func claim() throws -> Job? {
        try database.write { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT id, job_type, payload_json, priority, state, retry_count
                FROM jobs
                WHERE state = 'queued'
                ORDER BY priority ASC, scheduled_at ASC
                LIMIT 1
                """) else {
                return nil
            }
            let job = try Job(row: row)
            try db.execute(literal: """
                UPDATE jobs SET state = 'processing', updated_at = \(Date().timeIntervalSince1970)
                WHERE id = \(job.id)
                """)
            return job
        }
    }

    public func complete(_ jobID: String) throws {
        try transition(jobID, to: .done)
    }

    /// Failure retries while under the cap, then marks the job dead. The payload is
    /// never lost: dead jobs stay in the table for inspection.
    public func fail(_ jobID: String) throws {
        let retries: Int = try database.queue.read { db in
            try SQLRequest<Int>(literal: "SELECT retry_count FROM jobs WHERE id = \(jobID)").fetchOne(db) ?? 0
        }
        if retries + 1 >= Self.maxRetries {
            try transition(jobID, to: .dead)
        } else {
            try database.write { db in
                try db.execute(literal: """
                    UPDATE jobs SET state = 'queued', retry_count = retry_count + 1,
                        updated_at = \(Date().timeIntervalSince1970)
                    WHERE id = \(jobID)
                    """)
            }
        }
    }

    private func transition(_ jobID: String, to state: JobState) throws {
        try database.write { db in
            try db.execute(literal: """
                UPDATE jobs SET state = \(state.rawValue), updated_at = \(Date().timeIntervalSince1970)
                WHERE id = \(jobID)
                """)
        }
    }

    /// Crash recovery: the app died with jobs claimed but unfinished. They go back to
    /// queued so the next launch resumes exactly where it stopped.
    public func requeueInterruptedJobs() throws -> Int {
        try database.write { db in
            try db.execute(sql: """
                UPDATE jobs SET state = 'queued', updated_at = \(Date().timeIntervalSince1970)
                WHERE state = 'processing'
                """)
            return db.changesCount
        }
    }

    public func counts() throws -> (queued: Int, processing: Int, done: Int, dead: Int) {
        try database.queue.read { db in
            func count(_ state: String) throws -> Int {
                try SQLRequest<Int>(literal: "SELECT COUNT(*) FROM jobs WHERE state = \(state)").fetchOne(db) ?? 0
            }
            return (try count("queued"), try count("processing"), try count("done"), try count("dead"))
        }
    }
}
