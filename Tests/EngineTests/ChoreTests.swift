import Foundation
import Testing
import PDFKit
@testable import Engine

@Suite("Chore planning")
struct ChorePlannerTests {
    private func fixtureFiles(_ root: URL, names: [String]) throws -> [URL] {
        try names.map { name in
            let url = root.appendingPathComponent(name)
            try Data("content of \(name)".utf8).write(to: url)
            return url
        }
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-chore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("zip request maps to a zip plan")
    func zipParsing() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try fixtureFiles(root, names: ["a.txt", "b.txt"])
        let planner = RuleBasedChorePlanner()
        let planned = try await planner.plan(request: "zip these into an archive", candidateFiles: files)
        let plan = try #require(planned)
        guard case .zip(let planFiles, let output) = plan else {
            Issue.record("expected zip plan, got \(plan)")
            return
        }
        #expect(planFiles == files)
        #expect(output.pathExtension == "zip")
    }

    @Test("merge pdfs request only includes pdfs")
    func mergeParsing() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try fixtureFiles(root, names: ["one.pdf", "two.pdf", "notes.txt"])
        let planner = RuleBasedChorePlanner()
        let planned = try await planner.plan(request: "merge these pdfs", candidateFiles: files)
        let plan = try #require(planned)
        guard case .mergePDFs(let pdfs, _) = plan else {
            Issue.record("expected merge plan")
            return
        }
        #expect(pdfs.count == 2)
        #expect(pdfs.allSatisfy { $0.pathExtension == "pdf" })
    }

    @Test("ambiguous requests return nil rather than guessing")
    func ambiguousIsNil() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try fixtureFiles(root, names: ["a.txt"])
        let planner = RuleBasedChorePlanner()
        #expect(try await planner.plan(request: "do something with these", candidateFiles: files) == nil)
        #expect(try await planner.plan(request: "", candidateFiles: files) == nil)
        #expect(try await planner.plan(request: "organize my life", candidateFiles: files) == nil)
    }

    @Test("rename pattern application")
    func renamePatterns() {
        let findReplace = RenamePattern(kind: .findReplace(find: "draft", replace: "final"))
        #expect(findReplace.apply(to: "draft-report.txt") == "final-report.txt")
        #expect(findReplace.apply(to: "report.txt") == nil)
        let prefix = RenamePattern(kind: .addPrefix("2024-"))
        #expect(prefix.apply(to: "notes.txt") == "2024-notes.txt")
        let suffix = RenamePattern(kind: .addSuffix("-backup"))
        #expect(suffix.apply(to: "photo.png") == "photo-backup.png")
        #expect(suffix.apply(to: "noext") == "noext-backup")
    }
}

@Suite("Chore execution")
struct ChoreExecutionTests {
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-chorex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeLedger() throws -> (ActionLedger, URL) {
        let dbRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-ledger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dbRoot, withIntermediateDirectories: true)
        let database = try BrainDatabase(path: dbRoot.appendingPathComponent("dowse.sqlite").path)
        return (ActionLedger(database: database, snapshotRoot: dbRoot.appendingPathComponent("snapshots", isDirectory: true)), dbRoot)
    }

    @Test("move executes through the ledger and undoes")
    func moveAndUndo() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (ledger, dbRoot) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: dbRoot) }
        let source = root.appendingPathComponent("moveme.txt")
        try Data("important".utf8).write(to: source)
        let destination = root.appendingPathComponent("TargetFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let executor = ChoreExecutor(ledger: ledger)
        let plan = ChorePlan.move(files: [source], destination: destination)
        let batchID = try executor.execute(plan, intentDescription: "test move")
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("moveme.txt").path))

        let report = try ledger.undo(batchID: batchID)
        #expect(report.undone == 1)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test("mergePDFs creates a merged document and undo removes it")
    func mergePDFsUndoable() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (ledger, dbRoot) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: dbRoot) }
        // Two one-page PDFs.
        var inputs: [URL] = []
        for name in ["p1.pdf", "p2.pdf"] {
            let document = PDFDocument()
            document.insert(PDFPage(), at: 0)
            let url = root.appendingPathComponent(name)
            document.write(to: url)
            inputs.append(url)
        }
        let output = root.appendingPathComponent("Merged.pdf")
        let executor = ChoreExecutor(ledger: ledger)
        let plan = ChorePlan.mergePDFs(files: inputs, output: output)
        let batchID = try executor.execute(plan, intentDescription: "test merge")

        let merged = PDFDocument(url: output)
        #expect(merged?.pageCount == 2)
        // Sources untouched — merge is non-destructive.
        #expect(inputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        let report = try ledger.undo(batchID: batchID)
        #expect(report.undone == 1)
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test("undo of an edited creation is a conflict, never silent destruction")
    func editedCreationConflicts() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (ledger, dbRoot) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: dbRoot) }
        let input = root.appendingPathComponent("doc.pdf")
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        document.write(to: input)
        let output = root.appendingPathComponent("Merged.pdf")
        let executor = ChoreExecutor(ledger: ledger)
        let batchID = try executor.execute(.mergePDFs(files: [input], output: output), intentDescription: "test")

        // User edits the merged output — appends a page's worth of bytes.
        try Data("user edits".utf8).write(to: output)
        let plan = try ledger.planUndo(batchID: batchID)
        #expect(plan.entries.contains { entry in
            if case .conflict(.editedSince) = entry.status { return true }
            return false
        })
        // File must still be there — nothing destructive happened.
        #expect(FileManager.default.fileExists(atPath: output.path))
    }

    @Test("zip produces a real archive through ditto")
    func zipExecution() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (ledger, dbRoot) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: dbRoot) }
        var inputs: [URL] = []
        for name in ["x.txt", "y.txt"] {
            let url = root.appendingPathComponent(name)
            try Data("zippable content here".utf8).write(to: url)
            inputs.append(url)
        }
        let output = root.appendingPathComponent("Archive.zip")
        let executor = ChoreExecutor(ledger: ledger)
        _ = try executor.execute(.zip(files: inputs, output: output), intentDescription: "test zip")
        #expect(FileManager.default.fileExists(atPath: output.path))
        let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int64) ?? 0
        #expect(size > 100)
    }

    @Test("validation rejects missing files and impossible plans")
    func validation() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (ledger, dbRoot) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: dbRoot) }
        let executor = ChoreExecutor(ledger: ledger)
        let ghost = root.appendingPathComponent("ghost.txt")
        #expect(throws: ChoreExecutor.ValidationError.self) {
            try executor.validate(.move(files: [ghost], destination: root))
        }
        let real = root.appendingPathComponent("real.txt")
        try Data("x".utf8).write(to: real)
        #expect(throws: ChoreExecutor.ValidationError.self) {
            try executor.validate(.mergePDFs(files: [real], output: root.appendingPathComponent("out.pdf")))
        }
    }

    @Test("preview describes files, output location and size without writing")
    func previewReadsOnly() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (ledger, dbRoot) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: dbRoot) }
        let file = root.appendingPathComponent("shot.png")
        try Data("fakepng".utf8).write(to: file)
        let executor = ChoreExecutor(ledger: ledger)
        let preview = try executor.preview(.zip(files: [file], output: root.appendingPathComponent("out.zip")))
        #expect(preview.fileCount == 1)
        #expect(preview.outputLocation.hasSuffix("out.zip"))
        // Nothing written.
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("out.zip").path))
    }
}
