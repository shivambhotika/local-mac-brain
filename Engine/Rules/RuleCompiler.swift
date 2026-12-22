import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A structured, editable rule compiled from plain English. Every token renders as
/// an editable chip in the Rules UI before any dry run or file move happens.
public struct CompiledRule: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var sourceFolderContains: String?
    public var fileExtension: String?
    public var nameOrTextContains: String?
    public var destinationPath: String
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        sourceFolderContains: String? = nil,
        fileExtension: String? = nil,
        nameOrTextContains: String? = nil,
        destinationPath: String,
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.sourceFolderContains = sourceFolderContains
        self.fileExtension = fileExtension
        self.nameOrTextContains = nameOrTextContains
        self.destinationPath = destinationPath
        self.enabled = enabled
    }
}

/// Compiles plain-English rule sentences into typed `CompiledRule` chips.
/// Deterministic regex/token parser runs first (zero latency, zero hallucination);
/// Apple Foundation Models (macOS 26+) handles fuzzy phrasing when available.
public struct RuleCompiler: Sendable {
    public init() {}

    public func compile(_ sentence: String, homeDirectory: String = NSHomeDirectory()) async -> CompiledRule? {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let rule = compileDeterministically(trimmed, homeDirectory: homeDirectory) {
            return rule
        }

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let instructions = """
                Normalize the user's file rule into ONE line of this exact form, or reply NONE:
                move <ext|any> files [containing <word>] [from <folder>] to <folder>
                Examples:
                - move pdf files containing invoice from Downloads to Documents/Invoices
                - move png files from Desktop to Pictures/Screenshots
                Output only that one normalized line or NONE.
                """
            let session = LanguageModelSession(instructions: instructions)
            if let normalized = try? await session.respond(to: trimmed).content
                .trimmingCharacters(in: .whitespacesAndNewlines),
               normalized.uppercased() != "NONE" {
                return compileDeterministically(normalized, homeDirectory: homeDirectory)
            }
        }
        #endif
        return nil
    }

    public func compileDeterministically(_ sentence: String, homeDirectory: String = NSHomeDirectory()) -> CompiledRule? {
        let lower = sentence.lowercased()

        // Destination: "... to <path>"
        guard let toRange = lower.range(of: #"\s+to\s+([A-Za-z0-9_/\-\. ~]+)$"#, options: .regularExpression) else {
            return nil
        }
        let destRaw = String(sentence[toRange])
            .replacingOccurrences(of: #"^\s+to\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'."))
        guard !destRaw.isEmpty else { return nil }
        let destinationPath = Self.resolveDestination(destRaw, homeDirectory: homeDirectory)

        // Extension match
        let knownExts = ["pdf", "png", "jpg", "jpeg", "heic", "dmg", "pkg", "zip", "csv", "xlsx", "docx", "doc", "md", "txt", "mp4", "mov", "mp3", "m4a"]
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        var detectedExt: String?
        for ext in knownExts {
            if words.contains(ext) || words.contains(ext + "s") {
                detectedExt = ext
                break
            }
        }
        if detectedExt == nil && words.contains("screenshots") {
            detectedExt = "png"
        }

        // Source folder: "from <folder>"
        var sourceFolder: String?
        if let fromRange = lower.range(of: #"\bfrom\s+([A-Za-z0-9_\-\.]+)"#, options: .regularExpression) {
            sourceFolder = String(lower[fromRange])
                .replacingOccurrences(of: #"^from\s+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }

        // Contains keyword: "containing <word>" / "with <word>" / "named <word>"
        var containsTerm: String?
        if let containRange = lower.range(of: #"\b(?:containing|with|named|matching)\s+[\"']?([A-Za-z0-9_\-]+)[\"']?"#, options: .regularExpression) {
            let token = String(lower[containRange])
                .replacingOccurrences(of: #"^(?:containing|with|named|matching)\s+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !token.isEmpty && !["from", "to", "in"].contains(token) {
                containsTerm = token
            }
        } else if words.contains("screenshots") {
            containsTerm = "screenshot"
        }

        guard detectedExt != nil || containsTerm != nil || sourceFolder != nil else {
            return nil
        }

        let summaryParts: [String] = [
            detectedExt.map { ".\($0.uppercased())" },
            containsTerm.map { "“\($0)”" },
            sourceFolder.map { "from \($0.capitalized)" }
        ].compactMap { $0 }

        let ruleName = (summaryParts.isEmpty ? "Move files" : "Move " + summaryParts.joined(separator: " ")) + " → " + URL(fileURLWithPath: destinationPath).lastPathComponent
        return CompiledRule(
            name: ruleName,
            sourceFolderContains: sourceFolder,
            fileExtension: detectedExt,
            nameOrTextContains: containsTerm,
            destinationPath: destinationPath
        )
    }

    private static func resolveDestination(_ raw: String, homeDirectory: String) -> String {
        if raw.hasPrefix("/") {
            return raw
        }
        if raw.hasPrefix("~/") {
            return (homeDirectory as NSString).appendingPathComponent(String(raw.dropFirst(2)))
        }
        let lower = raw.lowercased()
        let wellKnown = ["desktop": "Desktop", "documents": "Documents", "downloads": "Downloads", "pictures": "Pictures", "movies": "Movies", "music": "Music"]
        if let match = wellKnown[lower] {
            return (homeDirectory as NSString).appendingPathComponent(match)
        }
        for (key, folder) in wellKnown where lower.hasPrefix(key + "/") {
            let rest = String(raw.dropFirst(key.count + 1))
            return ((homeDirectory as NSString).appendingPathComponent(folder) as NSString).appendingPathComponent(rest)
        }
        return ((homeDirectory as NSString).appendingPathComponent("Documents") as NSString).appendingPathComponent(raw)
    }
}
