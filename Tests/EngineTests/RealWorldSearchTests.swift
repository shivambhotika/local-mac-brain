import Foundation
import Testing
@testable import Engine

/// Automated regression suite mirroring every real-world messy Mac failure mode:
/// - Deep nested folders (depth 3+)
/// - Underscore & CamelCase filenames (`ShivamBhotika_Aadhar.pdf`, `ShivamBhotika_DriversLicense.pdf`)
/// - Spelling variants (`aadhaar` <-> `aadhar`, `cheque` <-> `check`, `license` <-> `licence`)
/// - Real personal PDFs in `~/Documents` beating `.test.ts`, `.xml`, and repo mockups
/// - Honest Ask abstention when a rare term (`aadhar`) is absent
@Suite("Real-world messy Mac search regression")
struct RealWorldSearchTests {

    @Test("UnifiedSearch tokenizer splits CamelCase, underscores, hyphens, and extensions")
    func tokenizerSplitsMessyNames() {
        let tokens = UnifiedSearch.tokenize("ShivamBhotika_DriversLicense-2026.pdf")
        #expect(tokens.contains("shivam"))
        #expect(tokens.contains("bhotika"))
        #expect(tokens.contains("drivers"))
        #expect(tokens.contains("license"))
        #expect(tokens.contains("2026"))
        #expect(tokens.contains("pdf"))
    }

    @Test("Real personal PDFs beat dev repos, test files, and UI mockups on everyday queries")
    func realDocsBeatDevNoise() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-realworld-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let db = try BrainDatabase(path: workspace.appendingPathComponent("dowse.sqlite").path)
        let idStore = FileIdentityStore(database: db)

        // Realistic nested folder tree mirroring a messy Mac.
        let files: [(relPath: String, content: String?)] = [
            ("Documents/Essentials/Shivam Bhotika/ShivamBhotika_Aadhar.pdf", nil),
            ("Documents/Essentials/Shivam Bhotika/ShivamBhotika_DriversLicense.pdf", nil),
            ("Documents/Essentials/Shivam Bhotika/ShivamBhotika_HDFC_CancelledCheque.jpeg", nil),
            ("Documents/1Password Emergency Kit A3-7W5W8J-wispr.pdf", nil),
            ("Documents/GSTR3B_19AEHPB7641D1ZP_032026.pdf", nil),
            ("Documents/ShivamBhotika_Resume_January2026.pdf", nil),
            // Competing dev noise & repo fixtures
            ("Desktop/local-mac-brain/Docs/design/03-main-window-cleanup.png", "passport cleanup"),
            ("Desktop/local-mac-brain/sahayak-android/third_party/stream-resume.test.ts", "resume streaming"),
            ("Desktop/antigravity projects/india-policy-diff/gst-tax.xml", "gst tax policy"),
            ("Desktop/antigravity projects/india-policy-diff/apps/web/dist/llms-full.txt", "card metadata")
        ]

        for entry in files {
            let url = workspace.appendingPathComponent(entry.relPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeTestFile(url, contents: entry.content ?? "fixture")
            let record = try idStore.registerFile(at: url)
            if let text = entry.content {
                let now = Date().timeIntervalSince1970
                try db.write { db in
                    try db.execute(sql: """
                        INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                        VALUES (?, ?, 0, ?, 4, ?)
                        """, arguments: [UUID().uuidString, record.id, text, now])
                }
            }
        }

        let unified = UnifiedSearch(database: db)

        // 1. Aadhaar spelling variant + underscore filename + depth 3
        let aadhaarHits = try await unified.search(query: "aadhaar").hits
        #expect(aadhaarHits.first?.fileName == "ShivamBhotika_Aadhar.pdf")

        // 2. Resume PDF beats stream-resume.test.ts
        let resumeHits = try await unified.search(query: "resume").hits
        #expect(resumeHits.first?.fileName == "ShivamBhotika_Resume_January2026.pdf")

        // 3. GST return PDF beats gst-tax.xml repo file
        let gstHits = try await unified.search(query: "gst").hits
        #expect(gstHits.first?.fileName == "GSTR3B_19AEHPB7641D1ZP_032026.pdf")

        // 4. 1Password PDF at #1
        let onePassHits = try await unified.search(query: "1password").hits
        #expect(onePassHits.first?.fileName == "1Password Emergency Kit A3-7W5W8J-wispr.pdf")

        // 5. Cancelled cheque spelling variant
        let chequeHits = try await unified.search(query: "cancelled cheque").hits
        #expect(chequeHits.first?.fileName == "ShivamBhotika_HDFC_CancelledCheque.jpeg")

        // 6. Drivers license CamelCase match
        let licenseHits = try await unified.search(query: "drivers license").hits
        #expect(licenseHits.first?.fileName == "ShivamBhotika_DriversLicense.pdf")

        // 7. Generic noun suffix ("aadhar card") still finds ShivamBhotika_Aadhar.pdf and drops "card"-only noise
        let aadharCardHits = try await unified.search(query: "aadhar card").hits
        #expect(aadharCardHits.first?.fileName == "ShivamBhotika_Aadhar.pdf")
        #expect(!aadharCardHits.contains { $0.fileName == "llms-full.txt" })
    }

