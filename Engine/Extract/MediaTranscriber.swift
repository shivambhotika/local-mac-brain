import Foundation
import AVFoundation
#if canImport(Speech)
import Speech
#endif

/// On-device audio/video metadata & timestamped transcription using Apple `AVFoundation`
/// and `Speech` (`SFSpeechRecognizer`).
/// Gracefully skips speech recognition when microphone/speech authorization has not
/// been granted yet so background indexing never blocks or crashes.
public struct MediaTranscriber: Sendable {
    public static let supportedExtensions: Set<String> = ["m4a", "mp3", "wav", "aac", "mp4", "mov", "m4v"]

    public init() {}

    /// Returns timestamped transcript segments when on-device speech recognition is authorized
    /// and available; otherwise returns an empty array safely.
    public func transcribe(url: URL, locale: Locale = Locale(identifier: "en-US")) async -> [TextSegment] {
        #if canImport(Speech)
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            return []
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false

        return await withCheckedContinuation { continuation in
            var resumed = false
            let task = recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let error {
                    _ = error
                    resumed = true
                    continuation.resume(returning: [])
                    return
                }
                guard let result, result.isFinal else { return }
                resumed = true
                // Group transcription segments into ~15-second searchable chunks with ms timestamps.
                var chunks: [TextSegment] = []
                var bucketWords: [String] = []
                var bucketStartMs: Int?
                for seg in result.bestTranscription.segments {
                    let ms = Int((seg.timestamp * 1000.0).rounded())
                    if bucketStartMs == nil { bucketStartMs = ms }
                    bucketWords.append(seg.substring)
                    if let start = bucketStartMs, (ms - start) >= 15_000 {
                        chunks.append(TextSegment(text: bucketWords.joined(separator: " "), mediaTimestampMs: start))
                        bucketWords.removeAll(keepingCapacity: true)
                        bucketStartMs = nil
                    }
                }
                if !bucketWords.isEmpty {
                    chunks.append(TextSegment(text: bucketWords.joined(separator: " "), mediaTimestampMs: bucketStartMs ?? 0))
                }
                continuation.resume(returning: chunks)
            }
            _ = task
        }
        #else
        return []
        #endif
    }
}
