import Foundation

extension IndexingCoordinator {
    /// Registers the extraction pipeline as the extractAndChunk handler, closing the
    /// watcher → identity → extraction → (embedding, Milestone 3) chain. One call at
    /// app start after the coordinator exists.
    @discardableResult
    public func installExtractionPipeline() -> ExtractionPipeline {
        let pipeline = ExtractionPipeline(database: database, identityStore: identityStore, jobQueue: queue)
        registerHandler(.extractAndChunk) { job in
            try await pipeline.handle(job: job)
        }
        return pipeline
    }
}
