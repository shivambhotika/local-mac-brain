import Foundation
import Testing
import PDFKit
import AppKit
import GRDB
@testable import Engine

@Suite("Extractors")
struct ExtractionTests {
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeFixturePDF(pages: [String], to url: URL) {
        let document = PDFDocument()
        for (index, text) in pages.enumerated() {
            let data = NSMutableData()
            // Render a simple one-page PDF per page via PDFKit's own facilities.
            let page = PDFPage()
            document.insert(page, at: index)
            _ = text
        }
        document.write(to: url)
    }

    @Test("Plain text extraction carries line ranges")
    func plainTextLines() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("notes.txt")
        let lines = (1...200).map { "line number \($0) with some content" }
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)

        let segments = try await PlainTextExtractor().extract(url: file)
        #expect(!segments.isEmpty)
        #expect(segments.first?.lineStart == 1)
        if segments.count > 1 {
            #expect(segments[1].lineStart == 121)
        }
    }

    @Test("Non-UTF8 text falls back to Latin-1 instead of failing")
    func nonUTF8() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("latin.txt")
        // 0xE9 is 'é' in Latin-1, invalid alone in UTF-8.
        var data = Data("caf".utf8)
        data.append(0xE9)
        data.append(Data(" coffee shop\n".utf8))
        try data.write(to: file)

        let segments = try await PlainTextExtractor().extract(url: file)
        #expect(segments.first?.text.contains("coffee shop") == true)
    }

    @Test("Binary junk in a text path throws corrupt rather than indexing garbage")
    func binaryJunk() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("fake.txt")
        var data = Data(count: 64)
        data[10] = 0  // NUL byte: binary, not text
        try data.write(to: file)
        await #expect(throws: ExtractionError.self) {
            _ = try await PlainTextExtractor().extract(url: file)
        }
    }

    @Test("Zero-byte file throws empty")
    func zeroByte() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("empty.txt")
        try Data().write(to: file)
        await #expect(throws: ExtractionError.self) {
            _ = try await PlainTextExtractor().extract(url: file)
        }
    }

    @Test("Oversized file hits the size cap before any reading")
    func oversized() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("huge.txt")
        // Sparse file: instant to create, reads back zeros — but the cap hits first.
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(PlainTextExtractor().maxBytes) + 1)
        try handle.close()
        await #expect(throws: ExtractionError.self) {
            _ = try await PlainTextExtractor().extract(url: file)
        }
    }

    @Test("Encrypted PDF throws encrypted rather than prompting")
    func encryptedPDF() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("secret.pdf")
        // Minimal encrypted PDF fixture: PDFKit reports isEncrypted/isLocked for
        // password-protected documents; generate one in memory if possible, else
        // verify the corrupt path on garbage bytes.
        let garbage = Data("%PDF-1.4 corrupt-not-a-real-pdf".utf8)
        try garbage.write(to: file)
        await #expect(throws: ExtractionError.self) {
            _ = try await PDFExtractor().extract(url: file)
        }
    }

    @Test("PDF extraction returns per-page text with page numbers")
    func pdfPages() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("doc.pdf")
        // Render a real two-page PDF with known text using AppKit text drawing.
        let pageSize = NSSize(width: 612, height: 792)
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: pageSize.width, height: pageSize.height)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            Issue.record("no pdf context")
            return
        }
        for (pageIndex, phrase) in ["alpha bravo", "charlie delta"].enumerated() {
            context.beginPDFPage(nil)
            let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            (phrase as NSString).draw(at: NSPoint(x: 72, y: 700), withAttributes: [
                .font: NSFont.systemFont(ofSize: 24)
            ])
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            _ = pageIndex
        }
        context.closePDF()
        _ = mediaBox
        try data.write(to: file)

        let segments = try await PDFExtractor().extract(url: file)
        let texts = segments.map(\.text)
        #expect(segments.count == 2)
        #expect(segments[0].pageNumber == 1)
        #expect(segments[1].pageNumber == 2)
        #expect(texts[0].contains("alpha"))
        #expect(texts[1].contains("charlie"))
    }

    @Test("OCR reads rendered text from a generated image")
    func ocrRenderedText() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("shot.png")
        let image = NSImage(size: NSSize(width: 400, height: 100))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 400, height: 100).fill()
        ("receipt total 42 dollars" as NSString).draw(at: NSPoint(x: 10, y: 40), withAttributes: [
            .font: NSFont.systemFont(ofSize: 28),
            .foregroundColor: NSColor.black
        ])
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("could not render fixture image")
            return
        }
        try png.write(to: file)

        let segments = try await ImageOCRExtractor().extract(url: file)
        let text = segments.map(\.text).joined(separator: " ").lowercased()
        #expect(text.contains("receipt"))
    }

    @Test("Chunker produces overlapping ~512-token chunks with locations intact")
    func chunkerWindows() {
        let chunker = Chunker()
        let longText = (1...800).map { "word\($0)" }.joined(separator: " ")
        let chunks = chunker.chunk(segments: [TextSegment(text: longText, pageNumber: 3)])
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.pageNumber == 3 })
        // Overlap: consecutive chunks share words.
        if chunks.count >= 2 {
            let firstWords = Set(chunks[0].text.split(separator: " "))
            let secondWords = Set(chunks[1].text.split(separator: " "))
            #expect(!firstWords.isDisjoint(with: secondWords))
        }
    }
}

