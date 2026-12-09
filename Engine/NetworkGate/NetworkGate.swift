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
