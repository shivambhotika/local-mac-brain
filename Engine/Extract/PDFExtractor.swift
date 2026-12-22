import Foundation
import PDFKit
import CoreGraphics

/// PDF text with exact page numbers — the citation and Quick Look deep-jump unit.
/// Automatically falls back to on-device Vision OCR (`ImageOCRExtractor.recognizeText`)
/// on **scanned / image-only pages** (capped at 10 scanned pages per PDF, max 1600 px edge)
/// so scanned IDs, cheques, leases, and receipts become fully searchable.
public struct PDFExtractor: FileExtractor {
    public static let supportedExtensions: Set<String> = ["pdf"]
    public let maxBytes: Int64 = 200 * 1024 * 1024
    /// Cap scanned-page OCR per PDF so a 500-page scanned book never stalls indexing.
    private static let maxOCRPagesPerDocument = 10
    private static let maxRenderEdge: CGFloat = 1600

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
        var ocrPagesUsed = 0

        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else {
                continue
            }
            let text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count >= 20 {
                segments.append(TextSegment(text: text, pageNumber: index + 1))
                continue
            }
            // Scanned / image-only page fallback via Apple Vision OCR.
            guard ocrPagesUsed < Self.maxOCRPagesPerDocument,
                  let rendered = Self.renderPageToCGImage(page) else {
                if !text.isEmpty {
                    segments.append(TextSegment(text: text, pageNumber: index + 1))
                }
                continue
            }
            ocrPagesUsed += 1
            if let observations = try? ImageOCRExtractor.recognizeText(in: rendered) {
                let ocrText = ImageOCRExtractor.formatReadingOrder(observations)
                if !ocrText.isEmpty {
                    segments.append(TextSegment(text: ocrText, pageNumber: index + 1))
                }
            } else if !text.isEmpty {
                segments.append(TextSegment(text: text, pageNumber: index + 1))
            }
        }
        return segments
    }

    private static func renderPageToCGImage(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0 && bounds.height > 0 else { return nil }
        let longest = max(bounds.width, bounds.height)
        let scale = min(maxRenderEdge / longest, 2.0)
        let pixelW = max(1, Int((bounds.width * scale).rounded()))
        let pixelH = max(1, Int((bounds.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }
}
