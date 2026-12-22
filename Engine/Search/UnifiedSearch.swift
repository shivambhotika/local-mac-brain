import Foundation
import GRDB

/// Single source of truth for search, semantic concept matching, reranking, and
/// personal memory across **every** Dowse surface:
/// - Mac Command Bar (`DowseAppState`)
/// - Phone Web App & Native iOS/Android (`dowse-server`)
/// - Coding Agents (`dowse-mcp`)
///
/// Pipeline (Phases A + B + C):
/// 1. `QueryRewriter`: turns messy natural language ("march gst return", "my kyc docs",
///    "bank proof") into structured core terms, concepts, month/kind/category intent.
/// 2. Stage 1 retrieval:
///    - Filename/path search (FTS5 explicit AND + spelling variants + LIKE fallback)
///    - Structured `file_entities` concept & entity search (works on iCloud dataless files)
///    - Gated lexical chunk content search (never surfaces unrelated "card"-only noise)
/// 3. Stage 2 reranking (`TwoStageReranker`):
///    - Fuses base lexical/folder score + entity/concept match + month/category intent
///    - Gated contextual semantic cosine score (`SemanticVectorEngine`)
///    - Recency-decayed personal memory boost (`PersonalMemoryStore`)
public struct UnifiedSearch: Sendable {
    public struct Hit: Sendable, Identifiable, Equatable {
        public var id: String { fileID }
        public let fileID: String
        public let chunkID: String
        public let fileName: String
        public let path: String
        public let ext: String
        public let byteSize: Int64
        public let modifiedAt: Double
        public let snippet: String
        public let pageNumber: Int?
        public let lineStart: Int?
        public let mediaTimestampMs: Int?
        public let matchKind: String // "name", "concept", or "content"
        public let score: Int
        public let isICloudOffloaded: Bool
        public let category: String
        public let matchedConcepts: [String]
    }

    public let database: BrainDatabase
    public let entityIndexer: EntityIndexer
    public let memory: PersonalMemoryStore
    public let embeddingProvider: CoreMLEmbeddingProvider
    private let searchEngine: SearchEngine
    private let hybridSearch: HybridSearch
    private let vectorEngine: SemanticVectorEngine

    public init(database: BrainDatabase, embeddings: any EmbeddingProvider = AppleNaturalLanguageEmbeddingProvider()) {
        self.database = database
        self.entityIndexer = EntityIndexer(database: database)
        self.memory = PersonalMemoryStore(database: database)
        self.embeddingProvider = CoreMLEmbeddingProvider(fallback: embeddings)
        self.searchEngine = SearchEngine(database: database)
        self.hybridSearch = HybridSearch(database: database, embeddings: self.embeddingProvider)
        self.vectorEngine = SemanticVectorEngine(embedder: self.embeddingProvider, minCosineSimilarity: 0.58)
    }

    public func search(query: String, kindFilter: String = "all", limit: Int = 25) async throws -> (hits: [Hit], latencyMs: Double) {
        let start = Date()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ([], 0)
        }

        // Phase C: structured query rewriting.
        let rewritten = QueryRewriter.rewrite(trimmed)
        let queryTokens = UnifiedSearch.tokenize(trimmed)
        let coreTokens = rewritten.coreTerms
        let effectiveFilter: String = {
            let lower = kindFilter.lowercased()
            if lower != "all" && !lower.isEmpty { return lower }
            return rewritten.kindFilter ?? "all"
        }()

        var seenFileIDs = Set<String>()
        struct RawCandidate: Sendable {
            let fileID: String
            let chunkID: String
            let fileName: String
            let path: String
            let ext: String
            let byteSize: Int64
            let modifiedAt: Double
            let isICloudOffloaded: Bool
            let snippet: String
            let pageNumber: Int?
            let lineStart: Int?
            let mediaTimestampMs: Int?
            let matchKind: String
            let baseScore: Int
            let category: String
            let matchedConcepts: [String]
            let entityValues: Set<String>
        }
        var rawCandidates: [RawCandidate] = []

