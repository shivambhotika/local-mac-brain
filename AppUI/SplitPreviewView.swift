import SwiftUI
import AppKit
import PDFKit
import QuickLookUI
import AVKit
import DesignSystem

/// Maps file extensions to clean native SF Symbols and semantic icon tints.
public enum FileKindVisuals {
    public static func iconAndTint(for fileName: String) -> (icon: String, tint: Color) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let lower = fileName.lowercased()
        if lower.hasPrefix("screenshot ") || lower.hasPrefix("screen shot ") || lower.hasPrefix("cleanshot ") {
            return ("camera.viewfinder", .purple)
        }
        switch ext {
        case "pdf":
            return ("doc.richtext", .red)
        case "png", "jpg", "jpeg", "heic", "webp", "tiff", "gif", "bmp":
            return ("photo", .indigo)
        case "mp4", "mov", "mkv", "avi", "m4v":
            return ("film", .orange)
        case "mp3", "m4a", "wav", "flac", "aac":
            return ("waveform", .pink)
        case "swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "c", "cpp", "h", "json", "yaml", "yml", "toml", "sql", "sh":
            return ("chevron.left.forwardslash.chevron.right", .teal)
        case "md", "txt", "rtf", "doc", "docx", "pages":
            return ("doc.text", .blue)
        case "csv", "xlsx", "xls", "numbers":
            return ("tablecells", .green)
        case "zip", "tar", "gz", "dmg", "pkg":
            return ("shippingbox", .gray)
        default:
            return ("doc", .secondary)
        }
    }

    public static func shortBadge(for fileName: String) -> String? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return "PDF"
        case "png": return "PNG"
        case "jpg", "jpeg": return "JPG"
        case "heic": return "HEIC"
        case "xlsx", "xls", "csv": return "XLS"
        case "docx", "doc": return "DOC"
        case "key": return "KEY"
        case "mp4", "mov", "m4v": return "MOV"
        case "mp3", "m4a", "wav": return "AUD"
        case "zip", "dmg", "pkg": return "ZIP"
        case "md", "txt": return "TXT"
        default: return nil
        }
    }

    public static func locationBadge(page: Int?, lineStart: Int?, mediaTimestampMs: Int?) -> String? {
        if let page {
            return "p. \(page)"
        }
        if let ms = mediaTimestampMs {
            let seconds = ms / 1000
            let mins = seconds / 60
            let secs = seconds % 60
            return String(format: "%d:%02d", mins, secs)
        }
        if let lineStart {
            return "L\(lineStart)"
        }
        return nil
    }
}

/// Native right-hand split preview pane for the Command Bar.
/// Uses PDFKit for page-accurate jumps on PDFs and QuickLookUI (`QLPreviewView`)
/// for everything else, keeping rendering 100% native and hardware-accelerated.
public struct SplitPreviewView: View {
    public let path: String
    public let fileName: String
    public let snippet: String?
    public let pageNumber: Int?
    public let lineStart: Int?
    public let mediaTimestampMs: Int?
    public let onOpen: () -> Void
    public let onReveal: () -> Void

    public init(
        path: String,
        fileName: String,
        snippet: String?,
        pageNumber: Int? = nil,
        lineStart: Int? = nil,
        mediaTimestampMs: Int? = nil,
        onOpen: @escaping () -> Void,
        onReveal: @escaping () -> Void
    ) {
        self.path = path
        self.fileName = fileName
        self.snippet = snippet
        self.pageNumber = pageNumber
        self.lineStart = lineStart
        self.mediaTimestampMs = mediaTimestampMs
        self.onOpen = onOpen
        self.onReveal = onReveal
    }

    private var url: URL { URL(fileURLWithPath: path) }
    private var isPDF: Bool { url.pathExtension.lowercased() == "pdf" }
    private var isMedia: Bool {
        ["mp4", "mov", "m4v", "mp3", "m4a", "wav", "aac"].contains(url.pathExtension.lowercased())
    }
    private var locationBadge: String? {
        FileKindVisuals.locationBadge(page: pageNumber, lineStart: lineStart, mediaTimestampMs: mediaTimestampMs)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Text(fileName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let locationBadge {
                    Text(locationBadge)
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(DesignSystem.accentText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(DesignSystem.ore.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                Spacer()
                Button(action: onReveal) {
                    Image(systemName: "folder")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Show in Finder (⌘↵)")
                Button(action: onOpen) {
                    Image(systemName: "arrow.up.forward.square")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open (↵)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().overlay(DesignSystem.hairline)

            // Native preview surface
            Group {
                if FileManager.default.fileExists(atPath: path) {
                    if isPDF {
                        PDFJumpPreview(url: url, pageNumber: pageNumber)
                    } else if isMedia, mediaTimestampMs != nil {
                        MediaJumpPreview(url: url, timestampMs: mediaTimestampMs ?? 0)
                    } else {
                        QuickLookNativePreview(url: url)
                    }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "externaldrive.badge.xmark")
                            .font(.system(size: 20))
                            .foregroundStyle(.tertiary)
                        Text("File unavailable or drive unplugged")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            if let snippet, !snippet.isEmpty {
                Divider().overlay(DesignSystem.hairline)
                Text(snippet)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.black.opacity(0.03))
    }
}

/// PDFKit wrapper that jumps straight to the matched 1-based page number.
struct PDFJumpPreview: NSViewRepresentable {
    let url: URL
    let pageNumber: Int?

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .clear
        return view
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        if pdfView.document?.documentURL != url {
            pdfView.document = PDFDocument(url: url)
        }
        if let pageNumber,
           pageNumber >= 1,
           let doc = pdfView.document,
           pageNumber <= doc.pageCount,
           let page = doc.page(at: pageNumber - 1) {
            pdfView.go(to: page)
        }
    }
}

/// QuickLookUI wrapper for zero-overhead native previewing of images, docs, code, and media.
struct QuickLookNativePreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.previewItem = url as QLPreviewItem
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url {
            view.previewItem = url as QLPreviewItem
        }
    }
}

/// AVKit wrapper that seeks directly to a matched audio/video transcript timestamp.
struct MediaJumpPreview: NSViewRepresentable {
    let url: URL
    let timestampMs: Int

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        let player = AVPlayer(url: url)
        view.player = player
        let target = CMTime(value: Int64(timestampMs), timescale: 1000)
        player.seek(to: target)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        let currentAssetURL = (view.player?.currentItem?.asset as? AVURLAsset)?.url
        if currentAssetURL != url {
            let player = AVPlayer(url: url)
            view.player = player
        }
        let target = CMTime(value: Int64(timestampMs), timescale: 1000)
        view.player?.seek(to: target)
    }
}
