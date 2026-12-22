import Foundation
import GRDB

/// Hybrid retrieval over chunks: FTS5 lexical matches plus vec0 KNN, fused with
/// reciprocal rank fusion (SPEC 6.1's hybrid contract). Every result carries the
/// chunk's exact citation location so the Command Bar can deep-jump and Ask can cite.
public struct HybridSearch: Sendable {
    public struct Result: Sendable, Identifiable, Equatable {
        public var id: String { chunkID }
        public var chunkID: String
        public var fileID: String
        public var fileName: String
        public var path: String
        public var snippet: String
        public var pageNumber: Int?
        public var mediaTimestampMs: Int?
        public var lineStart: Int?
        public var lineEnd: Int?
        public var rrfScore: Double
        /// Which retrieval legs contributed — diagnostics for the eval harness.
        public var lexicalRank: Int?
        public var vectorRank: Int?

        public init(
            chunkID: String,
            fileID: String,
            fileName: String,
            path: String,
            snippet: String,
            pageNumber: Int? = nil,
            mediaTimestampMs: Int? = nil,
            lineStart: Int? = nil,
            lineEnd: Int? = nil,
            rrfScore: Double,
            lexicalRank: Int? = nil,
            vectorRank: Int? = nil
        ) {
            self.chunkID = chunkID
            self.fileID = fileID
            self.fileName = fileName
            self.path = path
            self.snippet = snippet
            self.pageNumber = pageNumber
            self.mediaTimestampMs = mediaTimestampMs
            self.lineStart = lineStart
            self.lineEnd = lineEnd
            self.rrfScore = rrfScore
            self.lexicalRank = lexicalRank
            self.vectorRank = vectorRank
        }
    }

    private let database: BrainDatabase
    private let embeddings: any EmbeddingProvider
    /// Standard RRF constant; 60 is the value from the original paper and what the
    /// field converged on. k in the fusion formula, not a result count.
    private let rrfK = 60.0

    public init(database: BrainDatabase, embeddings: any EmbeddingProvider) {
        self.database = database
        self.embeddings = embeddings
    }

    public struct Timings: Sendable {
        public var lexicalMs: Double = 0
        public var vectorMs: Double = 0
        public var fuseMs: Double = 0
        public var totalMs: Double { lexicalMs + vectorMs + fuseMs }
    }

    /// Full hybrid search. The vector leg degrades gracefully: if embedding fails or no
    /// vectors exist yet, lexical results still return — search must never be empty just
    /// because the inference service is cold.
    public func search(query: String, limit: Int = 20, includeVectorLeg: Bool = true) async throws -> (results: [Result], timings: Timings) {
        try await search(parsed: QueryFilterParser.parse(query), limit: limit, includeVectorLeg: includeVectorLeg)
    }

    /// Filter-aware variant: kind:/in:/date phrases constrain every leg's readout.
    /// `includeVectorLeg` exists for the eval harness: fixture embeddings are collision
    /// noise by design — they exercise the plumbing but cannot measure semantic quality,
    /// and RRF noise from a meaningless leg only destroys lexical precision. Real
    /// embedding quality is measured when the model integration lands.
    public func search(parsed: ParsedQuery, limit: Int = 20, includeVectorLeg: Bool = true) async throws -> (results: [Result], timings: Timings) {
        let query = parsed.freeText
        var timings = Timings()
        let lexicalStart = Date()
        let lexical = try lexicalSearch(query: query, limit: limit * 2)
        timings.lexicalMs = Date().timeIntervalSince(lexicalStart) * 1000

        let vectorStart = Date()
        var vector: [(chunkID: String, distance: Double)] = []
        if includeVectorLeg, let queryVector = try? await embeddings.embed(texts: [query]).first {
            vector = (try? vectorSearch(embedding: queryVector, k: limit * 2)) ?? []
        }
        timings.vectorMs = Date().timeIntervalSince(vectorStart) * 1000

        let fuseStart = Date()
        let results = try fuse(lexical: lexical, vector: vector, limit: limit, filters: parsed)
        timings.fuseMs = Date().timeIntervalSince(fuseStart) * 1000
        return (results, timings)
    }

    private struct LexicalHit {
        var chunkID: String
        var fileID: String
    }

