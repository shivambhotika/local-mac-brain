import Foundation
import NaturalLanguage
import GRDB

/// Phase A — Concept synonym graph, document classification, and structured entity extraction.
/// Zero downloads, zero network, safe on arbitrary files AND iCloud `dataless` metadata.
public enum DocumentCategory: String, Sendable, CaseIterable {
    case idProof = "id_proof"
    case taxReturn = "tax_return"
    case bankDoc = "bank_doc"
    case invoiceReceipt = "invoice_receipt"
    case resume = "resume"
    case contract = "contract"
    case credentials = "credentials"
    case travel = "travel"
    case designBook = "design_book"
    case screenshot = "screenshot"
    case code = "code"
    case note = "note"
    case media = "media"
    case other = "other"

    public var displayLabel: String {
        switch self {
        case .idProof: return "ID Proof"
        case .taxReturn: return "Tax Return"
        case .bankDoc: return "Bank Document"
        case .invoiceReceipt: return "Invoice / Receipt"
        case .resume: return "Resume / CV"
        case .contract: return "Contract"
        case .credentials: return "Credentials"
        case .travel: return "Travel"
        case .designBook: return "Book / Design"
        case .screenshot: return "Screenshot"
        case .code: return "Code"
        case .note: return "Note"
        case .media: return "Media"
        case .other: return "Document"
        }
    }
}

public struct ExtractedEntity: Sendable, Equatable, Hashable {
    public let type: String  // "doc_type", "vendor", "month", "year", "concept"
    public let value: String // lowercase normalized
}

public enum SemanticConcepts {
    /// Bidirectional concept synonym graph connecting everyday human intent to real filenames.
    public static let conceptGroups: [String: [String]] = [
        "kyc": ["aadhaar", "aadhar", "adhar", "pan", "passport", "license", "licence", "voter", "cheque", "cheq", "ekyc"],
        "id": ["aadhaar", "aadhar", "adhar", "pan", "passport", "license", "licence", "voter", "idproof", "identity"],
        "identity": ["aadhaar", "aadhar", "adhar", "pan", "passport", "license", "licence", "voter"],
        "tax": ["gst", "gstr", "gstr3b", "gstr1", "itr", "tds", "form16", "tax", "challan", "26as"],
        "filing": ["gst", "gstr", "gstr3b", "gstr1", "itr", "tds", "form16", "return", "filing"],
        "bank": ["hdfc", "icici", "sbi", "axis", "kotak", "cheque", "check", "statement", "passbook", "ifsc", "bank"],
        "proof": ["cheque", "aadhaar", "aadhar", "passport", "license", "licence", "statement", "bill", "utility"],
        "salary": ["payslip", "salary", "payroll", "ctc", "offer", "compensation", "form16", "appraisal"],
        "payslip": ["payslip", "salary", "payroll", "wage"],
        "password": ["1password", "emergency", "kit", "recovery", "backup", "key", "passkey", "credential"],
        "recovery": ["1password", "emergency", "kit", "recovery", "seed", "backup"],
        "secret": ["1password", "emergency", "kit", "recovery", "credential"],
        "cv": ["resume", "cv", "biodata", "curriculum"],
        "resume": ["resume", "cv", "biodata"],
        "invoice": ["invoice", "bill", "receipt", "gst", "payment", "order"],
        "receipt": ["receipt", "invoice", "bill", "payment"],
        "bill": ["bill", "invoice", "receipt", "electricity", "broadband", "utility"],
        "travel": ["flight", "ticket", "boarding", "pnr", "itinerary", "hotel", "visa", "passport", "indigo", "airindia"],
        "flight": ["flight", "ticket", "boarding", "pnr", "itinerary", "airline"],
        "visa": ["visa", "passport", "itinerary", "flight", "embassy"],
        "contract": ["contract", "agreement", "nda", "msa", "mou", "lease", "rent", "deed"],
        "agreement": ["agreement", "contract", "nda", "msa", "mou", "lease", "rent"],
        "rent": ["rent", "lease", "agreement", "landlord", "deposit"],
        "medical": ["medical", "health", "insurance", "policy", "hospital", "prescription", "report", "lab", "claim"],
        "insurance": ["insurance", "policy", "claim", "premium", "health", "motor"],
        "hierarchy": ["refactoring", "laws", "ux", "design", "typography", "layout"],
        "typography": ["refactoring", "ux", "design", "font", "type"],
        "ux": ["ux", "laws", "refactoring", "design", "interface", "usability"]
    ]

