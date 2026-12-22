import Foundation
import PDFKit
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Validates, previews and executes chore plans. Execution is deterministic code
/// through ActionLedger — moves and renames use executeMoves, creations write to a
/// staging folder first and land through executeCreation so undo covers them. Nothing
/// a model produces is ever executed as code; the plan enum is the whole vocabulary.
public final class ChoreExecutor: @unchecked Sendable {
    private let ledger: ActionLedger
    private let fileManager = FileManager.default

    public init(ledger: ActionLedger) {
        self.ledger = ledger
    }

    public enum ValidationError: Error, Equatable {
        case noFiles
        case fileMissing(String)
        case nothingChanges
        case wrongFileType(String, expected: String)
        case qualityOutOfRange
    }

    // MARK: - Preview

    /// Reads disk state but never writes. Size estimates are honest: exact for moves,
    /// heuristic for compression, unknown where the transform decides.
    public func preview(_ plan: ChorePlan) throws -> ChorePreview {
        try validate(plan)
        switch plan {
        case .move(let files, let destination):
            return ChorePreview(
                verb: plan.verb,
                rows: files.map { file in
                    ChorePreview.FileRow(
                        sourcePath: file.path,
                        resultPath: destination.appendingPathComponent(file.lastPathComponent).path,
                        detail: sizeDetail(for: file)
                    )
                },
                outputLocation: destination.path,
                estimatedSizeChangeBytes: 0,
                warnings: collisionWarnings(files: files, names: files.map(\.lastPathComponent))
            )
        case .rename(let files, let pattern):
            var rows: [ChorePreview.FileRow] = []
            var skipped = 0
            for file in files {
                if let newName = pattern.apply(to: file.lastPathComponent) {
                    rows.append(ChorePreview.FileRow(
                        sourcePath: file.path,
                        resultPath: file.deletingLastPathComponent().appendingPathComponent(newName).path,
                        detail: sizeDetail(for: file)
                    ))
                } else {
                    skipped += 1
                }
            }
            var warnings = collisionWarnings(files: files, names: rows.map { URL(fileURLWithPath: $0.resultPath).lastPathComponent })
            if skipped > 0 {
                warnings.append("\(skipped) file(s) don't match the pattern and will be skipped")
            }
            return ChorePreview(
                verb: plan.verb,
                rows: rows,
                outputLocation: files[0].deletingLastPathComponent().path,
                estimatedSizeChangeBytes: 0,
                warnings: warnings
            )
        case .mergePDFs(let files, let output):
            return ChorePreview(
                verb: plan.verb,
                rows: files.map { file in
                    ChorePreview.FileRow(sourcePath: file.path, resultPath: output.path, detail: pageCountDetail(for: file))
                },
                outputLocation: output.path,
                estimatedSizeChangeBytes: nil,
                warnings: []
            )
        case .convertImages(let files, let format, let outputDirectory):
            return ChorePreview(
                verb: plan.verb,
                rows: files.map { file in
                    let stem = file.deletingPathExtension().lastPathComponent
                    return ChorePreview.FileRow(
                        sourcePath: file.path,
                        resultPath: outputDirectory.appendingPathComponent(stem + "." + format.fileExtension).path,
                        detail: sizeDetail(for: file)
                    )
                },
                outputLocation: outputDirectory.path,
                estimatedSizeChangeBytes: nil,
                warnings: []
            )
        case .compressImages(let files, let qualityPercent, let outputDirectory):
            let totalSize = files.reduce(Int64(0)) { $0 + fileSize($1) }
            // JPEG at quality q is typically 10-25% of a PNG original; the estimate
            // is deliberately conservative so the preview never overpromises.
            let estimate = Int64(Double(totalSize) * Double(qualityPercent) / 100.0 * 0.35) - totalSize
            return ChorePreview(
                verb: plan.verb,
                rows: files.map { file in
                    ChorePreview.FileRow(
                        sourcePath: file.path,
                        resultPath: outputDirectory.appendingPathComponent(file.lastPathComponent).path,
                        detail: sizeDetail(for: file)
                    )
                },
                outputLocation: outputDirectory.path,
                estimatedSizeChangeBytes: estimate,
                warnings: []
            )
        case .zip(let files, let output):
            let totalSize = files.reduce(Int64(0)) { $0 + fileSize($1) }
            return ChorePreview(
                verb: plan.verb,
                rows: files.map { file in
                    ChorePreview.FileRow(sourcePath: file.path, resultPath: output.path, detail: sizeDetail(for: file))
                },
                outputLocation: output.path,
                estimatedSizeChangeBytes: -totalSize / 3,  // rough zip heuristic, labelled estimate
                warnings: []
            )
        }
    }