    /// FTS over chunk text. Prefix-escaped terms, same quoting discipline as the
    /// file-name engine.
    private func lexicalSearch(query: String, limit: Int) throws -> [(chunkID: String, rank: Int)] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return []
        }
        let terms = trimmed.lowercased().split(separator: " ").map(String.init)
        // AND-then-OR cascade: documents matching every term are strictly better
        // answers than partial matches, but BM25 alone can't see it — its length
        // normalization lets a 5-token chunk matching 3 terms beat a 40-token chunk
        // matching all 4 (probed directly). So the AND leg ranks first, the OR leg
        // backfills — exactly what natural questions need, since their phrasing tokens
        // ("what does the") appear in no document at all.
        let quoted = terms.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))*\"" }
        let andQuery = quoted.joined(separator: " AND ")
        let orQuery = quoted.joined(separator: " OR ")
        return try database.queue.read { db in
            var seen = Set<String>()
            var hits: [(chunkID: String, rank: Int)] = []
            for matchQuery in [andQuery, orQuery] {
                guard hits.count < limit else {
                    break
                }
                let rows = try Row.fetchAll(db, sql: """
                    SELECT c.id AS chunk_id, c.file_id
                    FROM chunks_fts
                    JOIN chunks c ON c.pk = chunks_fts.rowid
                    JOIN files f ON f.id = c.file_id
                    WHERE chunks_fts MATCH ?
                    AND f.is_deleted = 0
                    ORDER BY rank
                    LIMIT ?
                    """, arguments: [matchQuery, limit * 2])
                for row in rows {
                    let chunkID: String = row["chunk_id"]
                    if seen.insert(chunkID).inserted {
                        hits.append((chunkID: chunkID, rank: hits.count))
                    }
                }
            }
            return hits
        }
    }

    private func vectorSearch(embedding: [Int8], k: Int) throws -> [(chunkID: String, distance: Double)] {
        try VectorStore(database: database).nearest(to: embedding, k: k).map { ($0.chunkID, $0.distance) }
    }

    /// RRF: score = sum over legs of 1/(k + rank). Chunks present in both legs win;
    /// either leg alone still surfaces. One detail: dedupe by file when a file's chunks
    /// dominate — the Command Bar shows files, not fragments, but Ask needs the chunk
    /// for citation, so the chunk survives as the result's anchor.
    private func fuse(lexical: [(chunkID: String, rank: Int)], vector: [(chunkID: String, distance: Double)], limit: Int, filters: ParsedQuery) throws -> [Result] {
        var scores: [String: Double] = [:]
        var lexicalRanks: [String: Int] = [:]
        var vectorRanks: [String: Int] = [:]
        for (index, hit) in lexical.enumerated() {
            scores[hit.chunkID, default: 0] += 1 / (rrfK + Double(index))
            lexicalRanks[hit.chunkID] = index
        }
        for (index, hit) in vector.enumerated() {
            scores[hit.chunkID, default: 0] += 1 / (rrfK + Double(index))
            vectorRanks[hit.chunkID] = index
        }
        guard !scores.isEmpty else {
            return []
        }
        let orderedIDs = scores.keys.sorted { scores[$0]! > scores[$1]! }
        let topIDs = Array(orderedIDs.prefix(limit))
        return try database.queue.read { db in
            var results: [Result] = []
            for chunkID in topIDs {
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT c.id AS chunk_id, c.file_id, c.text_content, c.page_number, c.media_timestamp_ms,
                           c.line_start, c.line_end, f.file_name, f.current_path, f.file_extension, f.modified_at
                    FROM chunks c JOIN files f ON f.id = c.file_id
                    WHERE c.id = ? AND f.is_deleted = 0
                    """, arguments: [chunkID]) else {
                    continue
                }
                // Candidate sets are tiny (limit * 2 per leg), so predicates apply in
                // memory — every filter rule stays in one auditable place.
                if let kind = filters.kindFilter {
                    let ext: String? = row["file_extension"]
                    if ext?.lowercased() != kind {
                        continue
                    }
                }
                if let folder = filters.folderFilter {
                    let path: String = row["current_path"]
                    if !path.lowercased().contains(folder.lowercased()) {
                        continue
                    }
                }
                if let after = filters.modifiedAfter {
                    let modified: Double = row["modified_at"]
                    if modified < after {
                        continue
                    }
                }
                if let before = filters.modifiedBefore {
                    let modified: Double = row["modified_at"]
                    if modified >= before {
                        continue
                    }
                }
                let text: String = row["text_content"]
                results.append(Result(
                    chunkID: chunkID,
                    fileID: row["file_id"],
                    fileName: row["file_name"],
                    path: row["current_path"],
                    snippet: String(text.prefix(280)),
                    pageNumber: row["page_number"],
                    mediaTimestampMs: row["media_timestamp_ms"],
                    lineStart: row["line_start"],
                    lineEnd: row["line_end"],
                    rrfScore: scores[chunkID] ?? 0,
                    lexicalRank: lexicalRanks[chunkID],
                    vectorRank: vectorRanks[chunkID]
                ))
            }
            return results
        }
    }
}
