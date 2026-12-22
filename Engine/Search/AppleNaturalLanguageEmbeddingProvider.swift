import Foundation
import NaturalLanguage

/// Zero-download, on-device semantic embeddings powered by Apple's NaturalLanguage
/// framework (`NLEmbedding.sentenceEmbedding`), running natively on Apple Silicon.
///
/// Vectors from `NLEmbedding` are typically 512 dimensions already on modern macOS;
/// when a platform revision returns a different width, the vector is deterministically
/// resampled into the 512-dim `vec0` schema before L2-normalization and `Int8`
/// quantization. Falls back to `DeterministicEmbeddingProvider` only if the OS
/// embedding asset is unavailable on the current machine.
public struct AppleNaturalLanguageEmbeddingProvider: EmbeddingProvider, Sendable {
    private let fallback = DeterministicEmbeddingProvider()
    public static let dimensions = 512

    public init() {}

    /// True when macOS has a usable on-device sentence embedding asset installed.
    public static var isNativeEmbeddingAvailable: Bool {
        NLEmbedding.sentenceEmbedding(for: .english) != nil
    }

    public func embed(texts: [String]) async throws -> [[Int8]] {
        guard let sentenceEmbedding = NLEmbedding.sentenceEmbedding(for: .english) else {
            return try await fallback.embed(texts: texts)
        }
        var results: [[Int8]] = []
        results.reserveCapacity(texts.count)
        for text in texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let vector = sentenceEmbedding.vector(for: trimmed), !vector.isEmpty else {
                let fallbackVec = try await fallback.embed(texts: [text])
                results.append(fallbackVec[0])
                continue
            }
            results.append(Self.quantizeTo512Int8(vector))
        }
        return results
    }

    /// Deterministically maps an arbitrary-width `Double` embedding into 512 L2-normalized
    /// signed `Int8` lanes suitable for sqlite-vec `vec_int8(...)`.
    public static func quantizeTo512Int8(_ source: [Double]) -> [Int8] {
        var projected = [Double](repeating: 0, count: dimensions)
        if source.count == dimensions {
            projected = source
        } else if source.count > dimensions {
            // Fold higher-dim vectors deterministically so no energy is dropped.
            for (index, value) in source.enumerated() {
                projected[index % dimensions] += value
            }
        } else {
            for (index, value) in source.enumerated() {
                projected[index] = value
            }
        }

        let norm = projected.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else {
            return [Int8](repeating: 0, count: dimensions)
        }
        return projected.map { value in
            Int8(clamping: Int((value / norm * 120.0).rounded()))
        }
    }
}