    // MARK: - Validation

    /// The scope gate: every file must exist and the plan must change something.
    /// Type constraints are enforced per chore so a PDF merge never silently drops
    /// a non-PDF the user thought was included.
    public func validate(_ plan: ChorePlan) throws {
        let files = plan.touchedFiles
        guard !files.isEmpty else {
            throw ValidationError.noFiles
        }
        for file in files {
            guard fileManager.fileExists(atPath: file.path) else {
                throw ValidationError.fileMissing(file.path)
            }
        }
        switch plan {
        case .rename(let files, let pattern):
            if files.allSatisfy({ pattern.apply(to: $0.lastPathComponent) == nil }) {
                throw ValidationError.nothingChanges
            }
        case .mergePDFs(let files, _):
            for file in files where file.pathExtension.lowercased() != "pdf" {
                throw ValidationError.wrongFileType(file.lastPathComponent, expected: "pdf")
            }
        case .compressImages(_, let quality, _):
            guard (1...100).contains(quality) else {
                throw ValidationError.qualityOutOfRange
            }
        default:
            break
        }
    }

    // MARK: - Execution

    /// Executes after user confirmation. Returns the ledger batch for undo. Atomicity
    /// contract: creations write staging files first; a transform failure mid-batch
    /// leaves previously-created files in place and the batch undoable — never half
    /// written output at the destination.
    @discardableResult
    public func execute(_ plan: ChorePlan, intentDescription: String) throws -> UUID {
        try validate(plan)
        switch plan {
        case .move(let files, let destination):
            let plans = files.map {
                MovePlan(source: $0, destination: destination.appendingPathComponent($0.lastPathComponent))
            }
            return try ledger.executeMoves(plans, intentDescription: intentDescription)
        case .rename(let files, let pattern):
            var plans: [MovePlan] = []
            for file in files {
                if let newName = pattern.apply(to: file.lastPathComponent) {
                    plans.append(MovePlan(source: file, destination: file.deletingLastPathComponent().appendingPathComponent(newName)))
                }
            }
            return try ledger.executeMoves(plans, intentDescription: intentDescription)
        case .mergePDFs(let files, let output):
            return try executeCreationTransform(intentDescription: intentDescription, destination: output) { staging in
                try Self.mergePDFs(files: files, into: staging)
            }
        case .convertImages(let files, let format, let outputDirectory):
            // One creation batch per file would spam history; the batch holds every
            // output so undo reverts the whole chore at once.
            var creationPlans: [ActionLedger.CreationPlan] = []
            let stagingRoot = try makeStagingRoot()
            for file in files {
                let stem = file.deletingPathExtension().lastPathComponent
                let staging = stagingRoot.appendingPathComponent(stem + "." + format.fileExtension)
                try Self.convertImage(at: file, to: format, output: staging)
                creationPlans.append(.init(staging: staging, destination: outputDirectory.appendingPathComponent(stem + "." + format.fileExtension)))
            }
            return try ledger.executeCreation(creationPlans, intentDescription: intentDescription)
        case .compressImages(let files, let qualityPercent, let outputDirectory):
            var creationPlans: [ActionLedger.CreationPlan] = []
            let stagingRoot = try makeStagingRoot()
            for file in files {
                let staging = stagingRoot.appendingPathComponent(file.lastPathComponent)
                try Self.compressImage(at: file, qualityPercent: qualityPercent, output: staging)
                creationPlans.append(.init(staging: staging, destination: outputDirectory.appendingPathComponent(file.lastPathComponent)))
            }
            return try ledger.executeCreation(creationPlans, intentDescription: intentDescription)
        case .zip(let files, let output):
            return try executeCreationTransform(intentDescription: intentDescription, destination: output) { staging in
                try Self.zip(files: files, into: staging)
            }
        }
    }

