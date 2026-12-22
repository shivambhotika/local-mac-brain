import Foundation

/// Turns a `>` request into a typed ChorePlan. Two implementations exist by design:
/// the deterministic rule parser (always available, covers unambiguous phrasing) and
/// the model-backed parser (Tier 0/2, lands with the inference service). The eval
/// gate measures both against the same 30-request test set.
public protocol ChorePlanning: Sendable {
    /// Returns nil when the request can't be mapped to a known chore — the UI then
    /// says so plainly rather than guessing.
    func plan(request: String, candidateFiles: [URL]) async throws -> ChorePlan?
}

/// Deterministic parser for unambiguous requests. Deliberately conservative: anything
/// ambiguous returns nil instead of guessing, because a wrong file plan is far worse
/// than no plan. The model adapter handles the fuzzy long tail when it ships.
public struct RuleBasedChorePlanner: ChorePlanning {
    public init() {}

    public func plan(request: String, candidateFiles: [URL]) async throws -> ChorePlan? {
        let text = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !candidateFiles.isEmpty else {
            return nil
        }

        if let plan = parseZip(text, files: candidateFiles) {
            return plan
        }
        if let plan = parseMergePDFs(text, files: candidateFiles) {
            return plan
        }
        if let plan = parseConvert(text, files: candidateFiles) {
            return plan
        }
        if let plan = parseCompress(text, files: candidateFiles) {
            return plan
        }
        if let plan = parseRename(text, files: candidateFiles) {
            return plan
        }
        if let plan = parseMove(text, files: candidateFiles) {
            return plan
        }
        return nil
    }

    private func parseZip(_ text: String, files: [URL]) -> ChorePlan? {
        guard text.hasPrefix("zip") || text.contains("zip them") || text.contains("zip these") || text.contains("into a zip") || text.contains("archive") else {
            return nil
        }
        let output = siblingOutputURL(for: files, name: archiveName(from: text) ?? "Archive", ext: "zip")
        return .zip(files: files, output: output)
    }

    private func parseMergePDFs(_ text: String, files: [URL]) -> ChorePlan? {
        guard text.contains("merge") || text.contains("combine") || text.contains("join") else {
            return nil
        }
        guard text.contains("pdf") else {
            return nil
        }
        let pdfs = files.filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfs.isEmpty else {
            return nil
        }
        let output = siblingOutputURL(for: pdfs, name: fileNameArgument(from: text) ?? "Merged", ext: "pdf")
        return .mergePDFs(files: pdfs, output: output)
    }

