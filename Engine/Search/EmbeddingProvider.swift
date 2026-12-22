import Foundation
import CryptoKit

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

    /// Positions come from SHA-256 of the token, not Hasher: Swift's Hasher is
    /// per-process seeded (fine within a run, but opaque) and — worse — the original
    /// two-position/+40 design saturated Int8 so fast that token overlap had zero
    /// effect on distance (measured ratio 1.0 between sharing and disjoint texts).
    /// Eight spread positions per token with small increments keep values far from
    /// saturation, so shared vocabulary genuinely shortens distance.
    public func embed(texts: [String]) async throws -> [[Int8]] {
        texts.map { text in
            var raw = [Double](repeating: 0, count: 512)
            let tokens = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            for token in tokens {
                let digest = SHA256.hash(data: Data(token.utf8))
                let bytes = Array(digest)
                for lane in 0..<8 {
                    let position = Int(bytes[lane]) * 2 + lane % 2
                    raw[position] += 1
                }
            }
            // L2-normalize before quantizing. Unnormalized count vectors measure
            // length difference, not similarity — a long document sharing every
            // query token scored FARTHER than a disjoint one (measured ratio 1.05).
            // Real embedding models output normalized vectors; the fixture must
            // mimic that or the fusion harness tests nothing real.
            let norm = raw.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard norm > 0 else { return [Int8](repeating: 0, count: 512) }
            return raw.map { Int8(clamping: Int(($0 / norm * 100).rounded())) }
        }
    }
}
