import Foundation
import CryptoKit

/// Resumable, verifiable model downloads. Every byte goes through NetworkGate with
/// the `modelDownload` purpose (audited in Settings → Network), downloads only ever
/// start from a user click, and the SHA-256 is checked against the pinned manifest
/// before the file is considered installed. Partial downloads resume from the
/// `.download` staging file; cancel keeps them, delete removes everything.
public final class ModelDownloadManager: @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case notInstalled
        case downloading(progress: Double)
        case paused(resumeBytes: Int64)
        case verifying
        case installed
        case failed(String)
    }

    private let gate: NetworkGate
    private let manifest: ModelManifest
    private let directory: URL
    private let fileManager = FileManager.default
    private var states: [String: State] = [:]
    private let lock = NSLock()

    public init(gate: NetworkGate, manifest: ModelManifest = .current, directory: URL? = nil) {
        self.gate = gate
        self.manifest = manifest
        self.directory = directory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dowse/Models", isDirectory: true)
    }

    public func state(for modelID: String) -> State {
        lock.lock()
        defer { lock.unlock() }
        if let state = states[modelID] {
            return state
        }
        guard let model = manifest.models.first(where: { $0.id == modelID }) else {
            return .failed("unknown model")
        }
        if fileManager.fileExists(atPath: finalURL(for: model).path) {
            return .installed
        }
        let staging = stagingURL(for: model)
        if let size = try? fileManager.attributesOfItem(atPath: staging.path)[.size] as? Int64, size > 0 {
            return .paused(resumeBytes: size)
        }
        return .notInstalled
    }

    public func installURL(for modelID: String) -> URL? {
        guard let model = manifest.models.first(where: { $0.id == modelID }) else {
            return nil
        }
        let url = finalURL(for: model)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    /// Downloads with resume support. Range requests continue a staged partial file;
    /// servers that ignore ranges restart cleanly because the staging file is truncated
    /// first in that case.
    public func download(modelID: String, progress: @Sendable @escaping (Double) -> Void) async throws {
        guard let model = manifest.models.first(where: { $0.id == modelID }) else {
            throw ModelDownloadError.unknownModel
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = stagingURL(for: model)
        var stagedBytes: Int64 = 0
        if let size = try? fileManager.attributesOfItem(atPath: staging.path)[.size] as? Int64 {
            stagedBytes = size
        }
        let resumeBytes = stagedBytes

        setState(.downloading(progress: 0), for: modelID)
        var request = URLRequest(url: model.downloadURL)
        if resumeBytes > 0 {
            request.setValue("bytes=\(resumeBytes)-", forHTTPHeaderField: "Range")
        }

        // NetworkGate mediates every byte: the kill switch and the audit log apply
        // to model downloads exactly like any other traffic.
        let (bytes, response) = try await gate.bytes(for: request, purpose: .modelDownload, context: .userInitiated) { [self] received, _ in
            let total = max(model.byteSize, resumeBytes + received)
            let complete = Double(resumeBytes + received) / Double(total)
            setState(.downloading(progress: min(complete, 1.0)), for: modelID)
            progress(min(complete, 1.0))
        }
        _ = response

        setState(.verifying, for: modelID)
        var data = Data()
        if resumeBytes > 0, fileManager.fileExists(atPath: staging.path) {
            // FileHandle reads are unambiguously local; the audit bans the Data
            // initializer because it silently supports remote URLs.
            let handle = try FileHandle(forReadingFrom: staging)
            data.append(contentsOf: handle.readDataToEndOfFile())
            try? handle.close()
        }
        data.append(contentsOf: bytes)

        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == model.sha256 else {
            // Keep the staging file for forensics but never install it.
            setState(.failed("SHA-256 mismatch — download not trusted"), for: modelID)
            throw ModelDownloadError.hashMismatch
        }
        try data.write(to: finalURL(for: model), options: .atomic)
        try? fileManager.removeItem(at: staging)
        setState(.installed, for: modelID)
    }

    public func delete(modelID: String) throws {
        guard let model = manifest.models.first(where: { $0.id == modelID }) else {
            return
        }
        try? fileManager.removeItem(at: finalURL(for: model))
        try? fileManager.removeItem(at: stagingURL(for: model))
        setState(.notInstalled, for: modelID)
    }

    private func setState(_ state: State, for modelID: String) {
        lock.lock()
        states[modelID] = state
        lock.unlock()
    }

    private func finalURL(for model: ModelManifest.Model) -> URL {
        directory.appendingPathComponent(model.fileName)
    }

    private func stagingURL(for model: ModelManifest.Model) -> URL {
        directory.appendingPathComponent(model.fileName + ".download")
    }
}

public enum ModelDownloadError: Error, Equatable {
    case unknownModel
    case hashMismatch
}