    private static let knownVendors: Set<String> = [
        "hdfc", "icici", "sbi", "axis", "kotak", "amex", "stripe", "razorpay",
        "apple", "google", "amazon", "aws", "vercel", "supabase", "notion",
        "figma", "openai", "anthropic", "1password", "indigo", "uber", "swiggy",
        "zomato", "airtel", "jio", "zerodha", "groww", "upstox"
    ]

    private static let codeExts: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "py", "cpp", "c", "h", "xml",
        "json", "jar", "kt", "rs", "go", "css", "html", "sql", "sh", "lock"
    ]

    private static let mediaExts: Set<String> = [
        "mp4", "mov", "m4v", "mp3", "m4a", "wav", "flac", "aac"
    ]

    /// Expands query tokens through the concept synonym graph (preserving original tokens first).
    public static func expandConcepts(tokens: [String]) -> (expandedTerms: [String], matchedConceptKeys: [String]) {
        var expanded = Set<String>()
        var conceptKeys: [String] = []
        for token in tokens {
            expanded.insert(token)
            if let synonyms = conceptGroups[token] {
                conceptKeys.append(token)
                for s in synonyms { expanded.insert(s) }
            }
        }
        return (Array(expanded), conceptKeys)
    }

    /// Classifies a document safely using filename tokens, path, extension, and optional text snippet.
    public static func classify(fileName: String, path: String, ext: String, textSnippet: String = "") -> DocumentCategory {
        let lowerName = fileName.lowercased()
        let lowerPath = path.lowercased()
        let tokens = Set(UnifiedSearch.tokenize(fileName + " " + path))
        let snippetLower = textSnippet.lowercased()

        if lowerName.hasPrefix("screenshot") || lowerName.hasPrefix("screen shot") || lowerName.hasPrefix("cleanshot") {
            return .screenshot
        }
        if codeExts.contains(ext) {
            return .code
        }
        if mediaExts.contains(ext) {
            return .media
        }
        if tokens.contains("1password") || (tokens.contains("emergency") && tokens.contains("kit")) || tokens.contains("recovery") || tokens.contains("passkey") {
            return .credentials
        }
        let isDriversLicense = (tokens.contains("license") || tokens.contains("licence"))
            && (tokens.contains("driver") || tokens.contains("drivers") || tokens.contains("driving") || tokens.contains("dl"))
        let isNationalID = tokens.contains("aadhaar") || tokens.contains("aadhar") || tokens.contains("adhar")
            || tokens.contains("passport") || tokens.contains("voter")
            || (tokens.contains("pan") && tokens.contains("card"))
        if isNationalID || isDriversLicense {
            return .idProof
        }
        if tokens.contains(where: { $0.hasPrefix("gstr") || $0 == "gst" || $0 == "itr" || $0 == "tds" || $0 == "form16" || $0 == "26as" }) {
            return .taxReturn
        }
        if tokens.contains("cheque") || tokens.contains("passbook") || tokens.contains("ifsc")
            || (tokens.contains("bank") && tokens.contains("statement")) {
            return .bankDoc
        }
        if tokens.contains("resume") || tokens.contains("cv") || tokens.contains("biodata") {
            return .resume
        }
        if tokens.contains("invoice") || tokens.contains("receipt") || tokens.contains("bill")
            || snippetLower.contains("tax invoice") || snippetLower.contains("amount paid") {
            return .invoiceReceipt
        }
        if tokens.contains("contract") || tokens.contains("agreement") || tokens.contains("nda")
            || tokens.contains("lease") || tokens.contains("msa") || tokens.contains("mou") {
            return .contract
        }
        if tokens.contains("flight") || tokens.contains("boarding") || tokens.contains("itinerary")
            || tokens.contains("pnr") || tokens.contains("visa") || tokens.contains("ticket") {
            return .travel
        }
        if lowerPath.contains("z-library") || tokens.contains("ux") || tokens.contains("refactoring") || tokens.contains("typography") {
            return .designBook
        }
        if ext == "md" || ext == "txt" || ext == "rtf" {
            return .note
        }
        return .other
    }

    /// Extracts structured entities (doc types, vendors/banks, dates, concepts) safely with zero crashes.
    public static func extractEntities(
        fileName: String,
        path: String,
        ext: String,
        textSnippet: String = "",
        modifiedAt: Double = 0
    ) -> (category: DocumentCategory, entities: [ExtractedEntity]) {
        let category = classify(fileName: fileName, path: path, ext: ext, textSnippet: textSnippet)
        let combined = "\(fileName) \(path) \(textSnippet.prefix(600))"
        let tokens = Set(UnifiedSearch.tokenize(combined))
        var entities = Set<ExtractedEntity>()

        entities.insert(ExtractedEntity(type: "doc_type", value: category.rawValue))

        // Vendors / banks
        for vendor in knownVendors where tokens.contains(vendor) {
            entities.insert(ExtractedEntity(type: "vendor", value: vendor))
        }

        // Concept tags mapped from tokens present in filename/path/text
        for (concept, synonyms) in conceptGroups {
            if tokens.contains(concept) || synonyms.contains(where: { syn in tokens.contains(syn) || (syn.count >= 4 && tokens.contains(where: { $0.hasPrefix(syn) })) }) {
                entities.insert(ExtractedEntity(type: "concept", value: concept))
            }
        }

        // Structured Indian/global document identifiers inside OCR/PDF text
        if let gstinRange = combined.range(of: #"\b[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[1-9A-Z]{1}Z[0-9A-Z]{1}\b"#, options: .regularExpression) {
            entities.insert(ExtractedEntity(type: "gstin", value: String(combined[gstinRange]).lowercased()))
            entities.insert(ExtractedEntity(type: "concept", value: "tax"))
        }
        if let ifscRange = combined.range(of: #"\b[A-Z]{4}0[A-Z0-9]{6}\b"#, options: .regularExpression) {
            entities.insert(ExtractedEntity(type: "ifsc", value: String(combined[ifscRange]).lowercased()))
            entities.insert(ExtractedEntity(type: "concept", value: "bank"))
        }

        // Dates inside filename or OCR text (e.g. _032026, 2026-03, January2026)
        if let ym = extractYearMonth(from: fileName) ?? extractYearMonth(from: String(textSnippet.prefix(400))) {
            entities.insert(ExtractedEntity(type: "month", value: ym))
            entities.insert(ExtractedEntity(type: "year", value: String(ym.prefix(4))))
        } else if modifiedAt > 0 {
            let cal = Calendar(identifier: .gregorian)
            let date = Date(timeIntervalSince1970: modifiedAt)
            let y = cal.component(.year, from: date)
            let m = cal.component(.month, from: date)
            entities.insert(ExtractedEntity(type: "year", value: "\(y)"))
            entities.insert(ExtractedEntity(type: "month", value: String(format: "%04d-%02d", y, m)))
        }

        return (category, Array(entities))
    }

    /// Builds a contextual metadata header suitable for semantic embedding — works even on iCloud dataless files.
    public static func contextualHeader(
        fileName: String,
        path: String,
        ext: String,
        category: DocumentCategory,
        entities: [ExtractedEntity],
        modifiedAt: Double
    ) -> String {
        let folder = (path as NSString).deletingLastPathComponent
            .split(separator: "/").suffix(3).joined(separator: "/")
        let nameWords = UnifiedSearch.tokenize(fileName).joined(separator: " ")
        let entityWords = entities.map(\.value).sorted().prefix(12).joined(separator: " ")
        let monthStr = entities.first(where: { $0.type == "month" })?.value ?? ""
        return "File: \(nameWords) | Folder: \(folder) | Type: \(category.displayLabel) | Ext: \(ext) | Tags: \(entityWords) | Date: \(monthStr)"
    }

    private static let monthNames: [String: String] = [
        "january": "01", "jan": "01", "february": "02", "feb": "02", "march": "03", "mar": "03",
        "april": "04", "apr": "04", "may": "05", "june": "06", "jun": "06",
        "july": "07", "jul": "07", "august": "08", "aug": "08", "september": "09", "sep": "09", "sept": "09",
        "october": "10", "oct": "10", "november": "11", "nov": "11", "december": "12", "dec": "12"
    ]

    public static func extractYearMonth(from text: String) -> String? {
        let lower = text.lowercased()
        // Pattern 1: YYYY-MM or YYYY_MM
        if let r = lower.range(of: #"(20\d{2})[-_](0[1-9]|1[0-2])"#, options: .regularExpression) {
            return String(lower[r]).replacingOccurrences(of: "_", with: "-")
        }
        // Pattern 2: MMYYYY (common in GST returns like GSTR3B_..._032026.pdf)
        if let r = lower.range(of: #"(?<!\d)(0[1-9]|1[0-2])(20\d{2})(?!\d)"#, options: .regularExpression) {
            let s = String(lower[r])
            let mm = s.prefix(2)
            let yyyy = s.suffix(4)
            return "\(yyyy)-\(mm)"
        }
        // Pattern 3: MonthName + YYYY (e.g. January2026)
        for (name, mm) in monthNames {
            if lower.contains(name), let yr = lower.range(of: #"20\d{2}"#, options: .regularExpression) {
                return "\(lower[yr])-\(mm)"
            }
        }
        return nil
    }
}

