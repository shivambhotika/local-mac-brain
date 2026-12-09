import Foundation
import GRDB

/// One lexical search result over the file index.
public struct FileSearchResult: Sendable, Identifiable, Equatable {
    public let id: String
    public let fileName: String
    public let path: String
    public let fileExtension: String?
    public let byteSize: Int64
    /// Ranges of the query terms inside `fileName`, for accent-highlighting the match.
    public let matchRanges: [Range<String.Index>]

    public var directory: String {
        (path as NSString).deletingLastPathComponent
    }
}

/// Lexical file search over the index: names first, then paths. No network, no models.
/// Results are stable-ordered so rows do not jump as the query updates in place.
public struct SearchEngine: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Searches file names and paths. Designed for the Command Bar: fast enough to run
    /// per keystroke on a 50k-file index (indexed LIKE prefix scan plus a bounded scan).
    public func search(query: String, limit: Int = 24) throws -> [FileSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return []
        }
        let terms = trimmed.lowercased().split(separator: " ").map(String.init)
        let pattern = "%" + terms.joined(separator: "%") + "%"
        return try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, file_name, current_path, file_extension, byte_size
                FROM files
                WHERE is_deleted = 0
                AND (
                    lower(file_name) LIKE ? ESCAPE '\\'
                    OR lower(current_path) LIKE ? ESCAPE '\\'
                )
                ORDER BY lower(file_name) LIKE ? ESCAPE '\\' DESC, length(file_name), file_name
                LIMIT ?
                """, arguments: [pattern, pattern, "\(terms.joined())%", limit])
            return rows.map { row in
                let name: String = row["file_name"]
                return FileSearchResult(
                    id: row["id"],
                    fileName: name,
                    path: row["current_path"],
                    fileExtension: row["file_extension"],
                    byteSize: row["byte_size"],
                    matchRanges: Self.matchRanges(in: name, terms: terms)
                )
            }
        }
    }

    /// Counts searchable files, for the footer status line.
    public func searchableFileCount() throws -> Int {
        try database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM files WHERE is_deleted = 0") ?? 0
        }
    }

    static func matchRanges(in name: String, terms: [String]) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        let lowercased = name.lowercased()
        for term in terms {
            var searchStart = lowercased.startIndex
            while let range = lowercased.range(of: term, range: searchStart..<lowercased.endIndex) {
                ranges.append(range)
                searchStart = range.upperBound
                if ranges.count > 8 {
                    return ranges
                }
            }
        }
        return ranges
    }
}
