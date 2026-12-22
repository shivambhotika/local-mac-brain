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
}
