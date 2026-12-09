import Foundation

/// Turns text into int8-quantized 512-dimensional embeddings. The production provider
/// lives in the XPC inference service (Phase D); tests and the eval harness use a
/// deterministic local fake, so retrieval quality is measured against the real thing
/// while the pipeline is verifiable everywhere.
public protocol EmbeddingProvider: Sendable {
    /// Embeds a batch of texts. Output count must equal input count; each vector is
    /// exactly 512 int8 dimensions.
    func embed(texts: [String]) async throws -> [[Int8]]
}

/// Deterministic offline embedder for tests and pipeline development: hashes token
/// shingles into vector positions, so texts sharing vocabulary land near each other.
/// Not a semantic model — good enough to exercise every code path end to end.
public struct DeterministicEmbeddingProvider: EmbeddingProvider {
    public init() {}

    public func embed(texts: [String]) async throws -> [[Int8]] {
        texts.map { text in
            var vector = [Int8](repeating: 0, count: 512)
            let tokens = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            for token in tokens {
                // Two independent hashes per token spread the signal and reduce collisions.
                var hasher1 = Hasher()
                hasher1.combine(token)
                let h1 = hasher1.finalize()
                var hasher2 = Hasher()
                hasher2.combine(String(token.reversed()))
                let h2 = hasher2.finalize()
                let position1 = abs(h1) % 512
                let position2 = abs(h2) % 512
                vector[position1] = saturatingAdd(vector[position1], 40)
                vector[position2] = saturatingAdd(vector[position2], 40)
            }
            return vector
        }
    }

    private func saturatingAdd(_ a: Int8, _ b: Int8) -> Int8 {
        let sum = Int(a) + Int(b)
        return Int8(clamping: sum)
    }
}
