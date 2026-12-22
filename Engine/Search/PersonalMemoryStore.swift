import Foundation
import GRDB

/// Phase C — Local Implicit Feedback / Personal Memory Loop.
/// Records which files you actually open, preview, download, or cite in Ask
/// so Dowse quietly learns your vocabulary and habits with zero cloud telemetry.
public struct PersonalMemoryStore: Sendable {
    public enum Action: String, Sendable {
        case open
        case preview
        case download
        case askCite = "ask_cite"

        var weight: Double {
            switch self {
            case .open: return 35.0
            case .download: return 30.0
            case .askCite: return 20.0
            case .preview: return 15.0
            }
        }
    }

    private let database: BrainDatabase
    /// Half-life of 30 days so recent habits outweigh stale clicks.
    private let halfLifeSeconds: Double = 30 * 86_400

    public init(database: BrainDatabase) {
        self.database = database
    }

    public func record(query: String, fileID: String, action: Action) {
        let tokens = UnifiedSearch.tokenize(query).sorted()
        let queryNorm = tokens.joined(separator: " ")
        let now = Date().timeIntervalSince1970
        let id = UUID().uuidString
        try? database.write { db in
            try db.execute(sql: """
                INSERT INTO interaction_events (id, query_norm, query_tokens, file_id, action, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """, arguments: [id, queryNorm, queryNorm, fileID, action.rawValue, now])
        }
    }

    /// Returns a recency-decayed integer boost per `file_id` for the given query tokens.
    public func boosts(for queryTokens: [String], candidateIDs: [String]) -> [String: Int] {
        guard !queryTokens.isEmpty, !candidateIDs.isEmpty else { return [:] }
        let qSet = Set(queryTokens)
        let now = Date().timeIntervalSince1970
        let placeholders = candidateIDs.map { _ in "?" }.joined(separator: ",")
        let args = StatementArguments(candidateIDs)

        let rows: [(fileID: String, queryTokens: String, action: String, createdAt: Double)] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT file_id, query_tokens, action, created_at
                FROM interaction_events
                WHERE file_id IN (\(placeholders))
                ORDER BY created_at DESC
                LIMIT 400
                """, arguments: args).map { row in
                (row["file_id"], row["query_tokens"], row["action"], row["created_at"])
            }
        }) ?? []

        var scores: [String: Double] = [:]
        for row in rows {
            let pastTokens = Set(row.queryTokens.split(separator: " ").map(String.init))
            guard !pastTokens.isEmpty else { continue }
            let overlap = Double(qSet.intersection(pastTokens).count) / Double(max(qSet.count, pastTokens.count))
            guard overlap > 0 else { continue }
            let age = max(0, now - row.createdAt)
            let decay = pow(0.5, age / halfLifeSeconds)
            let baseWeight = Action(rawValue: row.action)?.weight ?? 10.0
            scores[row.fileID, default: 0] += baseWeight * overlap * decay
        }
        return scores.mapValues { min(Int($0.rounded()), 90) }
    }
}
