import Foundation

/// The pinned model manifest. Hashes are the supply-chain contract: a download is
/// never used unless it matches, so a compromised mirror cannot silently swap weights.
/// Update deliberately, in a commit, with the size re-measured.
public struct ModelManifest: Sendable, Codable, Equatable {
    public struct Model: Sendable, Codable, Equatable {
        public var id: String
        public var fileName: String
        public var downloadURL: URL
        public var byteSize: Int64
        public var sha256: String
        public var license: String
        /// Human-readable purpose shown in Settings → Models.
        public var purpose: String
    }

    public var models: [Model]

    /// The shipping manifest. EmbeddingGemma is the Tier 1 search model: ~865 MB at
    /// Q8_0, Matryoshka-truncated to 512 dimensions in the embedding pipeline.
    /// Hashes must be filled from the upstream release before the download ships —
    /// a placeholder hash fails verification loudly rather than silently passing.
    public static let current = ModelManifest(models: [
        Model(
            id: "embeddinggemma-300m-q8",
            fileName: "embeddinggemma-300m-q8_0.gguf",
            downloadURL: URL(string: "https://huggingface.co/ggml-org/embeddinggemma-300m/resolve/main/embeddinggemma-300m-q8_0.gguf")!,
            byteSize: 865_000_000,
            sha256: "PINNED-AT-RELEASE",
            license: "Gemma Terms of Use",
            purpose: "Semantic search embeddings"
        )
    ])
}
