import Foundation

public enum ModelTier: String, Codable, Sendable {
    case tier0System
    case tier1Embeddings
    case tier2CompactLLM
    case tier3UserProvided
}

public struct ModelAnswer: Codable, Equatable, Sendable {
    public var text: String
    public var citations: [String]

    public init(text: String, citations: [String]) {
        self.text = text
        self.citations = citations
    }
}

public protocol ModelProvider: Sendable {
    var tier: ModelTier { get }
    func embed(text: String) async throws -> [Int8]
    func answer(question: String, evidence: [String]) async throws -> ModelAnswer
}
