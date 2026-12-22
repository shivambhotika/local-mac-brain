import Foundation
import Vision
import AppKit
import ImageIO

/// Fast, zero-download on-device image understanding using Apple's Vision framework
/// (`VNClassifyImageRequest`) plus an 8×8 dominant-color bucket detector.
/// Enables Fabric/mymind-style visual & color search ("blue chart", "receipt",
/// "whiteboard", "laptop") in a few milliseconds on Apple Silicon.
public struct VisualTags: Sendable, Equatable {
    public var labels: [String]
    public var dominantColor: String?

    public var summaryText: String {
        var parts: [String] = []
        if let color = dominantColor {
            parts.append("color:\(color)")
        }
        parts.append(contentsOf: labels)
        return parts.joined(separator: " ")
    }
}

public enum VisualTagger {
    /// Extracts top semantic labels (`confidence >= 0.35`) and dominant color bucket.
    /// Downsamples via `CGImageSource` thumbnailing so memory stays tiny even on 4K photos.
    public static func analyze(imageURL: URL) -> VisualTags {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 384,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            return VisualTags(labels: [], dominantColor: nil)
        }

        let labels = classify(cgImage: cgImage)
        let color = dominantColorBucket(cgImage: cgImage)
        return VisualTags(labels: labels, dominantColor: color)
    }

    private static func classify(cgImage: CGImage) -> [String] {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let results = request.results ?? []
            return results
                .filter { $0.confidence >= 0.35 }
                .prefix(6)
                .map { $0.identifier.replacingOccurrences(of: "_", with: " ").lowercased() }
        } catch {
            return []
        }
    }

    /// Samples an 8×8 RGBA bitmap to classify the dominant color cheaply with zero ML overhead.
    public static func dominantColorBucket(cgImage: CGImage) -> String? {
        let width = 8, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var rSum = 0.0, gSum = 0.0, bSum = 0.0
        let count = Double(width * height)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            rSum += Double(pixels[i])
            gSum += Double(pixels[i + 1])
            bSum += Double(pixels[i + 2])
        }
        let r = rSum / count / 255.0
        let g = gSum / count / 255.0
        let b = bSum / count / 255.0

        return colorName(r: r, g: g, b: b)
    }

    public static func colorName(r: Double, g: Double, b: Double) -> String {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC

        if maxC < 0.22 { return "dark" }
        if minC > 0.80 && delta < 0.12 { return "light" }
        if delta < 0.10 { return "gray" }

        var hue: Double = 0
        if maxC == r {
            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
        } else if maxC == g {
            hue = ((b - r) / delta) + 2
        } else {
            hue = ((r - g) / delta) + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }

        switch hue {
        case 0..<20, 340...360: return "red"
        case 20..<48: return "orange"
        case 48..<72: return "yellow"
        case 72..<165: return "green"
        case 165..<255: return "blue"
        case 255..<305: return "purple"
        default: return "pink"
        }
    }

    /// Computes an on-device Apple Silicon `VNFeaturePrintObservation` for visual
    /// similarity & near-duplicate clustering (cropped copies, WhatsApp forwards, screenshots).
    public static func featurePrint(for imageURL: URL) -> VNFeaturePrintObservation? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            return nil
        }
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            return request.results?.first as? VNFeaturePrintObservation
        } catch {
            return nil
        }
    }

    /// Lower distance = more visually similar (typically `< 12.0` indicates near-duplicates).
    public static func visualDistance(between a: URL, and b: URL) -> Float? {
        guard let fpA = featurePrint(for: a), let fpB = featurePrint(for: b) else {
            return nil
        }
        var distance: Float = 0
        do {
            try fpA.computeDistance(&distance, to: fpB)
            return distance
        } catch {
            return nil
        }
    }
}
