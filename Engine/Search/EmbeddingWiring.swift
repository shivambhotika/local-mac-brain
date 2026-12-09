import Foundation

extension IndexingCoordinator {
    /// Registers the embedding handler so extraction's chained jobs resolve. The
    /// provider injects at app start: XPC inference in production, deterministic in
    /// tests and evals.
    @discardableResult
    public func installEmbeddingPipeline(embeddings: any EmbeddingProvider) -> EmbeddingPipeline {
        let pipeline = EmbeddingPipeline(database: database, embeddings: embeddings)
        registerHandler(.embedChunks) { job in
            try await pipeline.handle(job: job)
        }
        return pipeline
    }
}
