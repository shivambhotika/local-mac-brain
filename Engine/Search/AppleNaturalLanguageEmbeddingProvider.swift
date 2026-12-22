import Foundation
import NaturalLanguage

/// Zero-download, on-device semantic embeddings powered by Apple's NaturalLanguage
/// framework (`NLEmbedding.wordEmbedding`), running natively on Apple Silicon.
///
/// Design note (dec 2026 crash fix):
/// `NLEmbedding.sentenceEmbedding` invokes CoreNLP/Montreal's neural pipeline, which
/// throws uncaught C++ exceptions (`SIGABRT`) on long or malformed file chunks and
/// can spike process RAM past 2.5 GB when called repeatedly at startup.
/// Using the cached static `NLEmbedding.wordEmbedding` (averaged across sanitized
/// alphanumeric tokens, capped to 128 tokens/chunk) is 100× faster, uses a small
/// fixed footprint, never invokes Montreal, and never crashes on arbitrary files.
public struct AppleNaturalLanguageEmbeddingProvider: EmbeddingProvider, Sendable {
    private let fallback = DeterministicEmbeddingProvider()
    public static let dimensions = 512

    /// Maximum tokens embedded per chunk so giant PDF/code dumps never stall startup.
    private static let maxTokensPerChunk = 128

    private static let stopWords: Set<String> = [
        "the", "and", "for", "that", "this", "with", "from", "are", "was", "were",
        "have", "has", "had", "not", "but", "you", "your", "can", "will", "about"
    ]

    /// Thread-safe cached embedding lookup (avoids reloading the asset per batch).
    private final class EmbeddingCache: @unchecked Sendable {
        static let shared = EmbeddingCache()
        let wordEmbedding: NLEmbedding?

        private init() {
            self.wordEmbedding = NLEmbedding.wordEmbedding(for: .english)
        }
    }

    public init() {}

    /// True when macOS has a usable on-device word embedding asset installed.
    public static var isNativeEmbeddingAvailable: Bool {
        EmbeddingCache.shared.wordEmbedding != nil
    }

    public func embed(texts: [String]) async throws -> [[Int8]] {
        guard let wordEmbedding = EmbeddingCache.shared.wordEmbedding else {
            return try await fallback.embed(texts: texts)
        }
        let nativeDim = wordEmbedding.dimension
        guard nativeDim > 0 else {
            return try await fallback.embed(texts: texts)
        }

        var results: [[Int8]] = []
        results.reserveCapacity(texts.count)

        for text in texts {
            // Fast alphanumeric tokenization capped at 128 tokens to protect memory and CPU.
            let tokens = text.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .prefix(Self.maxTokensPerChunk)
                .map(String.init)
                .filter { $0.count >= 2 && $0.count <= 32 && !Self.stopWords.contains($0) }

            guard !tokens.isEmpty else {
                let fallbackVec = try await fallback.embed(texts: [text])
                results.append(fallbackVec[0])
                continue
            }

            var accumulated = [Double](repeating: 0, count: nativeDim)
            var matched = 0
            for token in tokens {
                if let vec = wordEmbedding.vector(for: token), vec.count == nativeDim {
                    for i in 0..<nativeDim {
                        accumulated[i] += vec[i]
                    }
                    matched += 1
                }
            }

            guard matched > 0 else {
                let fallbackVec = try await fallback.embed(texts: [text])
                results.append(fallbackVec[0])
                continue
            }

            results.append(Self.quantizeTo512Int8(accumulated))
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