        // Stage 1a: Filename/path search (FTS5 prefix + spelling variants + LIKE fallback).
        let nameHits = (try? searchEngine.search(query: trimmed, limit: limit * 3)) ?? []
        let extraNameHits: [FileSearchResult]
        if !coreTokens.isEmpty && coreTokens.count < queryTokens.count {
            extraNameHits = (try? searchEngine.search(query: coreTokens.joined(separator: " "), limit: limit * 2)) ?? []
        } else {
            extraNameHits = []
        }
        let allNameHits = nameHits + extraNameHits
        let nameIDs = allNameHits.map(\.id)
        let nameMeta = await fetchFileMeta(ids: nameIDs)
        let nameEntities = entityIndexer.fetchEntities(forFileIDs: nameIDs)
        for hit in allNameHits where seenFileIDs.insert(hit.id).inserted {
            let ext = (hit.fileName as NSString).pathExtension.lowercased()
            guard Self.matchesKind(ext: ext, fileName: hit.fileName, filter: effectiveFilter) else { continue }
            let meta = nameMeta[hit.id] ?? (hit.byteSize, 0, false)
            let precomputed = nameEntities[hit.id]
            let category = precomputed?.category ?? SemanticConcepts.classify(fileName: hit.fileName, path: hit.path, ext: ext).rawValue
            let entitySet = Set(precomputed?.entities ?? [])
            let base = Self.score(
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                matchKind: "name",
                queryTokens: queryTokens,
                rawQueryLower: trimmed.lowercased()
            )
            rawCandidates.append(RawCandidate(
                fileID: hit.id,
                chunkID: hit.id,
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                byteSize: meta.byteSize,
                modifiedAt: meta.modifiedAt,
                isICloudOffloaded: meta.isICloudOffloaded,
                snippet: "",
                pageNumber: nil,
                lineStart: nil,
                mediaTimestampMs: nil,
                matchKind: "name",
                baseScore: base,
                category: category,
                matchedConcepts: rewritten.matchedConcepts,
                entityValues: entitySet
            ))
        }

        // Stage 1b: Structured Entity & Concept Graph lookup (works for "my kyc docs", "bank proof", "tax filing").
        let entityQueryValues = Array(Set(rewritten.expandedTerms + rewritten.matchedConcepts))
        if !rewritten.matchedConcepts.isEmpty || rewritten.categoryHint != nil || rewritten.monthFilter != nil {
            let entityMatches = entityIndexer.findFileIDs(
                matchingEntities: entityQueryValues,
                categoryFilter: rewritten.categoryHint,
                limit: limit * 2
            )
            let missingIDs = entityMatches.keys.filter { !seenFileIDs.contains($0) }
            let metaRows = await fetchFullFileRows(ids: missingIDs)
            for row in metaRows where seenFileIDs.insert(row.id).inserted {
                guard Self.matchesKind(ext: row.ext, fileName: row.fileName, filter: effectiveFilter) else { continue }
                let matchInfo = entityMatches[row.id]
                let category = matchInfo?.category ?? SemanticConcepts.classify(fileName: row.fileName, path: row.path, ext: row.ext).rawValue
                let entitySet = Set(matchInfo?.matchedEntities ?? [])
                let base = Self.score(
                    fileName: row.fileName,
                    path: row.path,
                    ext: row.ext,
                    matchKind: "concept",
                    queryTokens: rewritten.expandedTerms,
                    rawQueryLower: trimmed.lowercased()
                )
                rawCandidates.append(RawCandidate(
                    fileID: row.id,
                    chunkID: row.id,
                    fileName: row.fileName,
                    path: row.path,
                    ext: row.ext,
                    byteSize: row.byteSize,
                    modifiedAt: row.modifiedAt,
                    isICloudOffloaded: row.isICloudOffloaded,
                    snippet: "",
                    pageNumber: nil,
                    lineStart: nil,
                    mediaTimestampMs: nil,
                    matchKind: "concept",
                    baseScore: base,
                    category: category,
                    matchedConcepts: matchInfo?.matchedEntities ?? rewritten.matchedConcepts,
                    entityValues: entitySet
                ))
            }
        }

