import Foundation

/// A located piece of extracted text. The source location is what citations and
/// Quick Look deep jumps are made of: PDF page, text line range or media timestamp.
public struct TextSegment: Sendable, Equatable {
    public var text: String
    public var pageNumber: Int?
    public var lineStart: Int?
    public var lineEnd: Int?
    public var mediaTimestampMs: Int?

    public init(text: String, pageNumber: Int? = nil, lineStart: Int? = nil, lineEnd: Int? = nil, mediaTimestampMs: Int? = nil) {
        self.text = text
        self.pageNumber = pageNumber
        self.lineStart = lineStart
        self.lineEnd = lineEnd
        self.mediaTimestampMs = mediaTimestampMs
    }
}

public enum ExtractionError: Error, Equatable {
    case unsupportedType
    case fileTooLarge(actual: Int64, cap: Int64)
    case encrypted
    case empty
    case corrupt(String)
    case timeout
}

/// One extractor per content family. Every extractor has a size cap and is run under
/// a timeout by the pipeline; corrupt and odd files must throw rather than crash or
/// hang (fixture tests cover encrypted PDFs, 0-byte files, huge media, non-UTF8 text).
public protocol FileExtractor: Sendable {
    /// Lowercase extensions without the dot.
    static var supportedExtensions: Set<String> { get }
    /// Files above this many bytes are skipped rather than read into memory.
    var maxBytes: Int64 { get }
    /// Segments in reading order. Empty text is normal for some files (image-only PDFs
    /// until OCR lands, binary junk) and is NOT an error by itself.
    func extract(url: URL) async throws -> [TextSegment]
}

/// Rough token estimate: 4 characters per token is the standard chunking heuristic
/// and deliberately stable across platforms — exact tokenizer fidelity is not needed
/// for fixed-size chunk windows.
public enum TokenCounting {
    public static func estimate(_ text: String) -> Int {
        estimateTokens(characters: text.count)
    }

    public static func estimateTokens(characters: Int) -> Int {
        max(1, characters / 4)
    }
}
