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

    public init(
        id: String,
        fileName: String,
        path: String,
        fileExtension: String?,
        byteSize: Int64,
        matchRanges: [Range<String.Index>] = []
    ) {
        self.id = id
        self.fileName = fileName
        self.path = path
        self.fileExtension = fileExtension
        self.byteSize = byteSize
        self.matchRanges = matchRanges
    }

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
        let terms = parsed.freeText.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let expandedGroups = terms.map { Self.spellingVariants(for: $0) }
        let matchQuery = expandedGroups
            .map { group in
                let orGroup = group.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }
                    .joined(separator: " OR ")
                return group.count > 1 ? "(\(orGroup))" : orGroup
            }
            .joined(separator: " AND ")
        var filters = ["files.is_deleted = 0"]
        var arguments: StatementArguments = []
        if !terms.isEmpty {
            filters.append("files_fts MATCH ?")
            arguments += [matchQuery]
        }
        var extraFilters: [String] = []
        var extraArgs: StatementArguments = []
        if let kind = parsed.kindFilter {
            extraFilters.append("lower(files.file_extension) = ?")
            extraArgs += [kind]
        }
        if let folder = parsed.folderFilter {
            extraFilters.append("instr(lower(files.current_path), ?) > 0")
            extraArgs += [folder.lowercased()]
        }
        if let after = parsed.modifiedAfter {
            extraFilters.append("files.modified_at >= ?")
            extraArgs += [after]
        }
        if let before = parsed.modifiedBefore {
            extraFilters.append("files.modified_at < ?")
            extraArgs += [before]
        }
        filters.append(contentsOf: extraFilters)
        arguments += extraArgs
        arguments += [limit]
        let join = terms.isEmpty ? "" : "JOIN files_fts ON files.rowid = files_fts.rowid"
        let ordering = terms.isEmpty ? "files.modified_at DESC, files.file_name" : "length(files.file_name), files.file_name"
        return try database.queue.read { db in
            var seen = Set<String>()
            var results: [FileSearchResult] = []
            let highlightTerms = expandedGroups.flatMap { $0 }

            if let rows = try? Row.fetchAll(db, sql: """
                SELECT files.id, files.file_name, files.current_path, files.file_extension, files.byte_size
                FROM files \(join)
                WHERE \(filters.joined(separator: " AND "))
                ORDER BY \(ordering)
                LIMIT ?
                """, arguments: arguments) {
                for row in rows {
                    let id: String = row["id"]
                    if seen.insert(id).inserted {
                        let name: String = row["file_name"]
                        results.append(FileSearchResult(
                            id: id,
                            fileName: name,
                            path: row["current_path"],
                            fileExtension: row["file_extension"],
                            byteSize: row["byte_size"],
                            matchRanges: Self.matchRanges(in: name, terms: highlightTerms)
                        ))
                    }
                }
            }

            // Substring LIKE fallback catches underscore/CamelCase names that FTS5 unicode61
            // merges into one token (e.g. ShivamBhotika_Aadhar.pdf, ShivamBhotika_DriversLicense.pdf).
            if !terms.isEmpty && results.count < limit {
                var likeFilters = ["files.is_deleted = 0"] + extraFilters
                var likeArgs: StatementArguments = extraArgs
                for group in expandedGroups {
                    let groupSQL = group.map { _ in "(lower(files.file_name) LIKE ? OR lower(files.current_path) LIKE ?)" }.joined(separator: " OR ")
                    likeFilters.append("(\(groupSQL))")
                    for v in group {
                        let pat = "%\(v)%"
                        likeArgs += [pat, pat]
                    }
                }
                likeArgs += [limit]
                let likeRows = try Row.fetchAll(db, sql: """
                    SELECT files.id, files.file_name, files.current_path, files.file_extension, files.byte_size
                    FROM files
                    WHERE \(likeFilters.joined(separator: " AND "))
                    ORDER BY length(files.file_name), files.file_name
                    LIMIT ?
                    """, arguments: likeArgs)
                for row in likeRows {
                    let id: String = row["id"]
                    if seen.insert(id).inserted {
                        let name: String = row["file_name"]
                        results.append(FileSearchResult(
                            id: id,
                            fileName: name,
                            path: row["current_path"],
                            fileExtension: row["file_extension"],
                            byteSize: row["byte_size"],
                            matchRanges: Self.matchRanges(in: name, terms: highlightTerms)
                        ))
                        if results.count >= limit { break }
                    }
                }
            }
            return results
        }
    }

    static func spellingVariants(for term: String) -> [String] {
        switch term {
        case "aadhaar", "aadhar", "adhar": return ["aadhaar", "aadhar", "adhar"]
        case "license", "licence": return ["license", "licence"]
        case "cheque", "check": return ["cheque", "check"]
        case "color", "colour": return ["color", "colour"]
        case "cancelled", "canceled": return ["cancelled", "canceled"]
        default: return [term]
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
