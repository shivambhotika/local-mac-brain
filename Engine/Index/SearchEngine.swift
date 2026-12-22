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
        let parsed = ParsedQuery(freeText: query)
        guard !parsed.isEmptySearch else { return [] }
        return try search(parsed: parsed, limit: limit)
    }

    public func recentFiles(limit: Int = 24) throws -> [FileSearchResult] {
        try search(parsed: ParsedQuery(freeText: ""), limit: limit)
    }

    public func search(parsed: ParsedQuery, limit: Int = 24) throws -> [FileSearchResult] {
        let terms = parsed.freeText.split(whereSeparator: \.isWhitespace).map(String.init)
        let matchQuery = terms
            .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))*\"" }
            .joined(separator: " ")
        var filters = ["files.is_deleted = 0"]
        var arguments: StatementArguments = []
        if !terms.isEmpty {
            filters.append("files_fts MATCH ?")
            arguments += [matchQuery]
        }
        if let kind = parsed.kindFilter {
            filters.append("lower(files.file_extension) = ?")
            arguments += [kind]
        }
        if let folder = parsed.folderFilter {
            filters.append("instr(lower(files.current_path), ?) > 0")
            arguments += [folder.lowercased()]
        }
        if let after = parsed.modifiedAfter {
            filters.append("files.modified_at >= ?")
            arguments += [after]
        }
        if let before = parsed.modifiedBefore {
            filters.append("files.modified_at < ?")
            arguments += [before]
        }
        arguments += [limit]
        let join = terms.isEmpty ? "" : "JOIN files_fts ON files.rowid = files_fts.rowid"
        let ordering = terms.isEmpty ? "files.modified_at DESC, files.file_name" : "length(files.file_name), files.file_name"
        return try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT files.id, files.file_name, files.current_path, files.file_extension, files.byte_size
                FROM files \(join)
                WHERE \(filters.joined(separator: " AND "))
                ORDER BY \(ordering)
                LIMIT ?
                """, arguments: arguments)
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
        for term in terms where !term.isEmpty {
            var searchStart = name.startIndex
            while let range = name.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<name.endIndex) {
                ranges.append(range)
                searchStart = range.upperBound
            }
        }
        var merged: [Range<String.Index>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return Array(merged.prefix(8))
    }
}
