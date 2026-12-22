import Foundation
import Vision
import ImageIO
import UniformTypeIdentifiers

/// On-device OCR for images — screenshots first by design (they are the highest-value
/// text-bearing images on a Mac). Recognition runs at accurate level with language
/// correction off for speed; corrupt images throw rather than crash Vision.
public struct ImageOCRExtractor: FileExtractor {
    public static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "bmp", "webp"]
    public let maxBytes: Int64 = 100 * 1024 * 1024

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
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ExtractionError.corrupt("not a decodable image")
        }
        var recognized: [String] = []
        var visionError: Error?
        let request = VNRecognizeTextRequest { request, error in
            if let error {
                visionError = error
                return
            }
            for observation in (request.results as? [VNRecognizedTextObservation]) ?? [] {
                if let candidate = observation.topCandidates(1).first {
                    recognized.append(candidate.string)
                }
            }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw ExtractionError.corrupt("vision failed: \(error.localizedDescription)")
        }
        if visionError != nil && recognized.isEmpty {
            return []
        }
        var segments: [TextSegment] = []
        let text = recognized.joined(separator: "\n")
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            segments.append(TextSegment(text: text))
        }
        // Lightweight Vision classification + dominant color bucket for mymind/Fabric-style visual search.
        let visual = VisualTagger.analyze(imageURL: url)
        if !visual.summaryText.isEmpty {
            segments.append(TextSegment(text: visual.summaryText))
        }
        return segments
    }
}
