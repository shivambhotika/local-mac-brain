import Foundation

public enum NetworkPurpose: String, CaseIterable, Codable, Sendable {
    case webCapture
    case modelDownload
    case updateCheck
    case pairedDevice
}

public enum NetworkRequestContext: Equatable, Sendable {
    case userInitiated
    case approvedPairedDeviceSession
    case automaticUpdateChecksEnabled
}

public enum NetworkGateError: Error, Equatable, Sendable {
    case networkAccessDisabled
    case purposeNotAuthorized(NetworkPurpose)
}

public enum NetworkEventOutcome: String, Equatable, Sendable {
    case allowed
    case deniedKillSwitch
    case deniedPurpose
}

public struct NetworkEvent: Equatable, Sendable {
    public var id: String
    public var occurredAt: Double
    public var purpose: NetworkPurpose
    public var host: String
    public var outcome: NetworkEventOutcome
    public var byteCount: Int64

    public init(id: String, occurredAt: Double, purpose: NetworkPurpose, host: String, outcome: NetworkEventOutcome, byteCount: Int64) {
        self.id = id
        self.occurredAt = occurredAt
        self.purpose = purpose
        self.host = host
        self.outcome = outcome
        self.byteCount = byteCount
    }
}

public protocol NetworkTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)

    /// Streaming variant for large payloads (model downloads): delivers byte chunks as
    /// they arrive so progress is real and memory stays flat. Default implementations
    /// may buffer; the production transport streams.
    func stream(for request: URLRequest, onChunk: @Sendable (Data) -> Void) async throws -> URLResponse
}

public extension NetworkTransport {
    func stream(for request: URLRequest, onChunk: @Sendable (Data) -> Void) async throws -> URLResponse {
        let (data, response) = try await data(for: request)
        onChunk(data)
        return response
    }
}

/// Receives every allow/deny decision. Used for the live log in Settings → Network
/// and for persistence in the database; must be fast and non-blocking.
public protocol NetworkEventSink: Sendable {
    func record(_ event: NetworkEvent)
}

