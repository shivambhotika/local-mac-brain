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

public protocol NetworkTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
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

    public init(transport: any NetworkTransport = URLSessionTransport(), networkAccessEnabled: Bool = true) {
        self.transport = transport
        self.networkAccessEnabled = networkAccessEnabled
    }

    public func setNetworkAccessEnabled(_ enabled: Bool) {
        networkAccessEnabled = enabled
    }

    public func isNetworkAccessEnabled() -> Bool {
        networkAccessEnabled
    }

    public func data(
        for request: URLRequest,
        purpose: NetworkPurpose,
        context: NetworkRequestContext
    ) async throws -> (Data, URLResponse) {
        guard networkAccessEnabled else {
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
            throw NetworkGateError.purposeNotAuthorized(purpose)
        }

        return try await transport.data(for: request)
    }
}
