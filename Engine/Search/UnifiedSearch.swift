import Foundation
import GRDB

/// Single source of truth for search & ranking across **every** Dowse surface:
/// - Mac Command Bar (`DowseAppState`)
/// - Phone Web App & Native iOS/Android (`dowse-server`)
/// - Coding Agents (`dowse-mcp`)
///
/// Design invariants:
/// 1. **One tokenizer:** Splits filenames/queries on spaces, `_`, `-`, `.`, AND CamelCase
///    boundaries so `ShivamBhotika_DriversLicense.pdf` matches `drivers`, `license`, `licence`.
/// 2. **One ranking model:** Exact filename token match > substring > content;
///    real user PDFs/docs in `Documents`/`Downloads` always beat code, repos, and mockups;
///    strictly deduplicated by `fileID`.
/// 3. **Zero surprises:** Every hit exposes `isICloudOffloaded` without ever downloading bytes.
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
        public let matchKind: String // "name" or "content"
        public let score: Int
        public let isICloudOffloaded: Bool
    }

    private let database: BrainDatabase
    private let searchEngine: SearchEngine
    private let hybridSearch: HybridSearch

    public init(database: BrainDatabase, embeddings: any EmbeddingProvider = DeterministicEmbeddingProvider()) {
        self.database = database
        self.searchEngine = SearchEngine(database: database)
        self.hybridSearch = HybridSearch(database: database, embeddings: embeddings)
    }

    public func search(query: String, kindFilter: String = "all", limit: Int = 25) async throws -> (hits: [Hit], latencyMs: Double) {
        let start = Date()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ([], 0)
        }
        let queryTokens = Self.tokenize(trimmed)
        let filter = kindFilter.lowercased()

        var seenFileIDs = Set<String>()
        var candidates: [Hit] = []

        // 1. Filename/path search (FTS5 prefix + spelling variants + LIKE substring fallback).
        let nameHits = (try? searchEngine.search(query: trimmed, limit: limit * 3)) ?? []
        let coreTokens = queryTokens.filter { !Self.genericFileWords.contains($0) }
        let extraNameHits: [FileSearchResult]
        if coreTokens.count >= 1 && coreTokens.count < queryTokens.count {
            let coreQuery = coreTokens.joined(separator: " ")
            extraNameHits = (try? searchEngine.search(query: coreQuery, limit: limit * 2)) ?? []
        } else {
            extraNameHits = []
        }
        let allNameHits = nameHits + extraNameHits
        let nameIDs = allNameHits.map(\.id)
        let nameMeta = await fetchFileMeta(ids: nameIDs)
        for hit in allNameHits where seenFileIDs.insert(hit.id).inserted {
            let ext = (hit.fileName as NSString).pathExtension.lowercased()
            guard Self.matchesKind(ext: ext, fileName: hit.fileName, filter: filter) else { continue }
            let meta = nameMeta[hit.id] ?? (hit.byteSize, 0)
            let score = Self.score(
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                matchKind: "name",
                queryTokens: queryTokens,
                rawQueryLower: trimmed.lowercased()
            )
            candidates.append(Hit(
                fileID: hit.id,
                chunkID: hit.id,
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                byteSize: meta.byteSize,
                modifiedAt: meta.modifiedAt,
                snippet: "",
                pageNumber: nil,
                lineStart: nil,
                mediaTimestampMs: nil,
                matchKind: "name",
                score: score,
                isICloudOffloaded: Self.isICloudOffloaded(path: hit.path)
            ))
        }

        // 2. Lexical chunk content search (no unfiltered vector junk when term is absent).
        let contentHits = (try? await hybridSearch.search(query: trimmed, limit: limit * 3, includeVectorLeg: false).results) ?? []
        let contentIDs = contentHits.map(\.fileID).filter { !seenFileIDs.contains($0) }
        let contentMeta = await fetchFileMeta(ids: contentIDs)
        for hit in contentHits where seenFileIDs.insert(hit.fileID).inserted {
            let ext = (hit.fileName as NSString).pathExtension.lowercased()
            guard Self.matchesKind(ext: ext, fileName: hit.fileName, filter: filter) else { continue }
            let meta = contentMeta[hit.fileID] ?? (0, 0)
            let cleanSnippet = hit.snippet
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Require at least one non-generic query token to appear in filename or snippet
            // so queries like "aadhar card" never surface unrelated UX books matching only "card".
            if !coreTokens.isEmpty {
                let haystack = (hit.fileName + " " + cleanSnippet).lowercased()
                let hasCoreMatch = coreTokens.contains { token in
                    SearchEngine.spellingVariants(for: token).contains { haystack.contains($0) }
                }
                if !hasCoreMatch { continue }
            }
            let score = Self.score(
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                matchKind: "content",
                queryTokens: queryTokens,
                rawQueryLower: trimmed.lowercased(),
                snippet: cleanSnippet
            )
            candidates.append(Hit(
                fileID: hit.fileID,
                chunkID: hit.chunkID,
                fileName: hit.fileName,
                path: hit.path,
                ext: ext,
                byteSize: meta.byteSize,
                modifiedAt: meta.modifiedAt,
                snippet: cleanSnippet.count >= 12 ? String(cleanSnippet.prefix(180)) : "",
                pageNumber: hit.pageNumber,
                lineStart: hit.lineStart,
                mediaTimestampMs: hit.mediaTimestampMs,
                matchKind: "content",
                score: score,
                isICloudOffloaded: Self.isICloudOffloaded(path: hit.path)
            ))
        }

        let ranked = candidates.sorted { a, b in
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

    /// Generic noun suffixes users often type alongside document names ("aadhar card", "resume pdf").
    private static let genericFileWords: Set<String> = [
        "card", "file", "files", "doc", "docs", "document", "documents",
        "pdf", "image", "img", "photo", "pic", "copy", "scan", "my"
    ]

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

        if matchKind == "name" { score += 30 }
        if !rawQueryLower.isEmpty && lowerName.contains(rawQueryLower) { score += 50 }

        // Reward every matching token (including spelling variants) in the CamelCase/underscore-split filename.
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
            score += 35 // All query tokens present in filename
        } else if !queryTokens.isEmpty && (matchedTokens + snippetMatchedTokens) == queryTokens.count {
            score += 20 // All query tokens covered by filename + snippet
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

    private func fetchFileMeta(ids: [String]) async -> [String: (byteSize: Int64, modifiedAt: Double)] {
        guard !ids.isEmpty else { return [:] }
        return (try? await database.queue.read { db in
            var map: [String: (Int64, Double)] = [:]
            for id in ids {
                if let row = try Row.fetchOne(db, sql: "SELECT byte_size, modified_at FROM files WHERE id = ?", arguments: [id]) {
                    map[id] = ((row["byte_size"] as Int64?) ?? 0, (row["modified_at"] as Double?) ?? 0)
                }
            }
            return map
        }) ?? [:]
    }
}