    private func executeCreationTransform(intentDescription: String, destination: URL, transform: (URL) throws -> Void) throws -> UUID {
        let stagingRoot = try makeStagingRoot()
        let staging = stagingRoot.appendingPathComponent(destination.lastPathComponent)
        try transform(staging)
        return try ledger.executeCreation([.init(staging: staging, destination: destination)], intentDescription: intentDescription)
    }

    /// Staging lives in a temp folder — never in the user's folders, matching the
    /// fixture discipline. executeCreation moves the staged file into place.
    private func makeStagingRoot() throws -> URL {
        let root = fileManager.temporaryDirectory.appendingPathComponent("dowse-chore-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    // MARK: - Deterministic transforms

    static func mergePDFs(files: [URL], into output: URL) throws {
        let merged = PDFDocument()
        var pageIndex = 0
        for file in files {
            guard let document = PDFDocument(url: file) else {
                throw ValidationError.wrongFileType(file.lastPathComponent, expected: "readable pdf")
            }
            for index in 0..<document.pageCount {
                if let page = document.page(at: index)?.copy() as? PDFPage {
                    merged.insert(page, at: pageIndex)
                    pageIndex += 1
                }
            }
        }
        guard merged.pageCount > 0, merged.write(to: output) else {
            throw ValidationError.nothingChanges
        }
    }

    static func convertImage(at file: URL, to format: ImageConversionFormat, output: URL) throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ValidationError.wrongFileType(file.lastPathComponent, expected: "readable image")
        }
        let utType: UTType = switch format {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        }
        // Hardware-accelerated ImageIO destination supports native Apple Silicon HEIC,
        // PNG, and JPEG encoding without falling back to an unintended format.
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, utType.identifier as CFString, 1, nil) else {
            throw ValidationError.nothingChanges
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ValidationError.nothingChanges
        }
    }

    static func compressImage(at file: URL, qualityPercent: Int, output: URL) throws {
        guard let image = NSImage(contentsOf: file), let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
            throw ValidationError.wrongFileType(file.lastPathComponent, expected: "readable image")
        }
        // JPEG recompression is the dependable size win across all input types.
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: NSNumber(value: Double(qualityPercent) / 100.0)]) else {
            throw ValidationError.nothingChanges
        }
        try data.write(to: output, options: .atomic)
    }

    /// ditto is the deterministic system archiver — no shell strings, fixed argument
    /// list, exit status checked. It refuses multiple sources, so multi-file zips
    /// first hardlink everything into one staging folder named after the archive;
    /// unzipping then produces a tidy single folder rather than scattered files.
    static func zip(files: [URL], into output: URL) throws {
        var sources = files
        var stagingRoot: URL?
        if files.count > 1 {
            let folderName = output.deletingPathExtension().lastPathComponent
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("dowse-zip-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent(folderName, isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            for file in files {
                try FileManager.default.linkItem(at: file, to: staging.appendingPathComponent(file.lastPathComponent))
            }
            sources = [staging]
            stagingRoot = staging
        }
        defer {
            if let stagingRoot {
                try? FileManager.default.removeItem(at: stagingRoot.deletingLastPathComponent())
            }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc"] + sources.map(\.path) + [output.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: output.path) else {
            throw ValidationError.nothingChanges
        }
    }

    // MARK: - Details

    private func sizeDetail(for file: URL) -> String {
        let size = fileSize(file)
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private func pageCountDetail(for file: URL) -> String {
        guard let document = PDFDocument(url: file) else {
            return "unreadable"
        }
        return document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages"
    }

    private func fileSize(_ file: URL) -> Int64 {
        (try? fileManager.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
    }

    private func collisionWarnings(files: [URL], names: [String]) -> [String] {
        var seen = Set<String>()
        var duplicates = 0
        for name in names {
            if !seen.insert(name.lowercased()).inserted {
                duplicates += 1
            }
        }
        return duplicates > 0 ? ["\(duplicates) name collision(s) — those files will error rather than overwrite"] : []
    }
}
