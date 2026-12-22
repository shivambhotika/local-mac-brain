import Foundation

/// Plain text and source code, with line ranges for citation jumps. Non-UTF8 files
/// fall back to Latin-1 before giving up; binary junk is rejected by a NUL check on
/// the first block rather than producing garbage chunks.
public struct PlainTextExtractor: FileExtractor {
    public static let supportedExtensions: Set<String> = [
        "txt", "md", "markdown", "swift", "py", "js", "ts", "json", "yaml", "yml",
        "xml", "html", "css", "sh", "rb", "go", "rs", "c", "h", "cpp", "hpp", "java",
        "kt", "csv", "log", "tex", "rtf", "sql", "toml", "ini", "cfg"
    ]
    public let maxBytes: Int64 = 20 * 1024 * 1024

    public init() {}

    public func extract(url: URL) throws -> [TextSegment] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? Int64) ?? 0
        if size == 0 {
            throw ExtractionError.empty
        }
        if size > maxBytes {
            throw ExtractionError.fileTooLarge(actual: size, cap: maxBytes)
        }
        // FileHandle reads are unambiguously local; the networking audit bans the
        // Data initializer because it silently supports remote URLs.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = handle.readDataToEndOfFile()
        let block = data.prefix(8192)
        if block.contains(0) {
            throw ExtractionError.corrupt("binary content in a text path")
        }
        let text: String
        if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8
        } else if let latin1 = String(data: data, encoding: .isoLatin1) {
            text = latin1
        } else {
            throw ExtractionError.corrupt("no readable text encoding")
        }
        let lines = text.components(separatedBy: .newlines)
        guard !lines.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExtractionError.empty
        }
        // Line-block segments (~120 lines) keep ranges tight enough to jump to.
        var segments: [TextSegment] = []
        let blockSize = 120
        var index = 0
        while index < lines.count {
            let end = min(lines.count, index + blockSize)
            let blockText = lines[index..<end].joined(separator: "\n")
            if !blockText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                segments.append(TextSegment(text: blockText, lineStart: index + 1, lineEnd: end))
            }
            index = end
        }
        return segments
    }
}
