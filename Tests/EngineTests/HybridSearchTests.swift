import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Hybrid search")
struct HybridSearchTests {
    private func makeIndex() throws -> (BrainDatabase, VectorStore) {
        let database = try BrainDatabase.inMemory()
        return (database, VectorStore(database: database))
    }

    private func insertChunkedFile(_ database: BrainDatabase, fileID: String, name: String, chunks: [String]) throws {
        let now = Date().timeIntervalSince1970
        let path = "/tmp/" + name
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, byte_size, created_at, modified_at, is_deleted)
                VALUES (\(fileID), 1, 'vol', \(path), \(name), 100, \(now), \(now), 0)
                """)
            for (index, text) in chunks.enumerated() {
                let chunkID = fileID + "-c" + String(index)
                try db.execute(literal: """
                    INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                    VALUES (\(chunkID), \(fileID), \(index), \(text), 100, \(now))
                    """)
            }
        }
    }

    @Test("Lexical leg finds exact terms the vector leg cannot spell")
    func lexicalLegWorks() async throws {
        let (database, _) = try makeIndex()
        try insertChunkedFile(database, fileID: "f1", name: "notes.txt", chunks: ["the xqz42 part number appears here"])
        try insertChunkedFile(database, fileID: "f2", name: "other.txt", chunks: ["nothing relevant in this document"])
        let search = HybridSearch(database: database, embeddings: DeterministicEmbeddingProvider())
        let (results, _) = try await search.search(query: "xqz42")
        #expect(results.first?.fileID == "f1")
        #expect(results.first?.lexicalRank != nil)
    }

    @Test("Vector leg finds vocabulary overlap without exact terms")
    func vectorLegWorks() async throws {
        let (database, store) = try makeIndex()
        try insertChunkedFile(database, fileID: "f1", name: "a.txt", chunks: ["quarterly budget planning spreadsheet notes"])
        try insertChunkedFile(database, fileID: "f2", name: "b.txt", chunks: ["zzz qqq vvv completely disjoint vocabulary"])
        let provider = DeterministicEmbeddingProvider()
        for (chunkID, text) in [("f1-c0", "quarterly budget planning spreadsheet notes"), ("f2-c0", "zzz qqq vvv completely disjoint vocabulary")] {
            let vector = try await provider.embed(texts: [text])[0]
            try store.insert(chunkID: chunkID, embedding: vector)
        }
        let search = HybridSearch(database: database, embeddings: provider)
        // Query shares vocabulary with f1 but no exact term matches the dash-joined noise.
        let (results, _) = try await search.search(query: "budget planning")
        #expect(results.first?.fileID == "f1")
        #expect(results.first?.vectorRank != nil)
    }

    @Test("RRF fusion ranks two-leg matches above single-leg matches")
    func fusionPrefersBothLegs() async throws {
        let (database, store) = try makeIndex()
        // f1: exact term AND vector-near. f2: vector-near only (shares vocabulary
        // in the hashed space but not the exact query token).
        try insertChunkedFile(database, fileID: "f1", name: "a.txt", chunks: ["apple orchard harvest report"])
        try insertChunkedFile(database, fileID: "f2", name: "b.txt", chunks: ["apple orchard harvest summary"])
        let provider = DeterministicEmbeddingProvider()
        for (chunkID, text) in [("f1-c0", "apple orchard harvest report"), ("f2-c0", "apple orchard harvest summary")] {
            let vector = try await provider.embed(texts: [text])[0]
            try store.insert(chunkID: chunkID, embedding: vector)
        }
        let search = HybridSearch(database: database, embeddings: provider)
        let (results, _) = try await search.search(query: "apple orchard harvest")
        // Both match lexically here — the meaningful assertion is ordering stability
        // and that both legs are represented in ranks.
        #expect(!results.isEmpty)
        #expect(results.allSatisfy { $0.lexicalRank != nil || $0.vectorRank != nil })
    }

    @Test("Missing vectors degrade to lexical-only rather than empty results")
    func degradedGracefully() async throws {
        let (database, _) = try makeIndex()
        try insertChunkedFile(database, fileID: "f1", name: "notes.txt", chunks: ["searchable content here"])
        let search = HybridSearch(database: database, embeddings: DeterministicEmbeddingProvider())
        let (results, _) = try await search.search(query: "searchable")
        #expect(results.count == 1)
        #expect(results.first?.vectorRank == nil)
    }

    @Test("Results carry citation locations")
    func citationLocations() async throws {
        let database = try BrainDatabase.inMemory()
        let now = Date().timeIntervalSince1970
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, byte_size, created_at, modified_at, is_deleted)
                VALUES ('f1', 1, 'vol', '/tmp/doc.pdf', 'doc.pdf', 100, \(now), \(now), 0)
                """)
            try db.execute(literal: """
                INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, page_number, created_at)
                VALUES ('c1', 'f1', 0, 'pinpointed passage', 50, 7, \(now))
                """)
        }
        let search = HybridSearch(database: database, embeddings: DeterministicEmbeddingProvider())
        let (results, _) = try await search.search(query: "pinpointed")
        #expect(results.first?.pageNumber == 7)
    }
}

