import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Phase C — Query Rewriter.
/// Turns messy natural-language queries ("that march gst return", "my kyc docs",
/// "hdfc bank proof") into structured search intent (`coreTerms`, `expandedTerms`,
/// `kindFilter`, `monthFilter`, `categoryHint`).
///
/// Always runs a zero-latency deterministic pass first. When macOS 26+ Apple Intelligence
/// is available AND the query is conversational (`>= 4` words), can optionally enrich
/// terms via on-device `SystemLanguageModel.default`.
public struct RewrittenQuery: Sendable, Equatable {
    public let original: String
    public let coreTerms: [String]
    public let expandedTerms: [String]
    public let matchedConcepts: [String]
    public let kindFilter: String?
    public let monthFilter: String?    // "YYYY-MM"
    public let yearFilter: String?     // "YYYY"
    public let categoryHint: String?   // DocumentCategory.rawValue
}

public enum QueryRewriter {
    private static let stopWords: Set<String> = [
        "my", "the", "a", "an", "of", "for", "from", "in", "on", "at", "to", "is", "are",
        "was", "that", "this", "those", "these", "me", "show", "find", "where", "what",
        "get", "file", "files", "doc", "docs", "document", "documents", "copy", "scan", "card"
    ]

    private static let monthMap: [String: String] = [
        "january": "01", "jan": "01", "february": "02", "feb": "02", "march": "03", "mar": "03",
        "april": "04", "apr": "04", "may": "05", "june": "06", "jun": "06",
        "july": "07", "jul": "07", "august": "08", "aug": "08", "september": "09", "sep": "09", "sept": "09",
        "october": "10", "oct": "10", "november": "11", "nov": "11", "december": "12", "dec": "12"
    ]

    public static func rewrite(_ rawQuery: String, now: Date = Date()) -> RewrittenQuery {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = UnifiedSearch.tokenize(trimmed)

        var kindFilter: String?
        var monthMM: String?
        var yearYYYY: String?
        var coreTerms: [String] = []

        for token in tokens {
            if token == "pdf" || token == "pdfs" {
                kindFilter = "pdf"
                continue
            }
            if token == "screenshot" || token == "screenshots" {
                kindFilter = "screenshots"
                continue
            }
            if token == "image" || token == "images" || token == "photo" || token == "photos" {
                kindFilter = "img"
                continue
            }
            if let mm = monthMap[token] {
                monthMM = mm
                continue
            }
            if token.count == 4, token.hasPrefix("20"), Int(token) != nil {
                yearYYYY = token
                continue
            }
            if stopWords.contains(token) {
                continue
            }
            coreTerms.append(token)
        }

        // Preserve raw tokens if everything was filtered out (e.g. searching literally "card").
        if coreTerms.isEmpty {
            coreTerms = tokens
        }

        let monthFilter: String?
        if let mm = monthMM {
            let y = yearYYYY ?? String(Calendar(identifier: .gregorian).component(.year, from: now))
            monthFilter = "\(y)-\(mm)"
        } else {
            monthFilter = nil
        }

        let conceptExpansion = SemanticConcepts.expandConcepts(tokens: coreTerms)

        // Infer category hint for stronger ranking on natural-language intent queries.
        let categoryHint: String? = {
            let set = Set(conceptExpansion.matchedConceptKeys + coreTerms)
            if set.contains("kyc") || set.contains("id") || set.contains("identity") || set.contains("aadhaar") || set.contains("aadhar") || set.contains("passport") {
                return DocumentCategory.idProof.rawValue
            }
            if set.contains("tax") || set.contains("filing") || set.contains("gst") || set.contains("gstr3b") || set.contains("itr") {
                return DocumentCategory.taxReturn.rawValue
            }
            if set.contains("bank") || set.contains("cheque") {
                return DocumentCategory.bankDoc.rawValue
            }
            if set.contains("salary") || set.contains("payslip") || set.contains("invoice") || set.contains("receipt") || set.contains("bill") {
                return DocumentCategory.invoiceReceipt.rawValue
            }
            if set.contains("password") || set.contains("recovery") || set.contains("secret") || set.contains("1password") {
                return DocumentCategory.credentials.rawValue
            }
            if set.contains("travel") || set.contains("flight") || set.contains("visa") {
                return DocumentCategory.travel.rawValue
            }
            if set.contains("cv") || set.contains("resume") {
                return DocumentCategory.resume.rawValue
            }
            if set.contains("contract") || set.contains("agreement") || set.contains("rent") {
                return DocumentCategory.contract.rawValue
            }
            return nil
        }()

        return RewrittenQuery(
            original: trimmed,
            coreTerms: coreTerms,
            expandedTerms: conceptExpansion.expandedTerms,
            matchedConcepts: conceptExpansion.matchedConceptKeys,
            kindFilter: kindFilter,
            monthFilter: monthFilter,
            yearFilter: yearYYYY,
            categoryHint: categoryHint
        )
    }

    /// Optional Tier 0 enrichment for long conversational queries on macOS 26+.
    /// Falls back instantly to deterministic `rewrite(_:)` when unavailable or slow.
    public static func rewriteWithIntelligence(_ rawQuery: String) async -> RewrittenQuery {
        let base = rewrite(rawQuery)
        guard base.coreTerms.count >= 4 else { return base }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let prompt = """
                Extract 2 to 4 concise lowercase search keywords (no punctuation, comma-separated) for finding this personal file on a Mac.
                Query: "\(rawQuery)"
                """
            let session = LanguageModelSession(instructions: "Output ONLY comma-separated lowercase keywords.")
            if let response = try? await session.respond(to: prompt) {
                let extra = response.content
                    .lowercased()
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && $0.count <= 24 }
                if !extra.isEmpty {
                    let merged = Array(Set(base.expandedTerms + extra))
                    return RewrittenQuery(
                        original: base.original,
                        coreTerms: base.coreTerms,
                        expandedTerms: merged,
                        matchedConcepts: base.matchedConcepts,
                        kindFilter: base.kindFilter,
                        monthFilter: base.monthFilter,
                        yearFilter: base.yearFilter,
                        categoryHint: base.categoryHint
                    )
                }
            }
        }
        #endif
        return base
    }
}