    @Test("AskEngine abstains honestly when one of two query terms is missing")
    func askAbstainsOnPartialKeywordMatch() async throws {
        let noiseChunk = RetrievedChunk(
            chunkID: "c1",
            fileID: "f1",
            fileName: "metadata.py",
            path: "/repo/metadata.py",
            text: "use_model_card_metadata('source_doi', 'doi')"
        )
        let engine = AskEngine(answerer: ExtractiveAnswerGenerator())
        let response = try await engine.ask(question: "aadhar card") { _ in [noiseChunk] }
        guard case .abstained = response.outcome else {
            Issue.record("Expected honest abstention for 'aadhar card', got \(response.outcome)")
            return
        }
    }

    @Test("Phase A+C: concept graph, entity backfill, and query rewriter solve intent queries")
    func semanticConceptsAndQueryRewriter() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-semantic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let db = try BrainDatabase(path: workspace.appendingPathComponent("dowse.sqlite").path)
        let idStore = FileIdentityStore(database: db)

        let files = [
            "Documents/Essentials/Shivam Bhotika/ShivamBhotika_Aadhar.pdf",
            "Documents/Essentials/Shivam Bhotika/ShivamBhotika_DriversLicense.pdf",
            "Documents/Essentials/Shivam Bhotika/ShivamBhotika_HDFC_CancelledCheque.jpeg",
            "Documents/GSTR3B_19AEHPB7641D1ZP_032026.pdf",
            "Documents/1Password Emergency Kit A3-7W5W8J-wispr.pdf"
        ]
        for rel in files {
            let url = workspace.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeTestFile(url, contents: "fixture")
            _ = try idStore.registerFile(at: url)
        }

        let unified = UnifiedSearch(database: db)
        let backfilled = unified.entityIndexer.backfillMissing(limit: 100)
        #expect(backfilled == files.count)

        // Query rewriter extracts month & category intent from natural language.
        let rw = QueryRewriter.rewrite("that march 2026 gst return pdf")
        #expect(rw.kindFilter == "pdf")
        #expect(rw.monthFilter == "2026-03")
        #expect(rw.categoryHint == DocumentCategory.taxReturn.rawValue)

        // Concept query "my bank proof" finds HDFC cancelled cheque (neither word is in filename!).
        let bankHits = try await unified.search(query: "my bank proof").hits
        #expect(bankHits.first?.fileName == "ShivamBhotika_HDFC_CancelledCheque.jpeg")

        // Concept query "my kyc docs" surfaces ID proofs.
        let kycHits = try await unified.search(query: "my kyc docs").hits
        #expect(kycHits.contains { $0.fileName == "ShivamBhotika_Aadhar.pdf" })
        #expect(kycHits.contains { $0.fileName == "ShivamBhotika_DriversLicense.pdf" })

        // Concept query "tax filing" finds GSTR3B.
        let taxHits = try await unified.search(query: "tax filing").hits
        #expect(taxHits.first?.fileName == "GSTR3B_19AEHPB7641D1ZP_032026.pdf")

        // Concept query "password recovery" finds 1Password Emergency Kit.
        let pwHits = try await unified.search(query: "password recovery").hits
        #expect(pwHits.first?.fileName == "1Password Emergency Kit A3-7W5W8J-wispr.pdf")
    }

    @Test("Phase B+C: cosine similarity gate & personal memory boost work deterministically")
    func vectorGateAndPersonalMemory() async throws {
        // Cosine gate: identical = 1.0, orthogonal = 0.0
        #expect(SemanticVectorEngine.cosineSimilarity([10, 0, 10], [10, 0, 10]) > 0.99)
        #expect(abs(SemanticVectorEngine.cosineSimilarity([10, 0, 0], [0, 10, 0])) < 0.001)

        // Personal memory boosts opened file for matching query tokens
        let db = try BrainDatabase.inMemory()
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-mem-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let idStore = FileIdentityStore(database: db)
        let f1 = workspace.appendingPathComponent("Documents/Resume_A.pdf")
        let f2 = workspace.appendingPathComponent("Documents/Resume_B.pdf")
        try FileManager.default.createDirectory(at: f1.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeTestFile(f1, contents: "a")
        try writeTestFile(f2, contents: "b")
        let r1 = try idStore.registerFile(at: f1)
        let r2 = try idStore.registerFile(at: f2)

        let memory = PersonalMemoryStore(database: db)
        memory.record(query: "resume", fileID: r2.id, action: .open)
        let boosts = memory.boosts(for: ["resume"], candidateIDs: [r1.id, r2.id])
        #expect((boosts[r2.id] ?? 0) > (boosts[r1.id] ?? 0))
    }
}
