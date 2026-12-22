import Foundation
import Speech
import AVFoundation

/// Audio/video transcription with the Apple Speech framework, strictly on-device
/// (SPEC 5.2: `requiresOnDeviceRecognition`). Segments carry millisecond timestamps
/// so citations jump to the exact playback position.
///
/// Speech recognition is a user-permissioned service; when permission or the locale
/// recognizer is unavailable the extractor throws `.corrupt` with the reason rather
/// than hanging, and the pipeline records the file as unextracted.
public struct MediaTranscriptExtractor: FileExtractor {
    public static let supportedExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "mp4", "mov", "m4v"]
    public let maxBytes: Int64 = 2 * 1024 * 1024 * 1024

    public init() {}

    public func extract(url: URL) async throws -> [TextSegment] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? Int64) ?? 0
        if size == 0 {
            throw ExtractionError.empty
        }
        if size > maxBytes {
            throw ExtractionError.fileTooLarge(actual: size, cap: maxBytes)
        }
        let asset = AVURLAsset(url: url)
        let duration: CMTime
        do {
            duration = try await asset.load(.duration)
        } catch {
            throw ExtractionError.corrupt("unreadable media: \(error.localizedDescription)")
        }
        guard duration.seconds > 0, !duration.seconds.isNaN else {
            throw ExtractionError.corrupt("unreadable media duration")
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en_US")), recognizer.isAvailable else {
            throw ExtractionError.corrupt("speech recognizer unavailable")
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw ExtractionError.corrupt("on-device recognition unsupported on this device")
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw ExtractionError.corrupt("speech recognition not authorized")
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false

        final class Collect: @unchecked Sendable {
            var segments: [TextSegment] = []
            var error: Error?
        }
        let collect = Collect()

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let lock = NSLock()
            let task = recognizer.recognitionTask(with: request) { result, error in
                lock.lock()
                if resumed {
                    lock.unlock()
                    return
                }
                lock.unlock()
                if let error {
                    collect.error = error
                    lock.lock()
                    resumed = true
                    lock.unlock()
                    continuation.resume(throwing: ExtractionError.corrupt("speech recognition failed: \(error.localizedDescription)"))
                    return
                }
                guard let result else {
                    return
                }
                if result.isFinal {
                    lock.lock()
                    resumed = true
                    lock.unlock()
                    continuation.resume(returning: collect.segments)
                    return
                }
                let text = result.bestTranscription.formattedString
                let timestampMs = Int(result.bestTranscription.segments.first.map { $0.timestamp * 1000 } ?? 0)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    collect.segments.append(TextSegment(text: text, mediaTimestampMs: timestampMs))
                }
            }
            _ = task
        }
    }
}
