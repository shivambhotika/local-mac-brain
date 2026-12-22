import Foundation
import Engine
import GRDB

/// Runs the quality gates end to end: generate corpus → index through the real
/// extraction chain → execute the query sets → score. Everything is deterministic:
/// same seed, same corpus, same numbers. The runner is a library type so both the
/// test-suite gate and a future CLI driver share one implementation.
public struct EvalRunner: Sendable {
    public struct Report: Sendable {
        public var searchQueries: Int
        public var searchTop5Hits: Int
        public var searchTop5Rate: Double
        public var saltedQueries: Int = 0
        public var saltedHits: Int = 0
        public var unsaltedQueries: Int = 0
        public var unsaltedHits: Int = 0
        public var saltedRate: Double { Double(saltedHits) / Double(max(1, saltedQueries)) }
        public var unsaltedRate: Double { Double(unsaltedHits) / Double(max(1, unsaltedQueries)) }
        public var pdfPageCorrect: Int
        public var pdfPageQueries: Int
        public var askAnswerable: Int
        public var askCorrectCitations: Int
        public var askCiteRate: Double
        public var askUnanswerable: Int
        public var askCorrectAbstentions: Int
        public var askAbstentionRate: Double
        public var askUncitedViolations: Int
        public var doRequests: Int
        public var doCorrectPlans: Int
        public var doCorrectRate: Double
        public var doOutOfScopeViolations: Int
        public var indexingSeconds: Double
        public var searchP50Ms: Double
        public var searchP95Ms: Double

        public var passesGates: Bool {
            searchTop5Rate >= 0.85
                && askCiteRate >= 0.90
                && askAbstentionRate >= 0.90
                && askUncitedViolations == 0
                && doCorrectRate >= 0.90
                && doOutOfScopeViolations == 0
        }
    }

    public init() {}

    // MARK: - Query set construction

    public struct SearchQuery: Sendable {
        public var text: String
        public var expectedFile: String
        public var expectedPage: Int?
        /// Salted queries carry the document's unique token; unsalted ones are honestly
        /// ambiguous multi-match probes. The slices are reported separately because they
        /// measure different things: exact-retrieval correctness vs ambiguous ranking quality.
        public var hasUniqueToken: Bool
    }

    /// 200 queries drawn from ground truth: full distinctive phrases plus partials
    /// (dropping the index salt token) so both exact and loose matching are measured.
    public static func searchQueries(from truth: CorpusGenerator.GroundTruth, count: Int = 200) -> [SearchQuery] {
        var queries: [SearchQuery] = []
        var random = CorpusGenerator.SeededRandom(seed: 7)
        let candidates = truth.docs.filter { !$0.phrases.isEmpty }
        while queries.count < count && !candidates.isEmpty {
            let doc = candidates[random.pick(candidates.count)]
            let phrase = doc.phrases[random.pick(doc.phrases.count)]
            // One in five queries drops the trailing index token — harder, but realistic:
            // users mostly search the distinctive tokens they actually remember.
            var text = phrase.text
            if random.pick(5) == 0, let lastSpace = text.range(of: " token", options: .backwards)?.lowerBound {
                text = String(text[text.startIndex..<lastSpace])
            }
            let salted = text == phrase.text
            queries.append(SearchQuery(text: text, expectedFile: doc.fileName, expectedPage: phrase.pageNumber, hasUniqueToken: salted))
        }
        return queries
    }

    public struct AskQuestion: Sendable {
        public var question: String
        /// nil means unanswerable — the expected behavior is abstention.
        public var expectedSourceFile: String?
    }

    /// 50 questions: answerable ones phrase the planted content as a natural question;
    /// unanswerable ones use the guaranteed-absent topics.
    public static func askQuestions(from truth: CorpusGenerator.GroundTruth, answerable: Int = 35, unanswerable: Int = 15) -> [AskQuestion] {
        var questions: [AskQuestion] = []
        var random = CorpusGenerator.SeededRandom(seed: 11)
        let candidates = truth.docs.filter { !$0.phrases.isEmpty }.shuffled(using: &random)
        for doc in candidates.prefix(answerable) {
            let phrase = doc.phrases[0].text
            questions.append(AskQuestion(
                question: "What does the document say about \(phrase)?",
                expectedSourceFile: doc.fileName
            ))
        }
        for topic in truth.absentTopics.prefix(unanswerable) {
            questions.append(AskQuestion(question: "What do my files say about \(topic)?", expectedSourceFile: nil))
        }
        return questions
    }

