import SwiftUI
import Engine
import DesignSystem

/// Renders grounded `?` Ask responses in the Command Bar with clickable `[n]`
/// citation pills and honest abstention states.
public struct AskResultView: View {
    public let isLoading: Bool
    public let response: AskResponse?
    public let tierLabel: String
    public let onOpenSource: (AskResponse.Source) -> Void
    public let onSearchFile: (String) -> Void

    public init(
        isLoading: Bool,
        response: AskResponse?,
        tierLabel: String,
        onOpenSource: @escaping (AskResponse.Source) -> Void,
        onSearchFile: @escaping (String) -> Void
    ) {
        self.isLoading = isLoading
        self.response = response
        self.tierLabel = tierLabel
        self.onOpenSource = onOpenSource
        self.onSearchFile = onSearchFile
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11))
                        .foregroundStyle(DesignSystem.accentText)
                    Text(tierLabel)
                        .font(DesignSystem.sectionLabelFont)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Every sentence verified against sources")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }

                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Checking your indexed files…")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 20)
                } else if let response {
                    switch response.outcome {
                    case .answered(let answer):
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(answer.sentences.enumerated()), id: \.offset) { _, sentence in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(sentence.text)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                    ForEach(sentence.citations, id: \.self) { index in
                                        if let source = answer.sources.first(where: { $0.index == index }) {
                                            Button {
                                                onOpenSource(source)
                                            } label: {
                                                Text("[\(index)]")
                                                    .font(DesignSystem.monoFont)
                                                    .foregroundStyle(DesignSystem.accentText)
                                                    .padding(.horizontal, 4)
                                                    .padding(.vertical, 1)
                                                    .background(DesignSystem.ore.opacity(0.16))
                                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                            }
                                            .buttonStyle(.plain)
                                            .help("Open \(source.fileName)")
                                        }
                                    }
                                }
                            }
                        }

                        if !answer.sources.isEmpty {
                            Divider().overlay(DesignSystem.hairline)
                            Text("Sources")
                                .font(DesignSystem.sectionLabelFont)
                                .foregroundStyle(.tertiary)
                            VStack(spacing: 4) {
                                ForEach(answer.sources) { source in
                                    Button {
                                        onOpenSource(source)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Text("[\(source.index)]")
                                                .font(DesignSystem.monoFont)
                                                .foregroundStyle(DesignSystem.accentText)
                                                .frame(width: 28, alignment: .leading)
                                            Text(source.fileName)
                                                .font(.system(size: 12, weight: .medium))
                                                .lineLimit(1)
                                            if let badge = FileKindVisuals.locationBadge(
                                                page: source.pageNumber,
                                                lineStart: source.lineStart,
                                                mediaTimestampMs: source.mediaTimestampMs
                                            ) {
                                                Text(badge)
                                                    .font(DesignSystem.monoFont)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Text((source.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                                .font(DesignSystem.monoFont)
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(Color.primary.opacity(0.03))
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                    case .abstained(let closestFiles):
                        VStack(alignment: .leading, spacing: 8) {
                            Label("I couldn't find a confident answer in your indexed files.", systemImage: "questionmark.circle")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            if !closestFiles.isEmpty {
                                Text("Closest files")
                                    .font(DesignSystem.sectionLabelFont)
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 4)
                                ForEach(closestFiles, id: \.self) { name in
                                    Button {
                                        onSearchFile(name)
                                    } label: {
                                        HStack {
                                            Image(systemName: "doc")
                                                .foregroundStyle(.secondary)
                                            Text(name)
                                                .font(.system(size: 12))
                                            Spacer()
                                            Text("Search")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(Color.primary.opacity(0.03))
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                    case .unanswerable:
                        Text("I found matching files, but couldn't verify citations for an answer. Try opening the files directly.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ask anything across your indexed files.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        Text("Press ↵ to search passages and verify citations. Nothing leaves your Mac.")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 12)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 380)
    }
}

/// Renders a dry-run `ChorePreview` table inside `>` Do mode.
/// Nothing touches disk until the user explicitly confirms.
public struct DoPreviewView: View {
    public let preview: ChorePreview?
    public let errorMessage: String?
    public let isRunning: Bool
    public let onRun: () -> Void
    public let onCancel: () -> Void
    public let runTitle: String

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
        self.onRun = onRun
        self.onCancel = onCancel
        self.runTitle = runTitle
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
                .padding(16)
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
                                .foregroundStyle(delta < 0 ? .green : .secondary)
                        }
                    }

                    Text("Output: \(preview.outputLocation.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)

                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(Array(preview.rows.enumerated()), id: \.offset) { _, row in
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
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.03))
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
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
                        Text("Recorded in Action Ledger · fully undoable with ⌘Z")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                        Button(isRunning ? "Running…" : runTitle) {
                            onRun()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunning)
                    }
                }
                .padding(16)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Type a file chore to preview it before anything changes.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text("Chores run on your currently matched files (or indexed files matching the request). Uses native HEIC, PDFKit, and ditto.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