    private func parseConvert(_ text: String, files: [URL]) -> ChorePlan? {
        // "convert to png", "make them jpegs", "turn into heic"
        guard text.contains("convert") || text.contains("make") || text.contains("turn") else {
            return nil
        }
        var format: ImageConversionFormat?
        for candidate in ImageConversionFormat.allCases {
            if text.contains(candidate.rawValue) || (candidate == .jpeg && (text.contains("jpg") || text.contains("jpeg"))) {
                format = candidate
                break
            }
        }
        guard let format else {
            return nil
        }
        let images = files.filter { ["png", "jpg", "jpeg", "heic", "tiff", "bmp", "webp", "gif"].contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else {
            return nil
        }
        let outputDir = images[0].deletingLastPathComponent().appendingPathComponent("Converted", isDirectory: true)
        return .convertImages(files: images, format: format, outputDirectory: outputDir)
    }

    private func parseCompress(_ text: String, files: [URL]) -> ChorePlan? {
        guard text.contains("compress") || text.contains("shrink") || text.contains("reduce size") || text.contains("reduce the size") || text.contains("make smaller") else {
            return nil
        }
        let images = files.filter { ["png", "jpg", "jpeg", "heic"].contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else {
            return nil
        }
        // "compress to 50%" or default 60% — a visible size win without obvious artifacts.
        var quality = 60
        if let percentMatch = text.range(of: #"(\\d{1,2})\s*%"#, options: .regularExpression) {
            let digits = text[percentMatch].dropLast().trimmingCharacters(in: .whitespaces)
            if let value = Int(digits), (10...95).contains(value) {
                quality = value
            }
        }
        let outputDir = images[0].deletingLastPathComponent().appendingPathComponent("Compressed", isDirectory: true)
        return .compressImages(files: images, qualityPercent: quality, outputDirectory: outputDir)
    }

    private func parseRename(_ text: String, files: [URL]) -> ChorePlan? {
        guard text.contains("rename") || text.contains("prefix") || text.contains("suffix") else {
            return nil
        }
        // "rename X to Y" pattern: find-replace across names.
        if let range = text.range(of: #"rename\s+(.+?)\s+to\s+(.+)$"#, options: .regularExpression) {
            let matched = String(text[range])
            let parts = matched.components(separatedBy: .whitespaces)
            if let toIndex = parts.lastIndex(of: "to"), toIndex > 1, toIndex < parts.count - 1 {
                let find = parts[1..<toIndex].joined(separator: " ")
                let replace = parts[(toIndex + 1)...].joined(separator: " ")
                if !find.isEmpty {
                    return .rename(files: files, pattern: RenamePattern(kind: .findReplace(find: find, replace: replace)))
                }
            }
        }
        // "prefix with X" / "add prefix X"
        if let range = text.range(of: #"prefix\s+(?:with\s+)?[\"']?([^\"']+?)[\"']?$"#, options: .regularExpression) {
            let prefix = String(text[range]).replacingOccurrences(of: #"^prefix\s+(?:with\s+)?"#, with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !prefix.isEmpty {
                return .rename(files: files, pattern: RenamePattern(kind: .addPrefix(prefix)))
            }
        }
        if let range = text.range(of: #"suffix\s+(?:with\s+)?[\"']?([^\"']+?)[\"']?$"#, options: .regularExpression) {
            let suffix = String(text[range]).replacingOccurrences(of: #"^suffix\s+(?:with\s+)?"#, with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !suffix.isEmpty {
                return .rename(files: files, pattern: RenamePattern(kind: .addSuffix(suffix)))
            }
        }
        return nil
    }

    private func parseMove(_ text: String, files: [URL]) -> ChorePlan? {
        guard text.contains("move") || text.contains("put") || text.contains("file away") else {
            return nil
        }
        // "move to <folder>": folder must be one of the well-known names for the
        // deterministic parser; arbitrary paths are the model parser's job.
        let knownFolders: [(name: String, path: String)] = [
            ("desktop", "Desktop"), ("documents", "Documents"), ("downloads", "Downloads"),
            ("pictures", "Pictures"), ("movies", "Movies"), ("music", "Music")
        ]
        for folder in knownFolders {
            if text.contains(folder.name) {
                let home = files[0].deletingLastPathComponent().path.hasPrefix("/Users/")
                    ? URL(fileURLWithPath: files[0].path.components(separatedBy: "/").prefix(3).joined(separator: "/"))
                    : URL(fileURLWithPath: NSHomeDirectory())
                let destination = home.appendingPathComponent(folder.path, isDirectory: true)
                return .move(files: files, destination: destination)
            }
        }
        return nil
    }

    private func archiveName(from text: String) -> String? {
        fileNameArgument(from: text)
    }

    /// "as Name" / "called Name" / "named Name" — explicit output naming.
    private func fileNameArgument(from text: String) -> String? {
        if let range = text.range(of: #"(?:as|called|named)\s+[\"']?([A-Za-z0-9 _-]+?)[\"']?(?:\s|$)"#, options: .regularExpression) {
            var name = String(text[range])
            for prefix in ["as ", "called ", "named "] {
                if name.hasPrefix(prefix) {
                    name = String(name.dropFirst(prefix.count))
                    break
                }
            }
            let cleaned = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).replacingOccurrences(of: " ", with: " ")
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }

    private func siblingOutputURL(for files: [URL], name: String, ext: String) -> URL {
        files[0].deletingLastPathComponent().appendingPathComponent("\(name).\(ext)")
    }
}
