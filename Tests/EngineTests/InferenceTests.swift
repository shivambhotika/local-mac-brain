import Foundation
import Testing
import CryptoKit
@testable import Engine

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }
    func read() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@Suite("Inference runtime lifecycle")
struct InferenceRuntimeTests {
    @Test("First touch loads, idle timeout unloads, pre-warm resets the clock")
    func lifecycle() async throws {
        let loads = Counter()
        let unloads = Counter()
        let runtime = InferenceRuntime(
            idleTimeout: 0.3,
            loadEngine: { loads.increment() },
            unloadEngine: { unloads.increment() }
        )
        #expect(!runtime.isLoaded)
        runtime.preWarm()
        #expect(runtime.isLoaded)
        #expect(loads.read() == 1)

        // Touch inside the window: no reload, no unload.
        try await Task.sleep(nanoseconds: 200_000_000)
        runtime.touch()
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(runtime.isLoaded)
        #expect(unloads.read() == 0)

        // Now let it go idle: unload fires.
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(!runtime.isLoaded)
        #expect(unloads.read() == 1)

        // Reload on next use.
        runtime.touch()
        #expect(loads.read() == 2)
        runtime.unloadNow()
    }

    @Test("Tier detection reports lexical-only when nothing is installed")
    func tierDetection() {
        let bare = TierDetection(isAppleIntelligenceAvailable: { false }, isEmbeddingModelInstalled: { false })
        #expect(bare.status() == .lexicalOnly)

        let full = TierDetection(isAppleIntelligenceAvailable: { true }, isEmbeddingModelInstalled: { true })
        let status = full.status()
        #expect(status.embeddingsAvailable)
        #expect(status.answeringAvailable)
        #expect(status.answeringTier == "apple-foundation-models")

        let fallback = TierDetection(isAppleIntelligenceAvailable: { false }, isEmbeddingModelInstalled: { true }, isFallbackLLMInstalled: { true })
        #expect(fallback.status().answeringTier == "fallback-gguf")
    }
}

@Suite("Model download manager")
struct ModelDownloadTests {
    private actor SpyTransportState {
        var requests: [URLRequest] = []
        func record(_ request: URLRequest) { requests.append(request) }
        func all() -> [URLRequest] { requests }
    }

    private final class SpyTransport: NetworkTransport, @unchecked Sendable {
        let state = SpyTransportState()
        var payload: Data
        init(payload: Data) { self.payload = payload }
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            await state.record(request)
            return (payload, URLResponse())
        }
        func stream(for request: URLRequest, onChunk: @Sendable (Data) -> Void) async throws -> URLResponse {
            await state.record(request)
            // Chunks exercise the progress path, not just completion.
            var offset = 0
            while offset < payload.count {
                let end = min(offset + 1024, payload.count)
                onChunk(payload[offset..<end])
                offset = end
            }
            return URLResponse()
        }
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func manifest(for payload: Data, sha256: String? = nil) -> ModelManifest {
        let hash = sha256 ?? SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        return ModelManifest(models: [
            .init(id: "test-model", fileName: "model.bin", downloadURL: URL(string: "https://huggingface.co/test/model.bin")!, byteSize: Int64(payload.count), sha256: hash, license: "Test", purpose: "Testing")
        ])
    }

    @Test("Download verifies SHA-256 and installs only on match")
    func verifiesHash() async throws {
        let payload = Data("fake model weights".utf8)
        let transport = SpyTransport(payload: payload)
        let gate = NetworkGate(transport: transport)
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ModelDownloadManager(gate: gate, manifest: manifest(for: payload), directory: root)

        let progress = Counter()
        try await manager.download(modelID: "test-model") { _ in progress.increment() }
        #expect(manager.state(for: "test-model") == .installed)
        #expect(manager.installURL(for: "test-model") != nil)
        #expect(progress.read() > 0)
        let installed = try Data(contentsOf: manager.installURL(for: "test-model")!)
        #expect(installed == payload)
    }

    @Test("Hash mismatch refuses installation")
    func rejectsTampered() async throws {
        let payload = Data("tampered weights".utf8)
        let transport = SpyTransport(payload: payload)
        let gate = NetworkGate(transport: transport)
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ModelDownloadManager(gate: gate, manifest: manifest(for: payload, sha256: "0000000000000000000000000000000000000000000000000000000000000000"), directory: root)

        await #expect(throws: ModelDownloadError.self) {
            try await manager.download(modelID: "test-model") { _ in }
        }
        #expect(manager.installURL(for: "test-model") == nil)
        if case .failed = manager.state(for: "test-model") {} else {
            Issue.record("expected failed state, got \(manager.state(for: "test-model"))")
        }
    }

    @Test("Kill switch blocks downloads through the gate")
    func killSwitchBlocks() async throws {
        let payload = Data("weights".utf8)
        let transport = SpyTransport(payload: payload)
        let gate = NetworkGate(transport: transport)
        await gate.setNetworkAccessEnabled(false)
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ModelDownloadManager(gate: gate, manifest: manifest(for: payload), directory: root)
        await #expect(throws: NetworkGateError.self) {
            try await manager.download(modelID: "test-model") { _ in }
        }
    }

    @Test("Delete removes installed weights and resets state")
    func deleteResets() async throws {
        let payload = Data("weights".utf8)
        let transport = SpyTransport(payload: payload)
        let gate = NetworkGate(transport: transport)
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ModelDownloadManager(gate: gate, manifest: manifest(for: payload), directory: root)
        try await manager.download(modelID: "test-model") { _ in }
        #expect(manager.state(for: "test-model") == .installed)
        try manager.delete(modelID: "test-model")
        #expect(manager.state(for: "test-model") == .notInstalled)
    }

    @Test("Resume sends a Range header when a staging file exists")
    func resumeSendsRange() async throws {
        let payload = Data("full weights here".utf8)
        let transport = SpyTransport(payload: payload)
        let gate = NetworkGate(transport: transport)
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = manifest(for: payload)
        // Seed a partial staging file — a previous interrupted download.
        try Data("full ".utf8).write(to: root.appendingPathComponent("model.bin.download"))
        let manager = ModelDownloadManager(gate: gate, manifest: manifest, directory: root)
        // Hash won't match since the spy returns the full payload rather than the
        // resumed tail; what matters is the Range header on the wire.
        _ = try? await manager.download(modelID: "test-model") { _ in }
        let requests = await transport.state.all()
        #expect(requests.first?.value(forHTTPHeaderField: "Range") == "bytes=5-")
    }
}