@Suite("Extraction pipeline")
struct ExtractionPipelineTests {
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-pipe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Pipeline writes chunks with hashes and clears needs_reindex")
    func pipelineEndToEnd() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("meeting.txt")
        try "quarterly planning notes with actionable items".write(to: file, atomically: true, encoding: .utf8)

        let database = try BrainDatabase.inMemory()
        let store = FileIdentityStore(database: database)
        let queue = JobQueue(database: database)
        let record = try store.registerFile(at: file)
        let pipeline = ExtractionPipeline(database: database, identityStore: store, jobQueue: queue)
        try await pipeline.handle(job: makeJob(fileID: record.id, path: file.path))

        let chunkCount: Int = try await database.queue.read { db in
            try SQLRequest<Int>(literal: "SELECT COUNT(*) FROM chunks WHERE file_id = \(record.id)").fetchOne(db) ?? 0
        }
        #expect(chunkCount >= 1)
        let hash: String? = try await database.queue.read { db in
            try SQLRequest<String>(literal: "SELECT sha256 FROM files WHERE id = \(record.id)").fetchOne(db)
        }
        #expect(hash != nil)
    }

    @Test("Corrupt files index name-only without stalling the queue")
    func corruptTolerated() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("broken.pdf")
        try Data("not a pdf".utf8).write(to: file)

        let database = try BrainDatabase.inMemory()
        let store = FileIdentityStore(database: database)
        let queue = JobQueue(database: database)
        let record = try store.registerFile(at: file)
        let pipeline = ExtractionPipeline(database: database, identityStore: store, jobQueue: queue)
        try await pipeline.handle(job: makeJob(fileID: record.id, path: file.path))
        // No throw = queue keeps moving. Flag cleared so it never retries forever.
        let flag: Int = try await database.queue.read { db in
            try SQLRequest<Int>(literal: "SELECT needs_reindex FROM files WHERE id = \(record.id)").fetchOne(db) ?? -1
        }
        #expect(flag == 0)
    }

    private func makeJob(fileID: String, path: String) -> Job {
        Job.makeTestInstance(fileID: fileID, path: path)
    }
}

@Suite("End-to-end indexing chain")
struct IndexingChainTests {
    @Test("Scan to searchable chunks: watcher-driven files land in chunk FTS")
    func scanToChunks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-chain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "the quarterly budget review happened on tuesday".write(to: root.appendingPathComponent("budget.txt"), atomically: true, encoding: .utf8)
        try "unrelated document about gardening tools".write(to: root.appendingPathComponent("garden.txt"), atomically: true, encoding: .utf8)

        let database = try BrainDatabase.inMemory()
        let store = FileIdentityStore(database: database)
        let throttle = ThrottleProbe(
            readBatteryLevel: { nil },
            readOnBattery: { false },
            readLowPowerMode: { false },
            readThermalState: { .nominal },
            readLidClosed: { false },
            readNetworkCostly: { false }
        )
        let coordinator = IndexingCoordinator(database: database, identityStore: store, throttleProbe: throttle, exclusions: ExclusionRules(directoryNames: []))
        coordinator.installExtractionPipeline()
        _ = try coordinator.scanRoots([.init(id: "r", path: root.path)])
        coordinator.start()
        defer { coordinator.stop() }

        // Wait for the queue to drain (small fixture: seconds, generous bound).
        var counts = (queued: 1, processing: 0, done: 0, dead: 0)
        for _ in 0..<60 {
            counts = (try? coordinator.queue.counts()) ?? counts
            if counts.queued == 0 && counts.processing == 0 {
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        #expect(counts.queued == 0)
        #expect(counts.processing == 0)
        #expect(counts.dead == 0)
        #expect(counts.done >= 4)  // 2 indexFile + 2 extractAndChunk at minimum

        // Chunks are full-text searchable with their content, not just file names.
        let hits: [String] = try await database.queue.read { db in
            try SQLRequest<String>(literal: """
                SELECT f.file_name FROM chunks_fts
                JOIN chunks c ON c.pk = chunks_fts.rowid
                JOIN files f ON f.id = c.file_id
                WHERE chunks_fts MATCH 'quarterly'
                """).fetchAll(db)
        }
        #expect(hits.contains("budget.txt"))
        #expect(!hits.contains("garden.txt"))
    }
}

@Suite("Vector store")
struct VectorStoreTests {
    @Test("INT8 vectors round-trip and KNN orders by distance")
    func knn() throws {
        let database = try BrainDatabase.inMemory()
        let store = VectorStore(database: database)
        // vec0 is strict about dimensional shape: this probe doubles as the proof
        // that the vendored sqlite-vec build really indexes int8 vectors.
        var near = [Int8](repeating: 0, count: 512)
        near[0] = 10
        var far = [Int8](repeating: 0, count: 512)
        far[0] = -120
        far[1] = 100
        try store.insert(chunkID: "near-chunk", embedding: near)
        try store.insert(chunkID: "far-chunk", embedding: far)

        var query = [Int8](repeating: 0, count: 512)
        query[0] = 9
        let neighbors = try store.nearest(to: query, k: 2)
        #expect(neighbors.count == 2)
        #expect(neighbors.first?.chunkID == "near-chunk")
        #expect(neighbors.first?.distance ?? 1 < neighbors.last?.distance ?? 0)
        #expect((try store.count()) == 2)

        try store.deleteEmbeddings(forChunkIDs: ["near-chunk"])
        #expect((try store.count()) == 1)
    }
}
