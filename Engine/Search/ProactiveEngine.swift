import Foundation
import GRDB

/// Proactive second-brain intelligence powered by `file_entities` and Apple Vision feature prints:
/// 1. `VisualDuplicateFinder`: clusters near-duplicate screenshots/photos/receipts (`distance < 12.0`).
/// 2. `InboxTriageAdvisor`: proposes 1-click undoable folder moves for unfiled Downloads.
/// 3. `DocumentRadar`: surfaces essential/time-sensitive docs (IDs, tax returns, contracts, travel).
public struct ProactiveEngine: Sendable {
    public struct TriageSuggestion: Sendable, Identifiable, Equatable {
        public var id: String { fileID }
        public let fileID: String
        public let fileName: String
        public let currentPath: String
        public let category: String
        public let suggestedFolder: String
        public let reason: String
    }

    public struct RadarItem: Sendable, Identifiable, Equatable {
        public var id: String { fileID }
        public let fileID: String
        public let fileName: String
        public let path: String
        public let category: String
        public let printedDate: String?
        public let isICloudOffloaded: Bool
    }

    public struct VisualDuplicateCluster: Sendable, Identifiable, Equatable {
        public var id: String { primaryPath }
        public let primaryPath: String
        public let duplicatePaths: [String]
        public let minDistance: Float
    }

    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Suggests smart folder moves for recent unfiled files sitting in `~/Downloads/`.
    public func inboxTriageSuggestions(limit: Int = 20) -> [TriageSuggestion] {
        struct RowData: Sendable {
            let id: String; let name: String; let path: String; let category: String
        }
        let rows: [RowData] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, e.category
                FROM files f
                JOIN file_entities e ON e.file_id = f.id AND e.entity_type = 'doc_type'
                WHERE f.is_deleted = 0
                  AND lower(f.current_path) LIKE '%/downloads/%'
                  AND e.category IN ('tax_return', 'invoice_receipt', 'bank_doc', 'id_proof', 'resume', 'contract', 'travel', 'credentials')
                ORDER BY f.modified_at DESC
                LIMIT ?
                """, arguments: [limit]).map { row in
                RowData(id: row["id"], name: row["file_name"], path: row["current_path"], category: row["category"])
            }
        }) ?? []

        return rows.map { r in
            let (folder, reason): (String, String) = {
                switch r.category {
                case "tax_return": return ("~/Documents/Finance/Tax", "Tax return sitting in Downloads")
                case "invoice_receipt": return ("~/Documents/Finance/Receipts", "Receipt/invoice detected")
                case "bank_doc": return ("~/Documents/Finance/Bank", "Bank document detected")
                case "id_proof": return ("~/Documents/Essentials/ID", "ID proof should live in Essentials")
                case "credentials": return ("~/Documents/Essentials/Recovery", "Recovery/credentials kit")
                case "resume": return ("~/Documents/Career", "Resume/CV in Downloads")
                case "contract": return ("~/Documents/Legal/Contracts", "Contract/agreement detected")
                case "travel": return ("~/Documents/Travel", "Travel/ticket document detected")
                default: return ("~/Documents", "Categorized document")
                }
            }()
            return TriageSuggestion(
                fileID: r.id,
                fileName: r.name,
                currentPath: r.path,
                category: r.category,
                suggestedFolder: folder,
                reason: reason
            )
        }
    }

    /// Surfaces essential documents (IDs, tax returns, bank proofs, credentials, travel, contracts)
    /// along with any extracted printed month/year for quick renewal & audit checks.
    public func documentRadar(limit: Int = 30) -> [RadarItem] {
        struct RowData: Sendable {
            let id: String; let name: String; let path: String; let category: String; let month: String?; let offloaded: Int64
        }
        let rows: [RowData] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, d.category,
                       m.entity_value AS printed_month, f.is_icloud_offloaded
                FROM files f
                JOIN file_entities d ON d.file_id = f.id AND d.entity_type = 'doc_type'
                LEFT JOIN file_entities m ON m.file_id = f.id AND m.entity_type = 'month'
                WHERE f.is_deleted = 0
                  AND d.category IN ('id_proof', 'credentials', 'bank_doc', 'tax_return', 'travel', 'contract')
                  AND lower(f.current_path) NOT LIKE '%/local-mac-brain/%'
                  AND lower(f.current_path) NOT LIKE '%/antigravity projects/%'
                  AND lower(f.current_path) NOT LIKE '%/node_modules/%'
                  AND lower(f.current_path) NOT LIKE '%/third_party/%'
                  AND NOT (lower(f.file_name) IN ('license', 'license.txt', 'license.md') OR lower(f.file_name) LIKE '%-license%')
                  AND lower(f.file_extension) NOT IN ('webp', 'svg', 'css', 'js', 'ts', 'py', 'swift', 'c', 'h')
                ORDER BY (lower(f.current_path) LIKE '%/documents/essentials/%') DESC, f.modified_at DESC
                LIMIT ?
                """, arguments: [limit]).map { row in
                RowData(
                    id: row["id"],
                    name: row["file_name"],
                    path: row["current_path"],
                    category: row["category"],
                    month: row["printed_month"],
                    offloaded: (row["is_icloud_offloaded"] as Int64?) ?? 0
                )
            }
        }) ?? []

        return rows.map { r in
            RadarItem(
                fileID: r.id,
                fileName: r.name,
                path: r.path,
                category: r.category,
                printedDate: r.month,
                isICloudOffloaded: r.offloaded != 0
            )
        }
    }

    /// Clusters near-duplicate local images using Apple Silicon Vision feature prints.
    /// Bounded to `maxImages` so scans remain fast and low-RAM.
    public func findVisualDuplicates(imagePaths: [String], threshold: Float = 12.0, maxImages: Int = 40) -> [VisualDuplicateCluster] {
        let localPaths = imagePaths
            .prefix(maxImages)
            .filter { FileManager.default.fileExists(atPath: $0) && !UnifiedSearch.isICloudOffloaded(path: $0) }
        var prints: [(path: String, print: Any)] = []
        for path in localPaths {
            if let fp = VisualTagger.featurePrint(for: URL(fileURLWithPath: path)) {
                prints.append((path, fp))
            }
        }
        var consumed = Set<Int>()
        var clusters: [VisualDuplicateCluster] = []
        for i in 0..<prints.count where !consumed.contains(i) {
            var dupes: [String] = []
            var minDist: Float = .greatestFiniteMagnitude
            for j in (i + 1)..<prints.count where !consumed.contains(j) {
                if let dist = VisualTagger.visualDistance(
                    between: URL(fileURLWithPath: prints[i].path),
                    and: URL(fileURLWithPath: prints[j].path)
                ), dist <= threshold {
                    dupes.append(prints[j].path)
                    minDist = min(minDist, dist)
                    consumed.insert(j)
                }
            }
            if !dupes.isEmpty {
                consumed.insert(i)
                clusters.append(VisualDuplicateCluster(
                    primaryPath: prints[i].path,
                    duplicatePaths: dupes,
                    minDistance: minDist
                ))
            }
        }
        return clusters
    }
}