        // Stage 1c: Lexical chunk content search (with core-token guard against generic noise).
        let contentHits = (try? await hybridSearch.search(query: trimmed, limit: limit * 3, includeVectorLeg: false).results) ?? []
        let contentIDs = contentHits.map(\.fileID).filter { !seenFileIDs.contains($0) }
        let contentMeta = await fetchFileMeta(ids: contentIDs)
        let contentEntities = entityIndexer.fetchEntities(forFileIDs: contentIDs)
        for hit in contentHits where seenFileIDs.insert(hit.fileID).inserted {
            let ext = (hit.fileName as NSString).pathExtension.lowercased()
            guard Self.matchesKind(ext: ext, fileName: hit.fileName, filter: effectiveFilter) else { continue }
            let meta = contentMeta[hit.fileID] ?? (0, 0, false)
            let cleanSnippet = hit.snippet
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !coreTokens.isEmpty {
                let haystack = (hit.fileName + " " + cleanSnippet).lowercased()
                let hasCoreMatch = coreTokens.contains { token in
                    let variants = Set(SearchEngine.spellingVariants(for: token) + (SemanticConcepts.conceptGroups[token] ?? []))
                    return variants.contains { haystack.contains($0) }
                }
                if !hasCoreMatch { continue }
            }
            let precomputed = contentEntities[hit.fileID]
            let category = precomputed?.category ?? SemanticConcepts.classify(fileName: hit.fileName, path: hit.path, ext: ext, textSnippet: cleanSnippet).rawValue
            let entitySet = Set(precomputed?.entities ?? [])
            let base = Self.score(
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                matchKind: "content",
                queryTokens: queryTokens,
                rawQueryLower: trimmed.lowercased(),
                snippet: cleanSnippet
            )
            rawCandidates.append(RawCandidate(
                fileID: hit.fileID,
                chunkID: hit.chunkID,
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                byteSize: meta.byteSize,
                modifiedAt: meta.modifiedAt,
                isICloudOffloaded: meta.isICloudOffloaded,
                snippet: cleanSnippet.count >= 12 ? String(cleanSnippet.prefix(180)) : "",
                pageNumber: hit.pageNumber,
                lineStart: hit.lineStart,
                mediaTimestampMs: hit.mediaTimestampMs,
                matchKind: "content",
                baseScore: base,
                category: category,
                matchedConcepts: rewritten.matchedConcepts,
                entityValues: entitySet
            ))
        }

        // Phase B: Calibrated semantic cosine scoring over contextual headers
        // (skipped when a strong lexical/concept match already dominates cleanly).
        let topBase = rawCandidates.map(\.baseScore).max() ?? 0
        let semanticScores: [String: Double]
        if topBase < 150 && !rawCandidates.isEmpty {
            let semanticInput = rawCandidates.prefix(16).map { c in
                let header = SemanticConcepts.contextualHeader(
                    fileName: c.fileName,
                    path: c.path,
                    ext: c.ext,
                    category: DocumentCategory(rawValue: c.category) ?? .other,
                    entities: c.entityValues.map { ExtractedEntity(type: "concept", value: $0) },
                    modifiedAt: c.modifiedAt
                )
                return (fileID: c.fileID, contextualText: header + (c.snippet.isEmpty ? "" : " " + c.snippet))
            }
            semanticScores = await vectorEngine.filterAndScore(
                query: rewritten.expandedTerms.joined(separator: " "),
                candidates: semanticInput
            )
        } else {
            semanticScores = [:]
        }

        // Phase C: Personal memory boost + two-stage reranking fusion.
        let memoryBoosts = memory.boosts(
            for: queryTokens,
            candidateIDs: rawCandidates.map(\.fileID)
        )