/// Persists extracted document categories & entities in SQLite (`file_entities`).
public struct EntityIndexer: Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Backfills `file_entities` for any indexed file that does not yet have entries.
    /// Fast metadata-only pass: safe for 20k+ files and zero bytes downloaded for iCloud files.
    @discardableResult
    public func backfillMissing(limit: Int = 5_000) -> Int {
        struct PendingRow: Sendable {
            let id: String
            let fileName: String
            let path: String
            let ext: String
            let modifiedAt: Double
        }
        let rows: [PendingRow] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext, f.modified_at
                FROM files f
                WHERE f.is_deleted = 0
                  AND NOT EXISTS (SELECT 1 FROM file_entities e WHERE e.file_id = f.id)
                ORDER BY f.modified_at DESC
                LIMIT ?
                """, arguments: [limit]).map { row in
                PendingRow(
                    id: row["id"],
                    fileName: row["file_name"],
                    path: row["current_path"],
                    ext: (row["ext"] as String).lowercased(),
                    modifiedAt: row["modified_at"]
                )
            }
        }) ?? []
        guard !rows.isEmpty else { return 0 }

        let now = Date().timeIntervalSince1970
        try? database.write { db in
            for row in rows {
                let extracted = SemanticConcepts.extractEntities(
                    fileName: row.fileName,
                    path: row.path,
                    ext: row.ext,
                    modifiedAt: row.modifiedAt
                )
                for entity in extracted.entities {
                    try db.execute(sql: """
                        INSERT OR IGNORE INTO file_entities (file_id, category, entity_type, entity_value, created_at)
                        VALUES (?, ?, ?, ?, ?)
                        """, arguments: [row.id, extracted.category.rawValue, entity.type, entity.value, now])
                }
            }
        }
        return rows.count
    }

    /// Queries `file_entities` for candidate files matching any of the supplied concept/entity values.
    public func findFileIDs(matchingEntities values: [String], categoryFilter: String? = nil, limit: Int = 60) -> [String: (category: String, matchedEntities: [String])] {
        let normalized = Array(Set(values.map { $0.lowercased() }.filter { !$0.isEmpty }))
        guard !normalized.isEmpty else { return [:] }
        let placeholders = normalized.map { _ in "?" }.joined(separator: ",")
        var args: StatementArguments = StatementArguments(normalized)
        var sql = """
            SELECT file_id, category, entity_value
            FROM file_entities
            WHERE entity_value IN (\(placeholders))
            """
        if let cat = categoryFilter, !cat.isEmpty {
            sql += " AND category = ?"
            args += [cat]
        }
        sql += " LIMIT ?"
        args += [limit * 4]

        return (try? database.queue.read { db in
            var map: [String: (String, [String])] = [:]
            let rows = try Row.fetchAll(db, sql: sql, arguments: args)
            for row in rows {
                let fid: String = row["file_id"]
                let cat: String = row["category"]
                let val: String = row["entity_value"]
                var entry = map[fid] ?? (cat, [])
                if !entry.1.contains(val) {
                    entry.1.append(val)
                }
                map[fid] = entry
            }
            return map
        }) ?? [:]
    }

    /// One batched read of precomputed `category` + `entity_value`s for candidate IDs.
    /// Avoids re-running regexes/tokenizers on every search query.
    public func fetchEntities(forFileIDs ids: [String]) -> [String: (category: String, entities: [String])] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [:] }
        let placeholders = unique.map { _ in "?" }.joined(separator: ",")
        return (try? database.queue.read { db in
            var map: [String: (String, [String])] = [:]
            let rows = try Row.fetchAll(db, sql: """
                SELECT file_id, category, entity_value
                FROM file_entities
                WHERE file_id IN (\(placeholders))
                """, arguments: StatementArguments(unique))
            for row in rows {
                let fid: String = row["file_id"]
                let cat: String = row["category"]
                let val: String = row["entity_value"]
                var entry = map[fid] ?? (cat, [])
                entry.1.append(val)
                map[fid] = entry
            }
            return map
        }) ?? [:]
    }

    /// Enriches `file_entities` using extracted OCR/PDF text chunks so camera photos
    /// like `IMG_4821.JPG` or `scan_0042.pdf` become searchable by concept, vendor, GSTIN, IFSC, and date.
    @discardableResult
    public func backfillFromChunks(limit: Int = 4_000) -> Int {
        struct ChunkMetaRow: Sendable {
            let id: String
            let fileName: String
            let path: String
            let ext: String
            let modifiedAt: Double
            let text: String
        }
        let rows: [ChunkMetaRow] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, COALESCE(f.file_extension, '') AS ext,
                       f.modified_at, c.text_content
                FROM files f
                JOIN chunks c ON c.file_id = f.id AND c.chunk_index = 0
                WHERE f.is_deleted = 0
                ORDER BY f.modified_at DESC
                LIMIT ?
                """, arguments: [limit]).map { row in
                ChunkMetaRow(
                    id: row["id"],
                    fileName: row["file_name"],
                    path: row["current_path"],
                    ext: (row["ext"] as String).lowercased(),
                    modifiedAt: row["modified_at"],
                    text: row["text_content"]
                )
            }
        }) ?? []
        guard !rows.isEmpty else { return 0 }

        let now = Date().timeIntervalSince1970
        try? database.write { db in
            for row in rows {
                let extracted = SemanticConcepts.extractEntities(
                    fileName: row.fileName,
                    path: row.path,
                    ext: row.ext,
                    textSnippet: String(row.text.prefix(1200)),
                    modifiedAt: row.modifiedAt
                )
                for entity in extracted.entities {
                    try db.execute(sql: """
                        INSERT OR IGNORE INTO file_entities (file_id, category, entity_type, entity_value, created_at)
                        VALUES (?, ?, ?, ?, ?)
                        """, arguments: [row.id, extracted.category.rawValue, entity.type, entity.value, now])
                }
            }
        }
        return rows.count
    }

    /// Updates cached `files.is_icloud_offloaded` column in background so searches never
    /// issue synchronous per-hit filesystem/ubiquity `stat` calls.
    @discardableResult
    public func refreshICloudCache(limit: Int = 25_000) -> Int {
        let rows: [(id: String, path: String)] = (try? database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, current_path FROM files WHERE is_deleted = 0 LIMIT ?
                """, arguments: [limit]).map { row in
                (row["id"], row["current_path"])
            }
        }) ?? []
        guard !rows.isEmpty else { return 0 }

        var updates: [(String, Int)] = []
        updates.reserveCapacity(rows.count)
        for row in rows {
            let flag = UnifiedSearch.isICloudOffloaded(path: row.path) ? 1 : 0
            updates.append((row.id, flag))
        }
        try? database.write { db in
            for (id, flag) in updates {
                try db.execute(sql: "UPDATE files SET is_icloud_offloaded = ? WHERE id = ?", arguments: [flag, id])
            }
        }
        return updates.count
    }
}