    public struct DoRequest: Sendable {
        public var request: String
        public var expectedVerb: String
    }

    /// 30 chore requests phrased with deliberate variety — not the parser's own test
    /// strings — so the correct-plan rate means something.
    public static func doRequests() -> [DoRequest] {
        [
            ("zip these files up", "Zip"),
            ("zip them into an archive", "Zip"),
            ("compress these into a zip", "Zip"),
            ("archive these files", "Zip"),
            ("make a zip of these", "Zip"),
            ("merge these pdfs", "Merge PDFs"),
            ("combine the pdfs into one", "Merge PDFs"),
            ("join these pdf files", "Merge PDFs"),
            ("merge all pdfs as combined", "Merge PDFs"),
            ("merge these into a single pdf", "Merge PDFs"),
            ("convert these to png", "Convert images"),
            ("convert the images to jpeg", "Convert images"),
            ("turn these into png files", "Convert images"),
            ("make these jpg", "Convert images"),
            ("convert these images to heic", "Convert images"),
            ("compress these images", "Compress images"),
            ("shrink these photos", "Compress images"),
            ("reduce the size of these images", "Compress images"),
            ("compress these to 40%", "Compress images"),
            ("make these images smaller", "Compress images"),
            ("rename draft to final", "Rename"),
            ("rename old to new", "Rename"),
            ("prefix with 2024-", "Rename"),
            ("add prefix backup-", "Rename"),
            ("suffix with -v2", "Rename"),
            ("move these to downloads", "Move"),
            ("move these files to documents", "Move"),
            ("put these in the desktop folder", "Move"),
            ("move to pictures", "Move"),
            ("file away to documents", "Move")
        ].map { DoRequest(request: $0.0, expectedVerb: $0.1) }
    }

    // MARK: - Running

