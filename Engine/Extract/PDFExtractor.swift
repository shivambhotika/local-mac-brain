import Foundation
import PDFKit

/// PDF text with exact page numbers — the citation and Quick Look deep-jump unit.
/// Encrypted documents throw `.encrypted` rather than hanging on a password prompt;
/// corrupt documents throw `.corrupt` instead of crashing inside PDFKit.
public struct PDFExtractor: FileExtractor {
    public static let supportedExtensions: Set<String> = ["pdf"]
    public let maxBytes: Int64 = 200 * 1024 * 1024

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
        guard let document = PDFDocument(url: url) else {
            throw ExtractionError.corrupt("PDFKit could not parse the document")
        }
        if document.isEncrypted || document.isLocked {
            throw ExtractionError.encrypted
        }
        var segments: [TextSegment] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else {
                continue
            }
            let text = page.string ?? ""
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                segments.append(TextSegment(text: text, pageNumber: index + 1))
            }
        }
        return segments
    }
}
