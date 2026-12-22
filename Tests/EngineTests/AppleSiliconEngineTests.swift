import Foundation
import AppKit
import ImageIO
import Testing
@testable import Engine

@Test("AppleNaturalLanguageEmbeddingProvider produces normalized 512-dim Int8 vectors")
func appleNLEmbeddingShapeAndNormalization() async throws {
    let provider = AppleNaturalLanguageEmbeddingProvider()
    let vectors = try await provider.embed(texts: [
        "quarterly revenue forecast spreadsheet",
        "quarterly earnings report financial summary",
        "chocolate chip cookie baking instructions"
    ])
    #expect(vectors.count == 3)
    for vec in vectors {
        #expect(vec.count == 512)
        let energy = vec.reduce(0.0) { $0 + Double($1) * Double($1) }
        #expect(energy > 0)
    }
}

@Test("quantizeTo512Int8 folds oversized vectors cleanly and handles zeros")
func quantizeTo512Int8Behavior() {
    let zeros = [Double](repeating: 0, count: 1024)
    #expect(AppleNaturalLanguageEmbeddingProvider.quantizeTo512Int8(zeros).allSatisfy { $0 == 0 })

    let big = (0..<1024).map { Double($0 % 7 + 1) }
    let q = AppleNaturalLanguageEmbeddingProvider.quantizeTo512Int8(big)
    #expect(q.count == 512)
    #expect(q.contains { $0 != 0 })
}

@Test("ExtractiveAnswerGenerator produces verified citations through AskEngine")
func extractiveAnswerProducesVerifiedCitations() async throws {
    let chunk = RetrievedChunk(
        chunkID: "c1",
        fileID: "f1",
        fileName: "TaxGuide.pdf",
        path: "/tmp/TaxGuide.pdf",
        text: "The filing deadline for annual returns is July 31 each year. Late filings may incur a penalty fee.",
        pageNumber: 4
    )
    let engine = AskEngine(answerer: ExtractiveAnswerGenerator())
    let response = try await engine.ask(question: "When is the filing deadline?") { _ in [chunk] }
    guard case .answered(let answer) = response.outcome else {
        Issue.record("Expected answered outcome, got \(response.outcome)")
        return
    }
    #expect(!answer.sentences.isEmpty)
    #expect(answer.sentences.allSatisfy { !$0.citations.isEmpty })
    #expect(answer.sources.first?.fileName == "TaxGuide.pdf")
    #expect(answer.sources.first?.pageNumber == 4)
}

@Test("ChoreExecutor encodes real HEIC images via ImageIO")
func choreExecutorWritesRealHEIC() throws {
    try withTemporaryWorkspace { workspace in
        let input = workspace.appendingPathComponent("sample.png")
        let output = workspace.appendingPathComponent("sample.heic")

        let size = NSSize(width: 64, height: 64)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("Failed to generate fixture PNG")
            return
        }
        try png.write(to: input)

        try ChoreExecutor.convertImage(at: input, to: .heic, output: output)
        #expect(FileManager.default.fileExists(atPath: output.path))
        let src = CGImageSourceCreateWithURL(output as CFURL, nil)
        #expect(src != nil)
        let uti = src.flatMap { CGImageSourceGetType($0) as String? }
        #expect(uti == "public.heic")
    }
}

@Test("FolderBookmarkStore persists, resolves, and removes watched folders")
func folderBookmarkStoreLifecycle() throws {
    try withTemporaryWorkspace { workspace in
        let db = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
        let store = FolderBookmarkStore(database: db)
        let folder = workspace.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let added = try store.addFolder(url: folder)
        #expect(store.loadFolders().count == 1)
        let resolved = store.resolveWatchRoots()
        #expect(resolved.count == 1)
        #expect(resolved[0].isAccessible == true)

        try store.removeFolder(id: added.id)
        #expect(store.loadFolders().isEmpty)
    }
}