public struct URLSessionTransport: NetworkTransport {
    public init() {}

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await URLSession.shared.data(for: request)
    }

    public func stream(for request: URLRequest, onChunk: @Sendable (Data) -> Void) async throws -> URLResponse {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        // Buffered flushing: per-byte iteration is the only API shape, so accumulate
        // 256 KB blocks or progress callbacks become the bottleneck on fast links.
        var buffer = Data()
        buffer.reserveCapacity(262_144)
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 262_144 {
                onChunk(buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if !buffer.isEmpty {
            onChunk(buffer)
        }
        return response
    }
}

public actor NetworkGate {
    private let transport: any NetworkTransport
    private var networkAccessEnabled: Bool
    private let eventSink: (any NetworkEventSink)?
    private let persistState: (@Sendable (Bool) -> Void)?

    /// - Parameters:
    ///   - networkAccessEnabled: initial kill-switch state. Load the persisted value before init (bug 13).
    ///   - persistState: called synchronously on every kill-switch change so the value survives restarts.
    public init(
        transport: any NetworkTransport = URLSessionTransport(),
        networkAccessEnabled: Bool = true,
        eventSink: (any NetworkEventSink)? = nil,
        persistState: (@Sendable (Bool) -> Void)? = nil
    ) {
        self.transport = transport
        self.networkAccessEnabled = networkAccessEnabled
        self.eventSink = eventSink
        self.persistState = persistState
    }

    public func setNetworkAccessEnabled(_ enabled: Bool) {
        networkAccessEnabled = enabled
        persistState?(enabled)
    }

    public func isNetworkAccessEnabled() -> Bool {
        networkAccessEnabled
    }

    /// Schemes that are never network access. file:// reads must always pass (review bug 9).
    private static func isNetworkScheme(_ scheme: String?) -> Bool {
        guard let scheme else { return false }
        switch scheme.lowercased() {
        case "http", "https", "ws", "wss", "ftp":
            return true
        default:
            return false
        }
    }

    public func data(
        for request: URLRequest,
        purpose: NetworkPurpose,
        context: NetworkRequestContext
    ) async throws -> (Data, URLResponse) {
        // Non-network schemes (file:, data:, about:) are never gated; they are not network access.
        guard Self.isNetworkScheme(request.url?.scheme) else {
            return try await transport.data(for: request)
        }

        let host = request.url?.host ?? ""

        guard networkAccessEnabled else {
            emit(purpose: purpose, host: host, outcome: .deniedKillSwitch, byteCount: 0)
            throw NetworkGateError.networkAccessDisabled
        }

        let authorized = switch (purpose, context) {
        case (.pairedDevice, .approvedPairedDeviceSession), (.pairedDevice, .userInitiated):
            true
        case (.webCapture, .userInitiated), (.modelDownload, .userInitiated), (.updateCheck, .userInitiated):
            true
        case (.updateCheck, .automaticUpdateChecksEnabled):
            true
        default:
            false
        }

        guard authorized else {
            emit(purpose: purpose, host: host, outcome: .deniedPurpose, byteCount: 0)
            throw NetworkGateError.purposeNotAuthorized(purpose)
        }

        do {
            let (data, response) = try await transport.data(for: request)
            emit(purpose: purpose, host: host, outcome: .allowed, byteCount: Int64(data.count))
            return (data, response)
        } catch {
            emit(purpose: purpose, host: host, outcome: .allowed, byteCount: 0)
            throw error
        }
    }

    /// Gated streaming download for large payloads. Same authorization rules as
    /// data(for:purpose:context:); chunks flow to the caller as they arrive and the
    /// audit event records the transferred total. Cancellation propagates through
    /// the task — partial data already handed to the caller stays the caller's problem
    /// (the download manager stages it for resume).
    public func bytes(
        for request: URLRequest,
        purpose: NetworkPurpose,
        context: NetworkRequestContext,
        onProgress: @Sendable (Int64, Int64) -> Void
    ) async throws -> (Data, URLResponse) {
        guard Self.isNetworkScheme(request.url?.scheme) else {
            let collector = StreamCollector()
            let response = try await transport.stream(for: request) { chunk in
                collector.append(chunk)
            }
            return (collector.data, response)
        }

        let host = request.url?.host ?? ""

        guard networkAccessEnabled else {
            emit(purpose: purpose, host: host, outcome: .deniedKillSwitch, byteCount: 0)
            throw NetworkGateError.networkAccessDisabled
        }

        let authorized = switch (purpose, context) {
        case (.pairedDevice, .approvedPairedDeviceSession), (.pairedDevice, .userInitiated):
            true
        case (.webCapture, .userInitiated), (.modelDownload, .userInitiated), (.updateCheck, .userInitiated):
            true
        case (.updateCheck, .automaticUpdateChecksEnabled):
            true
        default:
            false
        }

        guard authorized else {
            emit(purpose: purpose, host: host, outcome: .deniedPurpose, byteCount: 0)
            throw NetworkGateError.purposeNotAuthorized(purpose)
        }

        // Progress reports bytes transferred in this session; the caller knows the
        // total from its own metadata (the manifest pins byte sizes) and adds any
        // resumed offset itself. collected buffers in memory for hashing — acceptable
        // for the ~865 MB tier-1 model, and streaming-to-disk is the Milestone 4
        // refinement if larger tiers ship.
        do {
            let collector = StreamCollector()
            let response = try await transport.stream(for: request) { chunk in
                collector.append(chunk)
                onProgress(collector.transferred, 0)
            }
            emit(purpose: purpose, host: host, outcome: .allowed, byteCount: collector.transferred)
            return (collector.data, response)
        } catch {
            emit(purpose: purpose, host: host, outcome: .allowed, byteCount: 0)
            throw error
        }
    }

    /// Mutable accumulation across @Sendable chunk callbacks: the lock makes the
    /// concurrency contract explicit rather than fighting captured-var rules.
    private final class StreamCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        private(set) var transferred: Int64 = 0

        var data: Data {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        func append(_ chunk: Data) {
            lock.lock()
            storage.append(chunk)
            transferred += Int64(chunk.count)
            lock.unlock()
        }
    }

    private func emit(purpose: NetworkPurpose, host: String, outcome: NetworkEventOutcome, byteCount: Int64) {
        let event = NetworkEvent(
            id: UUID().uuidString,
            occurredAt: Date().timeIntervalSince1970,
            purpose: purpose,
            host: host,
            outcome: outcome,
            byteCount: byteCount
        )
        eventSink?.record(event)
    }
}
