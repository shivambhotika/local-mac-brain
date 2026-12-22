import Foundation
import Vision
import ImageIO
import UniformTypeIdentifiers

/// High-signal, one-pass on-device OCR + visual intelligence for images & screenshots.
///
/// Upgrades over basic flat OCR:
/// - **Single-pass Vision handler**: runs text OCR, image classification, and QR/barcode
///   detection in ONE `VNImageRequestHandler.perform(...)` (zero duplicate image decodes).
/// - **Reading-order sorting**: groups observations into vertical row bands and sorts
///   left-to-right so tables, receipts, and 2-column IDs stay coherent.
/// - **Auto-language & correction**: enables `automaticallyDetectsLanguage` +
///   `usesLanguageCorrection` with confidence filtering (`>= 0.25`).
/// - **QR/barcode payloads**: extracts PNRs, UPI/payment IDs, tracking links, and URLs.
/// - **EXIF & orientation tags**: indexes dimensions, aspect (`landscape`/`portrait`/`square`),
///   and camera model when present.
public struct ImageOCRExtractor: FileExtractor {
    public static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "bmp", "webp"]
    public let maxBytes: Int64 = 100 * 1024 * 1024

    public init() {}

    /// Normalized OCR bounding box (origin bottom-left, 0..1) for Live Text-style match highlighting.
    public struct OCRHighlightBox: Sendable, Equatable {
        public let text: String
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double
        public let confidence: Float
    }

    /// Returns normalized highlight boxes for all lines matching `query` (case-insensitive).
    public static func extractBoxes(from imageURL: URL, matching query: String? = nil, minConfidence: Float = 0.25) -> [OCRHighlightBox] {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let observations = try? recognizeText(in: cgImage) else {
            return []
        }
        let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return observations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first,
                  candidate.confidence >= minConfidence else { return nil }
            let text = candidate.string
            if let needle, !needle.isEmpty, !text.lowercased().contains(needle) {
                return nil
            }
            let b = obs.boundingBox
            return OCRHighlightBox(
                text: text,
                x: Double(b.minX),
                y: Double(b.minY),
                width: Double(b.width),
                height: Double(b.height),
                confidence: candidate.confidence
            )
        }
    }

    /// Shared reading-order OCR helper (also used by `PDFExtractor` for scanned pages).
    public static func recognizeText(in cgImage: CGImage) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if #available(macOS 13.0, *) {
            request.automaticallyDetectsLanguage = true
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        return request.results ?? []
    }

    /// Groups Vision observations into horizontal row bands (top-to-bottom, left-to-right)
    /// so receipts, tables, and multi-column documents keep natural reading order.
    public static func formatReadingOrder(_ observations: [VNRecognizedTextObservation], minConfidence: Float = 0.25) -> String {
        struct PlacedLine {
            let text: String
            let topY: CGFloat // normalized bottom-left origin; higher = further up
            let leftX: CGFloat
            let height: CGFloat
        }
        let lines: [PlacedLine] = observations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first,
                  candidate.confidence >= minConfidence else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let box = obs.boundingBox
            return PlacedLine(text: text, topY: box.midY, leftX: box.minX, height: max(box.height, 0.01))
        }
        guard !lines.isEmpty else { return "" }

        // Sort top-to-bottom first.
        let sortedTopDown = lines.sorted { $0.topY > $1.topY }
        var rows: [[PlacedLine]] = []
        for line in sortedTopDown {
            if var lastRow = rows.last,
               let anchor = lastRow.first,
               abs(line.topY - anchor.topY) <= max(anchor.height * 0.65, 0.018) {
                lastRow.append(line)
                rows[rows.count - 1] = lastRow
            } else {
                rows.append([line])
            }
        }
        return rows.map { row in
            row.sorted { $0.leftX < $1.leftX }
                .map(\.text)
                .joined(separator: "  ")
        }.joined(separator: "\n")
    }

    public func extract(url: URL) throws -> [TextSegment] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? Int64) ?? 0
        if size == 0 {
            throw ExtractionError.empty
        }
        if size > maxBytes {
            throw ExtractionError.fileTooLarge(actual: size, cap: maxBytes)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ExtractionError.corrupt("not a decodable image")
        }

        // One-pass Vision handler: OCR + scene classification + QR/barcode detection.
        let ocrRequest = VNRecognizeTextRequest()
        ocrRequest.recognitionLevel = .accurate
        ocrRequest.usesLanguageCorrection = true
        if #available(macOS 13.0, *) {
            ocrRequest.automaticallyDetectsLanguage = true
        }
        let classifyRequest = VNClassifyImageRequest()
        let barcodeRequest = VNDetectBarcodesRequest()

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([ocrRequest, classifyRequest, barcodeRequest])
        } catch {
            // Fall back to OCR-only if a secondary Vision request fails on an unusual image.
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([ocrRequest])
            } catch {
                throw ExtractionError.corrupt("vision failed: \(error.localizedDescription)")
            }
        }

        var segments: [TextSegment] = []

        // 1. Reading-order OCR text
        let ocrText = Self.formatReadingOrder(ocrRequest.results ?? [])
        if !ocrText.isEmpty {
            segments.append(TextSegment(text: ocrText))
        }

        // 2. QR & barcode payloads (UPI IDs, PNRs, tracking URLs, invoice codes)
        let payloads = (barcodeRequest.results ?? [])
            .compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !payloads.isEmpty {
            let uniquePayloads = Array(Set(payloads)).prefix(8)
            segments.append(TextSegment(text: uniquePayloads.map { "barcode:\($0)" }.joined(separator: "\n")))
        }

        // 3. Scene labels + dominant color bucket (reuses the already-decoded CGImage!)
        var metaParts: [String] = []
        if let color = VisualTagger.dominantColorBucket(cgImage: image) {
            metaParts.append("color:\(color)")
        }
        let labels = (classifyRequest.results ?? [])
            .filter { $0.confidence >= 0.35 }
            .prefix(6)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ").lowercased() }
        metaParts.append(contentsOf: labels)

        // 4. Lightweight EXIF / dimension / orientation tags
        let w = image.width
        let h = image.height
        if w > 0 && h > 0 {
            let ratio = Double(w) / Double(h)
            let orientation = ratio > 1.15 ? "landscape" : (ratio < 0.87 ? "portrait" : "square")
            metaParts.append("orientation:\(orientation)")
            metaParts.append("dimensions:\(w)x\(h)")
        }
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let model = tiff[kCGImagePropertyTIFFModel] as? String,
           !model.isEmpty {
            metaParts.append("camera:\(model.lowercased())")
        }

        if !metaParts.isEmpty {
            segments.append(TextSegment(text: metaParts.joined(separator: " ")))
        }
        return segments
    }
}
