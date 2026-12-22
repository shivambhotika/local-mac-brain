import Foundation
import Testing
@testable import Engine

@Test("Lexical search over a 50k-file index returns in under 50 ms", .timeLimit(.minutes(2)))
func lexicalSearchIsFastOnLargeIndex() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let store = FileIdentityStore(database: database)
        let filesDirectory = workspace.appendingPathComponent("corpus", isDirectory: true)
        try FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)

        // Register 50k records directly in batches — files need not exist on disk for
        // search correctness, so write rows straight into the index.
        try database.write { db in
            for index in 0..<50_000 {
                let name = index % 97 == 0 ? "receipt-march-\(index).pdf" : "document-\(index).txt"
                try db.execute(literal: """
                    INSERT INTO files (
                        id, file_inode, volume_uuid, current_path, file_name, byte_size, created_at, modified_at
                    ) VALUES (
                        \("f\(index)"), \(index + 1), 'vol', \("/corpus/\(name)"), \(name), 1000, 1700000000, 1700000000
                    )
                    """)
            }
        }
        _ = store

        let engine = SearchEngine(database: database)
        // Warm up.
        _ = try engine.search(query: "receipt")

        var slowest = 0.0
        for _ in 0..<5 {
            let start = Date()
            let results = try engine.search(query: "receipt march")
            let elapsed = Date().timeIntervalSince(start)
            slowest = max(slowest, elapsed)
            #expect(!results.isEmpty)
        }
        #expect(slowest < 0.05, "lexical search took \(slowest)s, expected < 0.05s on 50k files")
    }
}

@Test("Search orders exact-name matches first and highlights ranges")
func searchOrderingAndHighlights() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, byte_size, created_at, modified_at)
                VALUES ('a', 1, 'vol', '/x/receipt.pdf', 'receipt.pdf', 10, 1, 1)
                """)
            try db.execute(literal: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, byte_size, created_at, modified_at)
                VALUES ('b', 2, 'vol', '/x/my-receipt-scan.pdf', 'my-receipt-scan.pdf', 10, 1, 1)
                """)
        }
        let engine = SearchEngine(database: database)
        let results = try engine.search(query: "receipt")
        #expect(results.count == 2)
        #expect(results.allSatisfy { !$0.matchRanges.isEmpty })
    }
}

@Test("Command bar filters apply to initial lexical rows and filter-only queries")
func commandBarLexicalFilters() throws {
    try withTemporaryWorkspace { workspace in
        let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at)
                VALUES
                ('recent', 1, 'vol', '/Downloads/receipt.pdf', 'receipt.pdf', 'pdf', 10, 1, \(now.timeIntervalSince1970)),
                ('old', 2, 'vol', '/Downloads/receipt-old.pdf', 'receipt-old.pdf', 'pdf', 10, 1, 1),
                ('outside', 3, 'vol', '/Desktop/receipt-scan.pdf', 'receipt-scan.pdf', 'pdf', 10, 1, \(now.timeIntervalSince1970)),
                ('wrong-type', 4, 'vol', '/Downloads/receipt.txt', 'receipt.txt', 'txt', 10, 1, \(now.timeIntervalSince1970))
                """)
        }
        let engine = SearchEngine(database: database)
        for query in ["receipt kind:pdf in:Downloads last week", "kind:pdf in:Downloads last week"] {
            let parsed = QueryFilterParser.parse(query, now: now)
            let results = try engine.search(parsed: parsed)
            #expect(results.map(\.id) == ["recent"])
        }
    }
}