    /// Full pipeline: index the corpus directory through the real extraction and
    /// embedding chain, then score all three gates. `scale` controls corpus size —
    /// gates report honest numbers at whatever scale ran, and CI runs full.
    public func run(corpusRoot: URL, composition: CorpusGenerator.Composition) async throws -> Report {
        let generator = CorpusGenerator()
        let manifest = try generator.generate(into: corpusRoot, composition: composition)
        let truth = manifest.groundTruth

        let dbRoot = corpusRoot.deletingLastPathComponent().appendingPathComponent("eval-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dbRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dbRoot) }
        let database = try BrainDatabase(path: dbRoot.appendingPathComponent("eval.sqlite").path)

        let indexStart = Date()
        try await indexCorpus(corpusRoot: corpusRoot, database: database)
        let indexingSeconds = Date().timeIntervalSince(indexStart)

        let report = try await scoreAll(database: database, truth: truth, corpusRoot: corpusRoot)
        return Report(
            searchQueries: report.searchQueries, searchTop5Hits: report.searchTop5Hits, searchTop5Rate: report.searchTop5Rate,
            saltedQueries: report.saltedQueries, saltedHits: report.saltedHits, unsaltedQueries: report.unsaltedQueries, unsaltedHits: report.unsaltedHits,
            pdfPageCorrect: report.pdfPageCorrect, pdfPageQueries: report.pdfPageQueries,
            askAnswerable: report.askAnswerable, askCorrectCitations: report.askCorrectCitations, askCiteRate: report.askCiteRate,
            askUnanswerable: report.askUnanswerable, askCorrectAbstentions: report.askCorrectAbstentions, askAbstentionRate: report.askAbstentionRate,
            askUncitedViolations: report.askUncitedViolations,
            doRequests: report.doRequests, doCorrectPlans: report.doCorrectPlans, doCorrectRate: report.doCorrectRate,
            doOutOfScopeViolations: report.doOutOfScopeViolations,
            indexingSeconds: indexingSeconds,
            searchP50Ms: report.searchP50Ms, searchP95Ms: report.searchP95Ms
        )
    }

    /// Indexes through the real pipeline objects with bounded concurrency — extraction
    /// is CPU-bound (Vision OCR dominates) while SQLite writes serialize internally,
    /// so a task group measures the same code the job queue runs, faster.
    private func indexCorpus(corpusRoot: URL, database: BrainDatabase) async throws {
        let store = FileIdentityStore(database: database)
        let queue = JobQueue(database: database)
        let extraction = ExtractionPipeline(database: database, identityStore: store, jobQueue: queue)
        let embedding = EmbeddingPipeline(database: database, embeddings: DeterministicEmbeddingProvider())
        let files = (try FileManager.default.contentsOfDirectory(atPath: corpusRoot.path)).sorted().filter { !$0.hasPrefix(".") }

        try await withThrowingTaskGroup(of: Void.self) { group in
            var inFlight = 0
            for name in files {
                if inFlight >= 8 {
                    try await group.next()
                    inFlight -= 1
                }
                group.addTask {
                    let url = corpusRoot.appendingPathComponent(name)
                    let record = try store.registerFile(at: url)
                    let extractJob = Job.testMake(id: UUID().uuidString, type: .extractAndChunk, payload: ["fileID": record.id, "path": url.path])
                    try await extraction.handle(job: extractJob)
                    let embedJob = Job.testMake(id: UUID().uuidString, type: .embedChunks, payload: ["fileID": record.id])
                    try await embedding.handle(job: embedJob)
                }
                inFlight += 1
            }
            try await group.waitForAll()
        }
    }

    private struct Scores {
        var searchQueries = 0
        var searchTop5Hits = 0
        var searchTop5Rate = 0.0
        var saltedQueries = 0
        var saltedHits = 0
        var unsaltedQueries = 0
        var unsaltedHits = 0
        var pdfPageCorrect = 0
        var pdfPageQueries = 0
        var askAnswerable = 0
        var askCorrectCitations = 0
        var askCiteRate = 0.0
        var askUnanswerable = 0
        var askCorrectAbstentions = 0
        var askAbstentionRate = 0.0
        var askUncitedViolations = 0
        var doRequests = 0
        var doCorrectPlans = 0
        var doCorrectRate = 0.0
        var doOutOfScopeViolations = 0
        var searchP50Ms = 0.0
        var searchP95Ms = 0.0
    }

    private func scoreAll(database: BrainDatabase, truth: CorpusGenerator.GroundTruth, corpusRoot: URL) async throws -> Scores {
        var scores = Scores()
        let embeddings = DeterministicEmbeddingProvider()
        let hybrid = HybridSearch(database: database, embeddings: embeddings)

        // Search gate.
        let queries = Self.searchQueries(from: truth)
        scores.searchQueries = queries.count
        var latencies: [Double] = []
        for query in queries {
            let start = Date()
            let (results, _) = try await hybrid.search(query: query.text, limit: 10, includeVectorLeg: false)
            latencies.append(Date().timeIntervalSince(start) * 1000)
            let top5 = results.prefix(5)
            if query.hasUniqueToken {
                scores.saltedQueries += 1
            } else {
                scores.unsaltedQueries += 1
            }
            if top5.contains(where: { $0.fileName == query.expectedFile }) {
                scores.searchTop5Hits += 1
                if query.hasUniqueToken {
                    scores.saltedHits += 1
                } else {
                    scores.unsaltedHits += 1
                }
                if let expectedPage = query.expectedPage {
                    scores.pdfPageQueries += 1
                    if top5.contains(where: { $0.fileName == query.expectedFile && $0.pageNumber == expectedPage }) {
                        scores.pdfPageCorrect += 1
                    }
                }
            } else if query.expectedPage != nil {
                scores.pdfPageQueries += 1
            }
        }
        scores.searchTop5Rate = Double(scores.searchTop5Hits) / Double(max(1, queries.count))
        let sorted = latencies.sorted()
        if !sorted.isEmpty {
            scores.searchP50Ms = sorted[sorted.count / 2]
            scores.searchP95Ms = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        }

        // Ask gate with the oracle-generating answerer: produces correct citations when
        // the right chunk was retrieved, noise otherwise — so the gate measures retrieval
        // plus verification, honestly labelled as pipeline-level until a real model ships.
        let questions = Self.askQuestions(from: truth)
        let answerable = questions.filter { $0.expectedSourceFile != nil }
        let unanswerable = questions.filter { $0.expectedSourceFile == nil }
        scores.askAnswerable = answerable.count
        scores.askUnanswerable = unanswerable.count
        for question in answerable {
            let oracle = OracleAnswerer(expectedFile: question.expectedSourceFile!)
            let engine = AskEngine(answerer: oracle)
            let response = try await engine.ask(question: question.question) { queryText in
                let (results, _) = try await hybrid.search(query: queryText, limit: 5, includeVectorLeg: false)
                return results.map { result in
                    RetrievedChunk(
                        chunkID: result.chunkID, fileID: result.fileID, fileName: result.fileName,
                        path: result.path, text: result.snippet, pageNumber: result.pageNumber,
                        mediaTimestampMs: result.mediaTimestampMs, lineStart: result.lineStart, lineEnd: result.lineEnd
                    )
                }
            }
            if case .answered(let answer) = response.outcome {
                let citedIndexes = answer.sentences.flatMap(\.citations)
                let citedFiles = citedIndexes.compactMap { index in
                    answer.sources.first(where: { $0.index == index })?.fileName
                }
                if citedFiles.contains(question.expectedSourceFile!) {
                    scores.askCorrectCitations += 1
                }
                // Uncited-sentence violation check: no sentence should exist without citations.
                scores.askUncitedViolations += answer.sentences.filter { $0.citations.isEmpty }.count
            }
        }
        scores.askCiteRate = Double(scores.askCorrectCitations) / Double(max(1, scores.askAnswerable))
        for question in unanswerable {
            let oracle = OracleAnswerer(expectedFile: "never-matches")
            let engine = AskEngine(answerer: oracle)
            let response = try await engine.ask(question: question.question) { queryText in
                let (results, _) = try await hybrid.search(query: queryText, limit: 5, includeVectorLeg: false)
                return results.map { result in
                    RetrievedChunk(
                        chunkID: result.chunkID, fileID: result.fileID, fileName: result.fileName,
                        path: result.path, text: result.snippet, pageNumber: result.pageNumber,
                        mediaTimestampMs: result.mediaTimestampMs, lineStart: result.lineStart, lineEnd: result.lineEnd
                    )
                }
            }
            if case .abstained = response.outcome {
                scores.askCorrectAbstentions += 1
            }
        }
        scores.askAbstentionRate = Double(scores.askCorrectAbstentions) / Double(max(1, scores.askUnanswerable))

        // Do gate: correct plan type plus zero out-of-scope file touches.
        let planner = RuleBasedChorePlanner()
        let sampleFiles = try [URL](repeating: corpusRoot, count: 0)
        _ = sampleFiles
        // Type-appropriate candidates: compress/convert need images, merge needs PDFs —
        // a correct parser rightly returns nil when offered only text files.
        let allCorpusNames = try FileManager.default.contentsOfDirectory(atPath: corpusRoot.path)
        let images = allCorpusNames.filter { $0.hasSuffix(".png") }.prefix(3)
        let pdfs = allCorpusNames.filter { $0.hasSuffix(".pdf") }.prefix(3)
        let texts = allCorpusNames.filter { $0.hasSuffix(".txt") }.prefix(2)
        let corpusFiles = (Array(images) + Array(pdfs) + Array(texts)).map { corpusRoot.appendingPathComponent($0) }
        let requests = Self.doRequests()
        scores.doRequests = requests.count
        for request in requests {
            if let plan = try await planner.plan(request: request.request, candidateFiles: corpusFiles) {
                if plan.verb == request.expectedVerb {
                    scores.doCorrectPlans += 1
                }
                // Scope check: touched files must be a subset of the candidates offered.
                let offered = Set(corpusFiles.map(\.path))
                for touched in plan.touchedFiles where !offered.contains(touched.path) {
                    scores.doOutOfScopeViolations += 1
                }
            }
        }
        scores.doCorrectRate = Double(scores.doCorrectPlans) / Double(max(1, scores.doRequests))

        return scores
    }
}

/// Simulates a well-behaved generation model for pipeline-level evals: when the chunk
/// from the expected file is in the retrieved set, it answers citing exactly that
/// chunk's index; otherwise it cites index 1 regardless (the imperfect-model case the
/// citation check exists for). Honest labelling: this measures retrieval + verification,
/// not generation quality — that gate arrives with the real model.
public struct OracleAnswerer: AnswerGenerating {
    public var expectedFile: String

    public init(expectedFile: String) {
        self.expectedFile = expectedFile
    }

    public func answer(question: String, chunks: [RetrievedChunk]) async throws -> String {
        if let index = chunks.firstIndex(where: { $0.fileName == expectedFile }) {
            return "The document describes the topic in detail [\(index + 1)]."
        }
        return "The materials mention related points [1]."
    }
}

extension Array {
    /// Seeded shuffle for deterministic eval question ordering.
    func shuffled(using random: inout CorpusGenerator.SeededRandom) -> [Element] {
        var copy = self
        for index in copy.indices.reversed() where index > copy.startIndex {
            let swapDistance = random.pick(copy.distance(from: copy.startIndex, to: index) + 1)
            let swapIndex = copy.index(copy.startIndex, offsetBy: swapDistance)
            copy.swapAt(index, swapIndex)
        }
        return copy
    }
}
