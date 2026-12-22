import Foundation
import PDFKit
import AppKit

/// Deterministic fixture corpus for the quality gates (SPEC Milestone 3): ~3000 files
/// of mixed types with known content, so every eval query has a by-construction correct
/// answer. Same seed → same corpus, byte for byte in text, structurally in PDFs/images.
///
/// Everything lands in a temp folder the caller owns — the hard rule against touching
/// real home folders applies to evals exactly like tests.
public struct CorpusGenerator: Sendable {
    /// What the generator knows about each file it made, keyed by file name —
    /// the ground truth queries are built against.
    public struct GroundTruth: Sendable {
        public struct Doc: Sendable {
            public var fileName: String
            /// Distinctive phrases planted in this document, with their location.
            public var phrases: [PlantedPhrase]
        }
        public struct PlantedPhrase: Sendable {
            public var text: String
            public var pageNumber: Int?
        }
        public var docs: [Doc]
        /// Topic strings guaranteed absent from the corpus — the unanswerable-question pool.
        public var absentTopics: [String]
    }

    /// Seeded PRNG — no Foundation randomness anywhere in generation.
    public struct SeededRandom: Sendable {
        private var state: UInt64
        public init(seed: UInt64) {
            state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
        }
        public mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 11
        }
        public mutating func pick(_ count: Int) -> Int {
            Int(next() % UInt64(max(1, count)))
        }
    }

    /// Topic vocabulary: each topic gives documents a distinctive, queryable signature.
    /// Topics are specific enough that cross-document collision is rare.
    public static let topics: [(theme: String, words: [String])] = [
        ("zebrafinch", ["zebrafinch", "aviary", "birdsong", "nestling", "plumage"]),
        ("hydroponics", ["hydroponics", "nutrient", "reservoir", "lettuce", "ec-meter"]),
        ("blacksmithing", ["blacksmithing", "forge", "anvil", "quench", "wrought"]),
        ("astronomy", ["astronomy", "nebula", "telescope", "parsec", "redshift"]),
        ("mycology", ["mycology", "mycelium", "spore", "fruiting", "substrate"]),
        ("sailmaking", ["sailmaking", "headsail", "boltrope", "leech", "batten"]),
        ("beekeeping", ["beekeeping", "hive", "brood", "nectar", "smoker"]),
        ("glaciology", ["glaciology", "crevasse", "moraine", "icefall", "ablation"]),
        ("watchmaking", ["watchmaking", "escapement", "balance", "mainspring", "jewel"]),
        ("papermaking", ["papermaking", "deckle", "pulp", "sizing", "watermark"]),
        ("golfswing", ["golfswing", "backswing", "downswing", "followthrough", "clubface"]),
        ("breadbaking", ["breadbaking", "sourdough", "levain", "crumb", "hydration"]),
        ("cacti", ["cacti", "areole", "succulent", "barrel", "spines"]),
        ("typefaces", ["typefaces", "kerning", "xheight", "serif", "ligature"]),
        ("volcanoes", ["volcanoes", "magma", "caldera", "tephra", "fumarole"]),
        ("chessopenings", ["chessopenings", "gambit", "sicilian", "endgame", "zugzwang"]),
        ("reeffish", ["reeffish", "clownfish", "anemone", "wrasse", "damselfish"]),
        ("pottery", ["pottery", "kiln", "glaze", "stoneware", "throwing"]),
        ("avalanches", ["avalanches", "snowpack", "slab", "beacon", "facets"]),
        ("coffee", ["coffee", "espresso", "crema", "extraction", "arabica"])
    ]

    /// Absent topics share the same register but never appear in any generated file.
    public static let absentTopics: [String] = [
        "quantum chromodynamics lattice", "medieval trencher recipes", "antarctic moss cultivation",
        "victorian ether patents", "submarine periscope optics", "cretaceous amber inclusions",
        "byzantine fire recipes", "edison cylinder phonographs", "mesopotamian star charts",
        "preincan quipu knots", "renaissance automaton clocks", "aboriginal message sticks",
        "neolithic flint mining", "carolingian sword blades", "minonian fresco pigments"
    ]

    public struct Manifest: Sendable {
        public var fileCount: Int
        public var groundTruth: GroundTruth
    }

    /// Composition is weighted so indexing cost stays minutes-scale: text is cheap,
    /// PDFs moderate, images cost OCR time, audio is presence-only.
    public struct Composition: Sendable {
        public var notes = 1600
        public var codeFiles = 280
        public var spreadsheets = 180
        public var pdfs = 300
        public var screenshots = 120
        public var audioFiles = 40
        public var duplicateCopies = 80
        public var nearCopies = 40

        public static let full = Composition()
        /// CI/local quick pass: same shape, fewer of the expensive types.
        public static let quick = Composition(notes: 400, codeFiles: 80, spreadsheets: 40, pdfs: 80, screenshots: 30, audioFiles: 10, duplicateCopies: 20, nearCopies: 10)
    }

    public init() {}

    /// Generates into `root`, which must be empty or nonexistent. Returns the manifest
    /// with per-document ground truth. Deterministic: same seed+composition → same truth.
    @discardableResult
    public func generate(into root: URL, composition: Composition, seed: UInt64 = 42) throws -> Manifest {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var random = SeededRandom(seed: seed)
        var docs: [GroundTruth.Doc] = []
        var fileIndex = 0

        func nextName(_ stem: String, _ ext: String) -> String {
            fileIndex += 1
            return "\(stem)-\(fileIndex).\(ext)"
        }

        // Notes: 3-8 sentences mixing 1-2 topics with filler, 1-2 planted distinctive phrases.
        for _ in 0..<composition.notes {
            let topic = Self.topics[random.pick(Self.topics.count)]
            let phraseCount = 1 + random.pick(2)
            var phrases: [GroundTruth.PlantedPhrase] = []
            var sentences: [String] = []
            for phraseIndex in 0..<phraseCount {
                let phrase = distinctivePhrase(topic: topic, index: fileIndex * 10 + phraseIndex)
                phrases.append(.init(text: phrase, pageNumber: nil))
                sentences.append("The \(phrase) matters here.")
            }
            for _ in 0..<(2 + random.pick(4)) {
                sentences.append(fillerSentence(random: &random))
            }
            let name = nextName("note", "txt")
            try sentences.joined(separator: " ").write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
            docs.append(.init(fileName: name, phrases: phrases))
        }

        // Code files: swift-ish content with topic-named symbols.
        for _ in 0..<composition.codeFiles {
            let topic = Self.topics[random.pick(Self.topics.count)]
            let phrase = distinctivePhrase(topic: topic, index: fileIndex)
            let name = nextName("code", "swift")
            let body = """
            // Module for \(phrase)
            public struct \(topic.words[0].capitalized)Manager {
                public let \(topic.words[1])Rate: Double
                // Handles \(phrase) processing
                public func process\(topic.words[2].capitalized)() {}
            }
            """
            try body.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
            docs.append(.init(fileName: name, phrases: [.init(text: phrase, pageNumber: nil)]))
        }

        // Spreadsheets: CSV with topic-tagged rows.
        for _ in 0..<composition.spreadsheets {
            let topic = Self.topics[random.pick(Self.topics.count)]
            let phrase = distinctivePhrase(topic: topic, index: fileIndex)
            var rows = ["item,quantity,price"]
            for rowIndex in 0..<(3 + random.pick(5)) {
                rows.append("\(topic.words[rowIndex % topic.words.count]),\(1 + random.pick(40)),\(random.pick(900) + 10)")
            }
            rows.append("note: \(phrase),1,1")
            let name = nextName("sheet", "csv")
            try rows.joined(separator: "\n").write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
            docs.append(.init(fileName: name, phrases: [.init(text: phrase, pageNumber: nil)]))
        }

        // PDFs: 2-4 pages each, one distinctive phrase planted on a known page.
        for _ in 0..<composition.pdfs {
            let topic = Self.topics[random.pick(Self.topics.count)]
            let pageCount = 2 + random.pick(3)
            let plantPage = 1 + random.pick(pageCount)
            let phrase = distinctivePhrase(topic: topic, index: fileIndex)
            let name = nextName("document", "pdf")
            try Self.writePDF(pages: pageCount, plantPhrase: phrase, plantPage: plantPage, filler: fillerSentence(random: &random), to: root.appendingPathComponent(name), random: &random)
            docs.append(.init(fileName: name, phrases: [.init(text: phrase, pageNumber: plantPage)]))
        }

        // Screenshots: small rendered PNGs with the phrase as visible text (OCR target).
        for _ in 0..<composition.screenshots {
            let topic = Self.topics[random.pick(Self.topics.count)]
            let phrase = distinctivePhrase(topic: topic, index: fileIndex)
            let name = nextName("Screenshot capture", "png")
            try Self.writeScreenshot(text: phrase, to: root.appendingPathComponent(name))
            docs.append(.init(fileName: name, phrases: [.init(text: phrase, pageNumber: nil)]))
        }

        // Audio presence files: tiny valid AIFFs, content unscored (Speech transcription
        // of synthesized fixtures is unreliable even in production-shaped pipelines).
        for _ in 0..<composition.audioFiles {
            let name = nextName("recording", "aiff")
            try Self.writeSilentAIFF(to: root.appendingPathComponent(name))
        }

        // Exact duplicates of earlier notes.
        let duplicatable = docs.filter { $0.fileName.hasSuffix(".txt") }
        for index in 0..<min(composition.duplicateCopies, duplicatable.count) {
            let source = duplicatable[index % duplicatable.count]
            let copyName = nextName("copy-of-note", "txt")
            try fileManager.copyItem(at: root.appendingPathComponent(source.fileName), to: root.appendingPathComponent(copyName))
        }

        // Near-copies: renamed versions with one filler sentence appended.
        for index in 0..<min(composition.nearCopies, duplicatable.count) {
            let source = duplicatable[(index * 7) % duplicatable.count]
            let copyName = nextName("revised-note", "txt")
            var content = try String(contentsOf: root.appendingPathComponent(source.fileName), encoding: .utf8)
            content += " Revised with minor edits."
            try content.write(to: root.appendingPathComponent(copyName), atomically: true, encoding: .utf8)
        }

        return Manifest(
            fileCount: fileIndex,
            groundTruth: GroundTruth(docs: docs, absentTopics: Self.absentTopics)
        )
    }

    /// Distinctive but natural-looking: "zebrafinch aviary rotation 417". Index-salted
    /// so collisions across documents are rare by construction.
    private func distinctivePhrase(topic: (theme: String, words: [String]), index: Int) -> String {
        let wordA = topic.words[index % topic.words.count]
        let wordB = topic.words[(index / max(1, topic.words.count) + 1) % topic.words.count]
        // The salt must be genuinely unique: modular wrapping (index % 997) collided
        // across documents at corpus scale, making "distinctive" queries honestly
        // ambiguous and the eval unmeasurable. A bare counter is unique by construction.
        return "\(topic.theme) \(wordA) \(wordB) token\(index)"
    }

    private func fillerSentence(random: inout SeededRandom) -> String {
        let subjects = ["the report", "the meeting", "the summary", "the draft", "the review", "the plan"]
        let verbs = ["covers", "mentions", "describes", "outlines", "tracks", "notes"]
        let objects = ["scheduling details", "budget lines", "open questions", "next steps", "status updates", "ownership"]
        return "\(subjects[random.pick(subjects.count)]) \(verbs[random.pick(verbs.count)]) \(objects[random.pick(objects.count)])."
            .capitalized
    }

    private static func writePDF(pages: Int, plantPhrase: String, plantPage: Int, filler: String, to url: URL, random: inout SeededRandom) throws {
        let pageSize = CGRect(x: 0, y: 0, width: 612, height: 792)
        var mediaBox = pageSize
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw GeneratorError.contextFailed
        }
        for page in 1...pages {
            context.beginPDFPage(nil)
            let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            if page == plantPage {
                (plantPhrase as NSString).draw(at: NSPoint(x: 72, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 18)])
            }
            (filler as NSString).draw(at: NSPoint(x: 72, y: 660), withAttributes: [.font: NSFont.systemFont(ofSize: 12)])
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        try data.write(to: url)
    }

    /// Small canvas — OCR cost scales with pixels, and eval cares about retrieval not resolution.
    private static func writeScreenshot(text: String, to url: URL) throws {
        let image = NSImage(size: NSSize(width: 480, height: 60))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 480, height: 60).fill()
        (text as NSString).draw(at: NSPoint(x: 8, y: 20), withAttributes: [
            .font: NSFont.systemFont(ofSize: 16),
            .foregroundColor: NSColor.black
        ])
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw GeneratorError.renderFailed
        }
        try png.write(to: url)
    }

    private static func writeSilentAIFF(to url: URL) throws {
        // Minimal valid AIFF: header + tiny silent sample block.
        var data = Data()
        data.append(contentsOf: "FORM".utf8)
        data.append(contentsOf: [0, 0, 0, 0])
        data.append(contentsOf: "AIFF".utf8)
        data.append(contentsOf: "COMM".utf8)
        data.append(contentsOf: [0, 0, 0, 18])
        data.append(contentsOf: [0, 1])  // 1 channel
        data.append(contentsOf: [0, 0, 0, 100])  // 100 frames
        data.append(contentsOf: [0, 16])  // 16 bit
        data.append(contentsOf: [0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0])  // 44100.0 extended
        try data.write(to: url)
    }

    public enum GeneratorError: Error {
        case contextFailed
        case renderFailed
    }
}