        let hits: [Hit] = rawCandidates.map { c in
            let entityHits = rewritten.expandedTerms.filter { c.entityValues.contains($0) }.count
            let categoryMatched = rewritten.categoryHint != nil && c.category == rewritten.categoryHint
            let monthMatched = rewritten.monthFilter != nil && c.entityValues.contains(rewritten.monthFilter!)
            let finalScore = TwoStageReranker.fuse(.init(
                baseScore: c.baseScore,
                entityMatchCount: entityHits,
                categoryMatchedIntent: categoryMatched,
                monthMatchedIntent: monthMatched,
                semanticSimilarity: semanticScores[c.fileID] ?? 0,
                personalMemoryBoost: memoryBoosts[c.fileID] ?? 0
            ))
            return Hit(
                fileID: c.fileID,
                chunkID: c.chunkID,
                fileName: c.fileName,
                path: c.path,
                ext: c.ext,
                byteSize: c.byteSize,
                modifiedAt: c.modifiedAt,
                snippet: c.snippet,
                pageNumber: c.pageNumber,
                lineStart: c.lineStart,
                mediaTimestampMs: c.mediaTimestampMs,
                matchKind: c.matchKind,
                score: finalScore,
                isICloudOffloaded: c.isICloudOffloaded,
                category: c.category,
                matchedConcepts: c.matchedConcepts
            )
        }

