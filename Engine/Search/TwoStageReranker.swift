import Foundation

/// Phase C — Two-Stage Reranker.
/// Fuses lexical score + concept/entity match + calibrated semantic cosine similarity
/// + personal memory boost into a single explainable final rank.
public enum TwoStageReranker {
    public struct Signals: Sendable {
        public let baseScore: Int
        public let entityMatchCount: Int
        public let categoryMatchedIntent: Bool
        public let monthMatchedIntent: Bool
        public let semanticSimilarity: Double // 0 when below cosine gate
        public let personalMemoryBoost: Int

        public init(
            baseScore: Int,
            entityMatchCount: Int = 0,
            categoryMatchedIntent: Bool = false,
            monthMatchedIntent: Bool = false,
            semanticSimilarity: Double = 0,
            personalMemoryBoost: Int = 0
        ) {
            self.baseScore = baseScore
            self.entityMatchCount = entityMatchCount
            self.categoryMatchedIntent = categoryMatchedIntent
            self.monthMatchedIntent = monthMatchedIntent
            self.semanticSimilarity = semanticSimilarity
            self.personalMemoryBoost = personalMemoryBoost
        }
    }

    /// Computes final fused score. Every component is additive and bounded so
    /// exact filename matches remain rock-solid while semantic + memory signals
    /// reliably promote the file you actually meant.
    public static func fuse(_ s: Signals) -> Int {
        var total = s.baseScore
        total += min(s.entityMatchCount * 22, 66)
        if s.categoryMatchedIntent { total += 45 }
        if s.monthMatchedIntent { total += 35 }
        if s.semanticSimilarity > 0 {
            total += Int((s.semanticSimilarity * 60.0).rounded())
        }
        total += s.personalMemoryBoost
        return total
    }
}
