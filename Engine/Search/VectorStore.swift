import Foundation
import GRDB

/// INT8-quantized 512-dimension embedding storage in sqlite-vec. The fixed-width int8
/// layout is deliberate (SPEC 6.1): 512 bytes per chunk keeps the 3000-file fixture
/// corpus in the tens of MB and KNN scans fast enough for the 35 ms budget.
public struct VectorStore: Sendable {
    public static let dimensions = 512

    public enum Modality: String, Sendable {
        case text
        case image
    }

    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    /// Signed int8 bytes as a blob — sqlite-vec's int8 vector format is exactly one
    /// byte per dimension in two's complement.
    public static func blob(for embedding: [Int8]) -> Data {
        Data(embedding.map { UInt8(bitPattern: $0) })
    }

    public func insert(chunkID: String, embedding: [Int8], modality: Modality = .text) throws {
        precondition(embedding.count == VectorStore.dimensions)
        let blob = Self.blob(for: embedding)
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO vectors (chunk_id, embedding_dim, modality, quantization, embedding)
                VALUES (\(chunkID), \(VectorStore.dimensions), \(modality.rawValue), 'int8', vec_int8(\(blob)))
                """)
        }
    }

    public func deleteEmbeddings(forChunkIDs chunkIDs: [String]) throws {
        guard !chunkIDs.isEmpty else {
            return
        }
        try database.write { db in
            for chunkID in chunkIDs {
                try db.execute(literal: "DELETE FROM vectors WHERE chunk_id = \(chunkID)")
            }
        }
    }

    public struct Neighbor: Sendable, Equatable {
        public var chunkID: String
        public var distance: Double
    }

    /// KNN over the int8 vectors. `k` is a vec0 constraint parameter, not a LIMIT.
    public func nearest(to embedding: [Int8], k: Int) throws -> [Neighbor] {
        let blob = Self.blob(for: embedding)
        return try database.queue.read { db in
            let rows = try SQLRequest<Row>(literal: """
                SELECT chunk_id, distance FROM vectors
                WHERE embedding MATCH vec_int8(\(blob)) AND k = \(k)
                ORDER BY distance
                """).fetchAll(db)
            return rows.map { row in
                Neighbor(chunkID: row["chunk_id"], distance: row["distance"])
            }
        }
    }

    public func count() throws -> Int {
        try database.queue.read { db in
            try SQLRequest<Int>(literal: "SELECT COUNT(*) FROM vectors").fetchOne(db) ?? 0
        }
    }
}
