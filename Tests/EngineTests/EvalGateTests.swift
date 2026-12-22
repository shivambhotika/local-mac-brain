import Foundation
import Testing
@testable import Engine
@testable import Evals

@Suite("Eval harness")
struct EvalHarnessTests {
    @Test("Corpus generation is deterministic and self-consistent")
    func corpusDeterminism() throws {
        let root1 = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-eval-a-\(UUID().uuidString)", isDirectory: true)
        let root2 = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-eval-b-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root1)
            try? FileManager.default.removeItem(at: root2)
        }
        let generator = CorpusGenerator()
        let composition = CorpusGenerator.Composition(notes: 10, codeFiles: 2, spreadsheets: 2, pdfs: 2, screenshots: 1, audioFiles: 1, duplicateCopies: 2, nearCopies: 1)
        let manifest1 = try generator.generate(into: root1, composition: composition)
        let manifest2 = try generator.generate(into: root2, composition: composition)
        #expect(manifest1.fileCount == manifest2.fileCount)
        #expect(manifest1.groundTruth.docs.map(\.fileName) == manifest2.groundTruth.docs.map(\.fileName))
        // Every documented phrase is unique to its document — the query-correctness premise.
        var phraseOwners: [String: String] = [:]
        var collisions = 0
        for doc in manifest1.groundTruth.docs {
            for phrase in doc.phrases {
                if let existing = phraseOwners[phrase.text], existing != doc.fileName {
                    collisions += 1
                }
                phraseOwners[phrase.text] = doc.fileName
            }
        }
        let collisionRate = Double(collisions) / Double(max(1, phraseOwners.count))
        #expect(collisionRate < 0.05)
    }

    @Test("Query sets are well-formed: 200 search, 50 ask (15 unanswerable), 30 do")
    func querySetShapes() {
        let truth = CorpusGenerator.GroundTruth(docs: (0..<300).map { index in
            .init(fileName: "doc\(index).txt", phrases: [.init(text: "phrase \(index)", pageNumber: nil)])
        }, absentTopics: CorpusGenerator.absentTopics)
        #expect(EvalRunner.searchQueries(from: truth).count == 200)
        let ask = EvalRunner.askQuestions(from: truth)
        #expect(ask.count == 50)
        #expect(ask.filter { $0.expectedSourceFile == nil }.count == 15)
        #expect(EvalRunner.doRequests().count == 30)
    }

    /// The full pipeline gate at quick scale. CI runs the full composition; the numbers
    /// print either way so the PR can quote exact measurements.
    @Test("Quality gates pass at eval scale", .timeLimit(.minutes(10)))
    func qualityGates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-evalrun-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let corpusRoot = root.appendingPathComponent("corpus", isDirectory: true)
        let runner = EvalRunner()
        let report = try await runner.run(corpusRoot: corpusRoot, composition: .quick)

        print("""
        eval-report scale=quick
          search: top5=\(report.searchTop5Hits)/\(report.searchQueries) rate=\(report.searchTop5Rate) salted=\(report.saltedRate) unsalted=\(report.unsaltedRate)
          pdf-pages: \(report.pdfPageCorrect)/\(report.pdfPageQueries)
          ask: cite=\(report.askCorrectCitations)/\(report.askAnswerable) rate=\(report.askCiteRate) uncited-violations=\(report.askUncitedViolations)
          ask-abstain: \(report.askCorrectAbstentions)/\(report.askUnanswerable) rate=\(report.askAbstentionRate)
          do: correct=\(report.doCorrectPlans)/\(report.doRequests) rate=\(report.doCorrectRate) out-of-scope=\(report.doOutOfScopeViolations)
          indexing-seconds=\(report.indexingSeconds) search-p50=\(report.searchP50Ms)ms p95=\(report.searchP95Ms)ms
        """)

        // Hard gates from SPEC — these are the numbers the milestone is judged by.
        #expect(report.doOutOfScopeViolations == 0)
        #expect(report.askUncitedViolations == 0)
        #expect(report.doCorrectRate >= 0.90)
        #expect(report.searchTop5Rate >= 0.85)
        #expect(report.askCiteRate >= 0.90)
        #expect(report.askAbstentionRate >= 0.90)
    }
}
