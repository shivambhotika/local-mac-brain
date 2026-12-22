import Foundation
import GRDB

/// Turns embedChunks jobs into stored vectors. Batches per file (embedding models price
/// per call, not per token, in wall time) and skips chunks already embedded — jobs are
/// unique-enqueued so repeats are the norm, not the exception.
public final class EmbeddingPipeline: @unchecked Sendable {
    private let database: BrainDatabase
    private let embeddings: any EmbeddingProvider
    private let store: VectorStore
    /// Model context windows differ but batching is a throughput concern first;
    /// 32 chunks per call keeps memory bounded even with 512-token chunks.
    public var batchSize = 32

    public init(database: BrainDatabase, embeddings: any EmbeddingProvider) {
        self.database = database
        self.embeddings = embeddings
        self.store = VectorStore(database: database)
    }

    /// Job payload: fileID. Chunks without vectors get embedded; a partial failure
    /// still leaves prior batches stored, and the retry picks up the remainder because
    /// the skip check is per-chunk.
    public func handle(job: Job) async throws {
        guard let fileID = job.payload["fileID"] else {
            throw ExtractionError.corrupt("embed job missing fileID")
        }
        let pending: [(id: String, text: String)] = try await database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT c.id, c.text_content FROM chunks c
                LEFT JOIN vectors v ON v.chunk_id = c.id
                WHERE c.file_id = ? AND v.chunk_id IS NULL
                ORDER BY c.chunk_index
                """, arguments: [fileID])
            return rows.map { ($0["id"] as String, $0["text_content"] as String) }
        }
        var index = 0
        while index < pending.count {
            let batch = Array(pending[index..<min(index + batchSize, pending.count)])
            let vectors = try await embeddings.embed(texts: batch.map(\.text))
            guard vectors.count == batch.count else {
                throw ExtractionError.corrupt("embedding provider returned \(vectors.count) vectors for \(batch.count) texts")
            }
            for (chunk, vector) in zip(batch, vectors) {
                guard vector.count == VectorStore.dimensions else {
                    throw ExtractionError.corrupt("embedding dimension \(vector.count), expected \(VectorStore.dimensions)")
                }
                try store.insert(chunkID: chunk.id, embedding: vector)
            }
            index += batch.count
            // Keep startup indexing cooperative with the UI and memory budgets.
            await Task.yield()
        }
    }
}
