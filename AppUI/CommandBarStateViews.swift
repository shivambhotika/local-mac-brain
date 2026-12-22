import SwiftUI
import Engine
import DesignSystem

/// Renders grounded `?` Ask responses matching Docs/design/02-command-bar-ask.png:
/// big 26 pt headline answer + 15 pt prose with citation keycaps on the left,
/// 270 pt Sources column on the right, and "No source, no answer" footer.
public struct AskResultView: View {
    public let isLoading: Bool
    public let response: AskResponse?
    public let tierLabel: String
    public let onOpenSource: (AskResponse.Source) -> Void
    public let onSearchFile: (String) -> Void
    public var onBackToSearch: (() -> Void)? = nil

    @State private var selectedSourceIndex = 0

    public init(
        isLoading: Bool,
        response: AskResponse?,
        tierLabel: String,
        onOpenSource: @escaping (AskResponse.Source) -> Void,
        onSearchFile: @escaping (String) -> Void,
        onBackToSearch: (() -> Void)? = nil
    ) {
        self.isLoading = isLoading
        self.response = response
        self.tierLabel = tierLabel
        self.onOpenSource = onOpenSource
        self.onSearchFile = onSearchFile
        self.onBackToSearch = onBackToSearch
    }

    public var body: some View {
        VStack(spacing: 0) {
            if isLoading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Checking your indexed files…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            } else if let response {
                switch response.outcome {
                case .answered(let answer):
                    HStack(alignment: .top, spacing: 0) {
                        // Left column: headline answer + cited prose
                        VStack(alignment: .leading, spacing: 14) {
                            if let headline = answer.sentences.first?.text {
                                Text(headline)
                                    .font(DesignSystem.answerFont)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }

                            if answer.sentences.count > 1 {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(Array(answer.sentences.dropFirst().enumerated()), id: \.offset) { _, sentence in
                                        citedSentenceRow(sentence, sources: answer.sources)
                                    }
                                }
                            } else if let first = answer.sentences.first, !first.citations.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(first.citations, id: \.self) { index in
                                        citationKeycap(index: index, sources: answer.sources)
                                    }
                                }
                            }

                            Spacer(minLength: 16)

                            Text("Answered on this Mac (\(tierLabel)). Only sources listed were used.")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(22)
                        .frame(maxWidth: .infinity, minHeight: 260, alignment: .topLeading)

                        Divider().overlay(DesignSystem.hairline)

                        // Right column: 270 pt Sources list
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Sources · \(answer.sources.count)")
                                .font(DesignSystem.sectionLabelFont)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 4)

                            ScrollView {
                                VStack(spacing: 4) {
                                    ForEach(Array(answer.sources.enumerated()), id: \.element.id) { idx, source in
                                        Button {
                                            selectedSourceIndex = idx
                                            onOpenSource(source)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 3) {
                                                HStack(spacing: 6) {
                                                    Text("\(source.index)")
                                                        .font(DesignSystem.keycapFont)
                                                        .foregroundStyle(DesignSystem.accentText)
                                                    Text(source.fileName)
                                                        .font(.system(size: 12.5, weight: .medium))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                }
                                                let loc = FileKindVisuals.locationBadge(
                                                    page: source.pageNumber,
                                                    lineStart: source.lineStart,
                                                    mediaTimestampMs: source.mediaTimestampMs
                                                )
                                                Text(loc.map { "\($0) · \((source.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))" }
                                                     ?? (source.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                            .background(selectedSourceIndex == idx ? DesignSystem.rowSelected : .clear)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(16)
                        .frame(width: 270, alignment: .topLeading)
                    }
                    .frame(minHeight: 260, maxHeight: 360)

                case .abstained(let closestFiles):
                    VStack(alignment: .leading, spacing: 10) {
                        Text("I couldn't find that.")
                            .font(DesignSystem.answerFont)
                            .foregroundStyle(.primary)
                        Text("Nothing in your indexed files matched closely enough to answer with sources.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        if !closestFiles.isEmpty {
                            Text("Closest files")
                                .font(DesignSystem.sectionLabelFont)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                            ForEach(closestFiles, id: \.self) { name in
                                Button {
                                    onSearchFile(name)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "doc")
                                            .foregroundStyle(.secondary)
                                        Text(name)
                                            .font(.system(size: 13))
                                        Spacer()
                                        Text("Search")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(DesignSystem.rowSelected)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)

                case .unanswerable:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Couldn't verify citations.")
                            .font(DesignSystem.answerFont)
                        Text("Matching files were found, but no cited passage could be verified.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ask anything across your indexed files.")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.primary)
                    Text("Every sentence links straight to the file and page it came from. Nothing leaves your Mac.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(22)
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
            }

            Divider().overlay(DesignSystem.hairline)

            // DESIGN.md §4 footer
            HStack(spacing: 10) {
                Text("No source, no answer")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                Spacer()
                if case .answered(let answer) = response?.outcome,
                   answer.sources.indices.contains(selectedSourceIndex) {
                    Button {
                        onOpenSource(answer.sources[selectedSourceIndex])
                    } label: {
                        HStack(spacing: 4) {
                            Text("Open source")
                            DesignSystem.Keycap("↵")
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                if let onBackToSearch {
                    Button(action: onBackToSearch) {
                        HStack(spacing: 4) {
                            Text("Back to search")
                            DesignSystem.Keycap("Esc")
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
        }
    }

    private func citedSentenceRow(_ sentence: AskResponse.Sentence, sources: [AskResponse.Source]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(sentence.text)
                .font(.system(size: 14.5))
                .foregroundStyle(.primary.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            ForEach(sentence.citations, id: \.self) { index in
                citationKeycap(index: index, sources: sources)
            }
        }
    }

    private func citationKeycap(index: Int, sources: [AskResponse.Source]) -> some View {
        Button {
            if let source = sources.first(where: { $0.index == index }) {
                onOpenSource(source)
            }
        } label: {
            Text("\(index)")
                .font(DesignSystem.keycapFont)
                .foregroundStyle(DesignSystem.accentText)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(DesignSystem.hairline, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

/// Renders a dry-run `ChorePreview` table inside `>` Do mode.
/// Nothing touches disk until the user explicitly confirms.
public struct DoPreviewView: View {
    public let preview: ChorePreview?
    public let errorMessage: String?
    public let isRunning: Bool
    public let runTitle: String
    public let onRun: () -> Void
    public let onCancel: () -> Void

    public init(
        preview: ChorePreview?,
        errorMessage: String?,
        isRunning: Bool,
        onRun: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        runTitle: String = "Run Chore"
    ) {
        self.preview = preview
        self.errorMessage = errorMessage
        self.isRunning = isRunning
        self.runTitle = runTitle
        self.onRun = onRun
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let errorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Label(errorMessage, systemImage: "info.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text("Examples: “zip as Report”, “merge pdfs as Combined”, “convert to heic”, “compress to 60%”, “prefix with 2026-”, “move to Documents”.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let preview {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Dry run · \(preview.verb)")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text(DesignSystem.countString(preview.rows.count, singular: "file"))
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(.secondary)
                        if let delta = preview.estimatedSizeChangeBytes, delta != 0 {
                            let label = ByteCountFormatter.string(fromByteCount: abs(delta), countStyle: .file)
                            Text(delta < 0 ? "est. −\(label)" : "est. +\(label)")
                                .font(DesignSystem.monoFont)
                                .foregroundStyle(.green)
                        }
                    }

                    Text("Output: \(preview.outputLocation.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)

                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(Array(preview.rows.prefix(40).enumerated()), id: \.offset) { _, row in
                                HStack(spacing: 8) {
                                    Text((row.sourcePath as NSString).lastPathComponent)
                                        .font(.system(size: 12))
                                        .lineLimit(1)
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                    Text((row.resultPath as NSString).lastPathComponent)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(DesignSystem.accentText)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(row.detail)
                                        .font(DesignSystem.monoFont)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(DesignSystem.rowSelected)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    }
                    .frame(maxHeight: 200)

                    ForEach(preview.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }

                    HStack {
                        Text("Recorded in Action Ledger · undoable with ⌘Z")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Button("Cancel", action: onCancel)
                        Button(isRunning ? "Running…" : runTitle) {
                            onRun()
                        }
                        .buttonStyle(DesignSystem.OreButtonStyle())
                        .disabled(isRunning)
                    }
                }
                .padding(20)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Type a file chore to preview it before anything changes.")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                    Text("Uses native Apple Silicon HEIC, PDFKit, and ditto. Every run is undoable.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
