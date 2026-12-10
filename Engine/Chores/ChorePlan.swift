import Foundation

/// The typed contract between language models and file mutation (SPEC: the model only
/// turns the request into a typed plan; execution is deterministic code, never
/// model-generated code). Every case carries exactly the files it will touch, which is
/// what makes the eval gate "zero plans that touch files outside the request" enforceable.
public enum ChorePlan: Sendable, Equatable {
    /// Move files into a destination folder (the folder itself is never mutated).
    case move(files: [URL], destination: URL)
    /// Pattern rename: find/replace in the file name, or prefix/suffix addition.
    case rename(files: [URL], pattern: RenamePattern)
    /// Merge PDFs in the given order into one output file.
    case mergePDFs(files: [URL], output: URL)
    /// Convert images to a different format, written into outputDirectory.
    case convertImages(files: [URL], format: ImageConversionFormat, outputDirectory: URL)
    /// Recompress images at a quality percentage, written into outputDirectory.
    case compressImages(files: [URL], qualityPercent: Int, outputDirectory: URL)
    /// Zip files into one archive.
    case zip(files: [URL], output: URL)

    /// Every file the plan reads or mutates — the scope contract.
    public var touchedFiles: [URL] {
        switch self {
        case .move(let files, _), .rename(let files, _), .mergePDFs(let files, _),
             .convertImages(let files, _, _), .compressImages(let files, _, _), .zip(let files, _):
            return files
        }
    }

    public var verb: String {
        switch self {
        case .move: return "Move"
        case .rename: return "Rename"
        case .mergePDFs: return "Merge PDFs"
        case .convertImages: return "Convert images"
        case .compressImages: return "Compress images"
        case .zip: return "Zip"
        }
    }
}

public struct RenamePattern: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case findReplace(find: String, replace: String)
        case addPrefix(String)
        case addSuffix(String)  // inserted before the extension
    }
    public var kind: Kind

    /// Produces the new file name, or nil when the pattern changes nothing
    /// (a rename that renames nothing is a validation error, not a no-op).
    public func apply(to fileName: String) -> String? {
        let ext = (fileName as NSString).pathExtension
        let stem = ext.isEmpty ? fileName : (fileName as NSString).deletingPathExtension
        let result: String
        switch kind {
        case .findReplace(let find, let replace):
            guard !find.isEmpty, fileName.contains(find) else {
                return nil
            }
            result = fileName.replacingOccurrences(of: find, with: replace)
        case .addPrefix(let prefix):
            guard !prefix.isEmpty else {
                return nil
            }
            result = prefix + fileName
        case .addSuffix(let suffix):
            guard !suffix.isEmpty else {
                return nil
            }
            result = ext.isEmpty ? stem + suffix : stem + suffix + "." + ext
        }
        return result == fileName ? nil : result
    }
}

public enum ImageConversionFormat: String, Sendable, Equatable, CaseIterable {
    case png
    case jpeg
    case heic

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        }
    }
}

/// What the user confirms before anything executes (SPEC: files, results, output
/// location, size change). Computed without touching disk state beyond reads.
public struct ChorePreview: Sendable, Equatable {
    public struct FileRow: Sendable, Equatable, Identifiable {
        public var id: String { sourcePath }
        public var sourcePath: String
        public var resultPath: String
        public var detail: String
    }

    public var verb: String
    public var rows: [FileRow]
    public var outputLocation: String
    /// Negative means the output should be smaller (compression); nil when unknown.
    public var estimatedSizeChangeBytes: Int64?
    /// Problems that don't block execution but the user should see (e.g. a file
    /// already matching the rename pattern will be skipped).
    public var warnings: [String]

    public var fileCount: Int {
        rows.count
    }
}