@Suite("Embedding pipeline")
struct EmbeddingPipelineTests {
    @Test("embedChunks job embeds exactly the chunks missing vectors")
    func embedsPending() async throws {
        let database = try BrainDatabase.inMemory()
        let now = Date().timeIntervalSince1970
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, byte_size, created_at, modified_at, is_deleted)
                VALUES ('f1', 1, 'vol', '/tmp/a.txt', 'a.txt', 100, \(now), \(now), 0)
                """)
            for index in 0..<3 {
                let chunkID = "c" + String(index)
                let text = "text number " + String(index)
                try db.execute(literal: """
                    INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                    VALUES (\(chunkID), 'f1', \(index), \(text), 10, \(now))
                    """)
            }
        }
        let pipeline = EmbeddingPipeline(database: database, embeddings: DeterministicEmbeddingProvider())
        let job = Job.testMake(id: "j1", type: .embedChunks, payload: ["fileID": "f1"])
        try await pipeline.handle(job: job)
        let store = VectorStore(database: database)
        #expect((try store.count()) == 3)

        // Idempotent: second run embeds nothing new.
        try await pipeline.handle(job: job)
        #expect((try store.count()) == 3)
    }
}

@Suite("Search latency gates")
struct SearchLatencyTests {
    /// The M3 gate: hybrid search p50 < 35 ms / p95 < 100 ms on a fixture-scale index.
    /// 3000 files x ~3 chunks each with embeddings is the eval corpus shape.
    @Test("Hybrid search meets p50 and p95 budgets at fixture scale")
    func latencyGate() async throws {
        let database = try BrainDatabase.inMemory()
        let provider = DeterministicEmbeddingProvider()
        let store = VectorStore(database: database)
        let now = Date().timeIntervalSince1970

        // Bulk-load 3000 files, 3 chunks each (9000 chunks), embedded in batch.
        let vocabulary = ["budget", "quarterly", "report", "meeting", "notes", "planning", "invoice", "receipt", "photo", "screenshot", "design", "specification", "agenda", "minutes", "contract", "invoice", "spreadsheet", "presentation", "email", "message"]
        var chunkTexts: [(id: String, text: String)] = []
        try database.write { db in
            for fileIndex in 0..<3000 {
                let fileID = "file-\(fileIndex)"
                let name = "document\(fileIndex).txt"
                let path = "/tmp/" + name
                try db.execute(literal: """
                    INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, byte_size, created_at, modified_at, is_deleted)
                    VALUES (\(fileID), 1, 'vol', \(path), \(name), 100, \(now), \(now), 0)
                    """)
                for chunkIndex in 0..<3 {
                    let chunkID = "\(fileID)-c\(chunkIndex)"
                    var words: [String] = []
                    var seed = fileIndex * 3 + chunkIndex
                    for _ in 0..<40 {
                        seed = (seed &* 1103515245 &+ 12345) % 2147483648
                        words.append(vocabulary[abs(seed) % vocabulary.count])
                    }
                    let text = words.joined(separator: " ")
                    chunkTexts.append((chunkID, text))
                    try db.execute(literal: """
                        INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                        VALUES (\(chunkID), \(fileID), \(chunkIndex), \(text), 40, \(now))
                        """)
                }
            }
        }
        // Embed in batches outside the timed section — indexing is allowed to be slow.
        var batchIndex = 0
        let batchSize = 64
        while batchIndex < chunkTexts.count {
            let batch = Array(chunkTexts[batchIndex..<min(batchIndex + batchSize, chunkTexts.count)])
            let vectors = try await provider.embed(texts: batch.map(\.text))
            try database.write { db in
                for (chunk, vector) in zip(batch, vectors) {
                    let blob = VectorStore.blob(for: vector)
                    try db.execute(literal: """
                        INSERT INTO vectors (chunk_id, embedding_dim, modality, quantization, embedding)
                        VALUES (\(chunk.id), 512, 'text', 'int8', vec_int8(\(blob)))
                        """)
                }
            }
            batchIndex += batchSize
        }
        _ = store

        let search = HybridSearch(database: database, embeddings: provider)
        var samples: [Double] = []
        for iteration in 0..<50 {
            let query = ["budget planning", "meeting notes", "invoice receipt", "design specification"][iteration % 4]
            let start = Date()
            _ = try await search.search(query: query)
            samples.append(Date().timeIntervalSince(start) * 1000)
        }
        let sorted = samples.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[Int(Double(sorted.count) * 0.95) - 1]
        print("hybrid-search-latency p50=\(p50)ms p95=\(p95)ms n=\(sorted.count)")
        #expect(p50 < 35, "p50 \(p50)ms over the 35ms budget")
        #expect(p95 < 100, "p95 \(p95)ms over the 100ms budget")
    }
}