        let ranked = hits.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.modifiedAt > b.modifiedAt
        }
        let latencyMs = ((Date().timeIntervalSince(start) * 1000) * 10).rounded() / 10
        return (Array(ranked.prefix(limit)), latencyMs)
    }

    // MARK: - Unified Tokenization & Scoring

    /// Splits text on punctuation, underscores, hyphens, dots, AND CamelCase boundaries.
    /// Example: `ShivamBhotika_DriversLicense.pdf` -> `["shivam", "bhotika", "drivers", "license", "pdf"]`.
    public static func tokenize(_ text: String) -> [String] {
        var result = ""
        let chars = Array(text)
        for i in 0..<chars.count {
            let c = chars[i]
            if c.isUppercase && i > 0 {
                let prev = chars[i - 1]
                if prev.isLowercase || prev.isNumber {
                    result.append(" ")
                }
            }
            if c.isLetter || c.isNumber {
                result.append(c.lowercased())
            } else {
                result.append(" ")
            }
        }
        return result.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    public static func score(
        fileName: String,
        path: String,
        ext: String,
        matchKind: String,
        queryTokens: [String],
        rawQueryLower: String,
        snippet: String = ""
    ) -> Int {
        var score = 0
        let lowerName = fileName.lowercased()
        let lowerPath = path.lowercased()
        let lowerSnippet = snippet.lowercased()
        let nameTokens = Set(tokenize(fileName))

        if matchKind == "name" { score += 35 }
        else if matchKind == "concept" { score += 20 }
        if !rawQueryLower.isEmpty && lowerName.contains(rawQueryLower) { score += 50 }

        var matchedTokens = 0
        var snippetMatchedTokens = 0
        for qt in queryTokens {
            let variants = Set(SearchEngine.spellingVariants(for: qt))
            if nameTokens.contains(where: { nt in variants.contains(where: { v in nt == v || nt.hasPrefix(v) }) }) {
                matchedTokens += 1
            } else if variants.contains(where: { lowerName.contains($0) }) {
                matchedTokens += 1
            } else if !lowerSnippet.isEmpty && variants.contains(where: { lowerSnippet.contains($0) }) {
                snippetMatchedTokens += 1
            }
        }
        score += matchedTokens * 45 + snippetMatchedTokens * 20
        if !queryTokens.isEmpty && matchedTokens == queryTokens.count {
            score += 35
        } else if !queryTokens.isEmpty && (matchedTokens + snippetMatchedTokens) == queryTokens.count {
            score += 20
        }

        // Human documents > screenshots/images > code/dev configs.
        let humanDocs: Set<String> = ["pdf", "docx", "doc", "xlsx", "xls", "pptx", "ppt", "pages", "numbers", "key", "rtf", "csv"]
        let codeFiles: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "py", "cpp", "c", "h", "xml", "json", "jar", "kt", "rs", "go", "css", "html", "lock"]
        if humanDocs.contains(ext) {
            score += 55
        } else if codeFiles.contains(ext) {
            score -= 35
        }

        // Folder signal: real personal folders beat dev repos & UI mockups.
        if lowerPath.contains("/documents/") || lowerPath.contains("/downloads/") {
            score += 25
        }
        if lowerPath.contains("/essentials/") {
            score += 20
        }
        if lowerPath.contains("/local-mac-brain/")
            || lowerPath.contains("/antigravity projects/")
            || lowerPath.contains("/docs/design/")
            || lowerPath.contains("/sahayak-android/")
            || lowerPath.contains("/dist-site/")
            || lowerPath.contains("/dist/") {
            score -= 55
        }
        if lowerName.contains(".test.") || lowerName.contains(".spec.") || lowerName.contains("mock") {
            score -= 30
        }

        return score
    }

    public static func matchesKind(ext: String, fileName: String, filter: String) -> Bool {
        let lower = fileName.lowercased()
        switch filter {
        case "pdf": return ext == "pdf"
        case "img", "images": return ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"].contains(ext)
        case "screenshots": return lower.hasPrefix("screenshot") || lower.hasPrefix("screen shot") || lower.hasPrefix("cleanshot")
        case "doc", "docs": return ["md", "txt", "rtf", "doc", "docx", "pages", "csv", "xlsx", "xls", "key"].contains(ext)
        case "code": return ["swift", "py", "js", "ts", "tsx", "rs", "go", "c", "cpp", "h", "json", "sql", "sh", "kt"].contains(ext)
        default: return true
        }
    }

    public static func isICloudOffloaded(path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
              let status = values.ubiquitousItemDownloadingStatus else {
            return false
        }
        return status == .notDownloaded
    }

    private func fetchFileMeta(ids: [String]) async -> [String: (byteSize: Int64, modifiedAt: Double, isICloudOffloaded: Bool)] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [:] }
        return (try? await database.queue.read { db in
            var map: [String: (Int64, Double, Bool)] = [:]
            let placeholders = unique.map { _ in "?" }.joined(separator: ",")
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT id, byte_size, modified_at, is_icloud_offloaded FROM files WHERE id IN (\(placeholders))",
                arguments: StatementArguments(unique)
            )
            for row in rows {
                if let id = row["id"] as String? {
                    let offloaded = ((row["is_icloud_offloaded"] as Int64?) ?? 0) != 0
                    map[id] = ((row["byte_size"] as Int64?) ?? 0, (row["modified_at"] as Double?) ?? 0, offloaded)
                }
            }
            return map
        }) ?? [:]
    }

    private struct FullFileRow: Sendable {
        let id: String
        let fileName: String
        let path: String
        let ext: String
        let byteSize: Int64
        let modifiedAt: Double
        let isICloudOffloaded: Bool
    }

    private func fetchFullFileRows(ids: [String]) async -> [FullFileRow] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [] }
        return (try? await database.queue.read { db in
            let placeholders = unique.map { _ in "?" }.joined(separator: ",")
            let fetched = try Row.fetchAll(db, sql: """
                SELECT id, file_name, current_path, COALESCE(file_extension, '') AS ext, byte_size, modified_at, is_icloud_offloaded
                FROM files WHERE is_deleted = 0 AND id IN (\(placeholders))
                """, arguments: StatementArguments(unique))
            return fetched.map { row in
                FullFileRow(
                    id: row["id"],
                    fileName: row["file_name"],
                    path: row["current_path"],
                    ext: (row["ext"] as String).lowercased(),
                    byteSize: (row["byte_size"] as Int64?) ?? 0,
                    modifiedAt: (row["modified_at"] as Double?) ?? 0,
                    isICloudOffloaded: ((row["is_icloud_offloaded"] as Int64?) ?? 0) != 0
                )
            }
        }) ?? []
    }
}
