import Foundation

/// The XPC boundary between the app and com.dowsemac.Dowse.InferenceService.
/// NSXPCInterface requires NSObjectProtocol — methods complete through reply handlers
/// because XPC is async by nature. Embeddings cross as Data (512 int8 bytes per text,
/// concatenated) since only property-list types traverse the wire.
@objc public protocol InferenceServiceXPC {
    func preWarm(withReply reply: @escaping () -> Void)
    func embed(texts: [String], withReply reply: @escaping (Data?, NSError?) -> Void)
    func status(withReply reply: @escaping (NSDictionary) -> Void)
}

/// App-side provider: embeddings route through the XPC service, satisfying the same
/// EmbeddingProvider protocol the deterministic test fake does — the pipeline doesn't
/// care which it talks to.
public final class XPCEmbeddingProvider: EmbeddingProvider, @unchecked Sendable {
    private let connection: NSXPCConnection

    public init(connection: NSXPCConnection) {
        self.connection = connection
    }

    public func embed(texts: [String]) async throws -> [[Int8]] {
        try await withCheckedThrowingContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                continuation.resume(throwing: error)
            } as? InferenceServiceXPC
            guard let proxy else {
                continuation.resume(throwing: InferenceServiceError.serviceUnavailable)
                return
            }
            proxy.embed(texts: texts) { data, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, data.count == texts.count * 512 else {
                    continuation.resume(throwing: InferenceServiceError.malformedResponse)
                    return
                }
                let vectors = (0..<texts.count).map { index in
                    data[index * 512..<(index + 1) * 512].map { Int8(bitPattern: $0) }
                }
                continuation.resume(returning: vectors)
            }
        }
    }
}

public enum InferenceServiceError: Error {
    case serviceUnavailable
    case malformedResponse
    case modelNotInstalled
}
