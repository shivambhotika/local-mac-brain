import Foundation

/// Packs extracted segments into ~512-token overlapping chunks for the index.
/// Chunks never merge segments from different source locations when the locations
/// differ in kind (a chunk is page- or line- or timestamp-anchored), so every chunk
/// keeps one exact citation target.
public struct Chunker: Sendable {
    public let targetTokens: Int
    public let overlapTokens: Int

    public init(targetTokens: Int = 512, overlapTokens: Int = 64) {
        self.targetTokens = targetTokens
        self.overlapTokens = overlapTokens
    }

    public struct Output: Sendable, Equatable {
        public var text: String
        public var tokenCount: Int
        public var pageNumber: Int?
        public var mediaTimestampMs: Int?
        public var lineStart: Int?
        public var lineEnd: Int?
    }

    public func chunk(segments: [TextSegment]) -> [Output] {
        var chunks: [Output] = []
        for segment in segments where !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let words = splitWords(segment.text)
            if TokenCounting.estimate(segment.text) <= targetTokens {
                chunks.append(Output(
                    text: segment.text,
                    tokenCount: TokenCounting.estimate(segment.text),
                    pageNumber: segment.pageNumber,
                    mediaTimestampMs: segment.mediaTimestampMs,
                    lineStart: segment.lineStart,
                    lineEnd: segment.lineEnd
                ))
                continue
            }
            // Oversized segment: sliding word window with overlap, sized by measured
            // tokens rather than a fixed word count so mixed-length text stays near the
            // target. Every piece keeps the segment's location.
            var start = 0
            while start < words.count {
                var end = start
                var chars = 0
                while end < words.count {
                    let wordChars = words[end].count + 1  // plus its separating space
                    if end > start && TokenCounting.estimateTokens(characters: chars + wordChars) > targetTokens {
                        break
                    }
                    chars += wordChars
                    end += 1
                }
                let text = words[start..<end].joined(separator: " ")
                chunks.append(Output(
                    text: text,
                    tokenCount: TokenCounting.estimate(text),
                    pageNumber: segment.pageNumber,
                    mediaTimestampMs: segment.mediaTimestampMs,
                    lineStart: segment.lineStart,
                    lineEnd: segment.lineEnd
                ))
                if end == words.count {
                    break
                }
                // Step forward but back off by the overlap in tokens, measured in words.
                var overlapChars = 0
                var stepEnd = end
                while stepEnd > start && TokenCounting.estimateTokens(characters: overlapChars) < overlapTokens {
                    stepEnd -= 1
                    overlapChars += words[stepEnd].count + 1
                }
                start = max(start + 1, stepEnd)
            }
        }
        return chunks
    }

    private func splitWords(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
}
