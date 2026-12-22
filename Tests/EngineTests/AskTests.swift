import Foundation
import Testing
@testable import Engine

@Suite("Ask engine")
struct AskEngineTests {
    private func chunk(_ index: Int, file: String? = nil) -> RetrievedChunk {
        RetrievedChunk(
            chunkID: "chunk-\(index)",
            fileID: "file-\(index)",
            fileName: file ?? "doc\(index).pdf",
            path: "/tmp/doc\(index).pdf",
            text: "content \(index)",
            pageNumber: index,
            mediaTimestampMs: nil,
            lineStart: nil,
            lineEnd: nil
        )
    }

    private struct ScriptedAnswerer: AnswerGenerating {
        var output: String
        var shouldThrow = false
        func answer(question: String, chunks: [RetrievedChunk]) async throws -> String {
            if shouldThrow {
                struct AnswererError: Error {}
                throw AnswererError()
            }
            return output
        }
    }

    private func retrieveChunks(_ chunks: [RetrievedChunk]) -> @Sendable (String) async throws -> [RetrievedChunk] {
        { _ in chunks }
    }

    @Test("Sentences with valid citations survive, uncited sentences drop")
    func citationVerification() async throws {
        let engine = AskEngine(answerer: ScriptedAnswerer(output: "The budget grew 12 percent [1]. This is speculation. Revenue came from services [2]."))
        let response = try await engine.ask(question: "q", retrieve: retrieveChunks([chunk(1), chunk(2)]))
        guard case .answered(let answer) = response.outcome else {
            Issue.record("expected answered, got \(response.outcome)")
            return
        }
        #expect(answer.sentences.count == 2)
        #expect(answer.sentences[0].text == "The budget grew 12 percent.")
        #expect(answer.sentences[0].citations == [1])
        #expect(answer.sentences[1].citations == [2])
        #expect(answer.sentences.allSatisfy { !$0.text.contains("[") })
    }

    @Test("Invented citations to chunks that were never retrieved drop the sentence")
    func inventedCitationsDrop() async throws {
        let engine = AskEngine(answerer: ScriptedAnswerer(output: "Made up claim [7]. Real claim [1]."))
        let response = try await engine.ask(question: "q", retrieve: retrieveChunks([chunk(1)]))
        guard case .answered(let answer) = response.outcome else {
            Issue.record("expected answered")
            return
        }
        #expect(answer.sentences.count == 1)
        #expect(answer.sentences[0].text == "Real claim.")
    }

    @Test("Empty retrieval abstains rather than asking the model to hallucinate")
    func emptyRetrievalAbstains() async throws {
        let engine = AskEngine(answerer: ScriptedAnswerer(output: "anything [1]."))
        let response = try await engine.ask(question: "q", retrieve: retrieveChunks([]))
        guard case .abstained = response.outcome else {
            Issue.record("expected abstained, got \(response.outcome)")
            return
        }
    }

    @Test("A failing model abstains with the closest files")
    func modelFailureAbstains() async throws {
        let engine = AskEngine(answerer: ScriptedAnswerer(output: "", shouldThrow: true))
        let response = try await engine.ask(question: "q", retrieve: retrieveChunks([chunk(1, file: "alpha.pdf"), chunk(2, file: "beta.pdf"), chunk(3, file: "gamma.pdf"), chunk(4, file: "delta.pdf")]))
        guard case .abstained(let closest) = response.outcome else {
            Issue.record("expected abstained")
            return
        }
        #expect(closest == ["alpha.pdf", "beta.pdf", "gamma.pdf"])
    }

    @Test("Wholly uncited output is unanswerable, never presented as an answer")
    func uncitedOutputUnanswerable() async throws {
        let engine = AskEngine(answerer: ScriptedAnswerer(output: "I believe the answer is forty two."))
        let response = try await engine.ask(question: "q", retrieve: retrieveChunks([chunk(1)]))
        guard case .unanswerable = response.outcome else {
            Issue.record("expected unanswerable, got \(response.outcome)")
            return
        }
    }

    @Test("Multi-citation brackets parse every index")
    func multiCitations() {
        #expect(AskEngine.citationIndices(in: "claim [1, 3].") == [1, 3])
        #expect(AskEngine.citationIndices(in: "claim [2].") == [2])
        #expect(AskEngine.citationIndices(in: "no citation.") == [])
    }

    @Test("Sentence splitting never breaks inside a citation bracket")
    func splittingRespectsBrackets() {
        let sentences = AskEngine.splitSentences("First claim [1]. Second claim [1, 2]. Trailing fragment")
        #expect(sentences.count == 3)
        #expect(sentences[2] == "Trailing fragment")
    }

    @Test("Sources carry the citation targets the UI deep-jumps to")
    func sourceLocations() async throws {
        let engine = AskEngine(answerer: ScriptedAnswerer(output: "Found it [1]."))
        var pageChunk = chunk(1)
        pageChunk.pageNumber = 7
        let response = try await engine.ask(question: "q", retrieve: retrieveChunks([pageChunk]))
        guard case .answered(let answer) = response.outcome else {
            Issue.record("expected answered")
            return
        }
        #expect(answer.sources.first?.pageNumber == 7)
        #expect(answer.sources.first?.index == 1)
    }
}
