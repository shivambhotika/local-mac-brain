import SwiftUI
import AppKit
import UniformTypeIdentifiers
import GRDB
import Engine
import AppUI
import DesignSystem

// MARK: - Live Cleanup View

struct LiveCleanupView: View {
    @ObservedObject var state: DowseAppState
    @State private var findings: CleanupAnalyzer.Findings?
    @State private var selectedTileID = "duplicates"
    @State private var selectedPaths = Set<String>()
    @State private var undoBatchID: UUID?
    @State private var undoStripText: String?
    @State private var isScanning = false

    private var tiles: [CleanupTile] {
        guard let findings else {
            return [
                CleanupTile(id: "duplicates", title: "Duplicates", detail: isScanning ? "Scanning…" : "—"),
                CleanupTile(id: "near", title: "Near-duplicates", detail: isScanning ? "Scanning…" : "—"),
                CleanupTile(id: "installers", title: "Old installers", detail: isScanning ? "Scanning…" : "—"),
                CleanupTile(id: "screenshots", title: "Old screenshots", detail: isScanning ? "Scanning…" : "—")
            ]
        }
        let dupBytes = findings.duplicateGroups.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
        let instBytes = findings.redundantInstallers.reduce(Int64(0)) { $0 + $1.byteSize }
        let shotBytes = findings.oldScreenshots.reduce(Int64(0)) { $0 + $1.byteSize }
        return [
            CleanupTile(id: "duplicates", title: "Duplicates", detail: "\(findings.duplicateGroups.count) · \(Self.formatBytes(dupBytes))"),
            CleanupTile(id: "near", title: "Near-duplicates", detail: "\(findings.nearDuplicates.count) suggestions"),
            CleanupTile(id: "installers", title: "Old installers", detail: "\(findings.redundantInstallers.count) · \(Self.formatBytes(instBytes))"),
            CleanupTile(id: "screenshots", title: "Old screenshots", detail: "\(findings.oldScreenshots.count) · \(Self.formatBytes(shotBytes))")
        ]
    }

    private var currentFiles: [(file: CleanupAnalyzer.CleanupFile, detail: String)] {
        guard let findings else { return [] }
        switch selectedTileID {
        case "duplicates":
            return findings.duplicateGroups.flatMap { group in
                let keeper = group.files.first?.fileName ?? ""
                return group.files.dropFirst().map { file in
                    (file, "Keeps \(keeper)")
                }
            }
        case "near":
            return findings.nearDuplicates.map { pair in
                let pct = Int((pair.similarity * 100).rounded())
                return (pair.second, "Suggestion · \(pct)% similar to \(pair.first.fileName)")
            }
        case "installers":
            return findings.redundantInstallers.map { ($0, "Installed in /Applications") }
        case "screenshots":
            return findings.oldScreenshots.map { ($0, "Older than 90 days · text stays searchable") }
        default:
            return []
        }
    }

    private var selectedBytes: Int64 {
        currentFiles
            .filter { selectedPaths.contains($0.file.path) }
            .reduce(0) { $0 + $1.file.byteSize }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cleanup")
                        .font(DesignSystem.windowTitleFont)
                    Text("Duplicates, stale installers, and old screenshots. Everything goes to Trash and is undoable.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    refresh()
                } label: {
                    Label(isScanning ? "Scanning…" : "Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(isScanning)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            // Tiles
            HStack(spacing: 12) {
                ForEach(tiles) { tile in
                    Button {
                        selectedTileID = tile.id
                        selectedPaths.removeAll()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tile.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(tile.detail)
                                .font(DesignSystem.monoFont)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(selectedTileID == tile.id ? DesignSystem.ore.opacity(0.10) : Color.primary.opacity(0.03))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(selectedTileID == tile.id ? DesignSystem.ore : DesignSystem.hairline, lineWidth: selectedTileID == tile.id ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            if let undoStripText {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(undoStripText)
                        .font(.system(size: 12))
                    Spacer()
                    if let batchID = undoBatchID {
                        Button("Undo") {
                            _ = try? state.ledger.undo(batchID: batchID)
                            self.undoBatchID = nil
                            self.undoStripText = "Restored from Trash."
                            refresh()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.09))
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            Divider().overlay(DesignSystem.hairline)

            if currentFiles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text(findings == nil ? "Press Rescan to inspect indexed files." : "All clear in this category.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(currentFiles, id: \.file.id) { item in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { selectedPaths.contains(item.file.path) },
                            set: { checked in
                                if checked { selectedPaths.insert(item.file.path) }
                                else { selectedPaths.remove(item.file.path) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()

                        let visual = FileKindVisuals.iconAndTint(for: item.file.fileName)
                        Image(systemName: visual.icon)
                            .foregroundStyle(visual.tint)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.file.fileName)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                            Text("\(item.detail) · \((item.file.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                                .font(DesignSystem.monoFont)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(Self.formatBytes(item.file.byteSize))
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(.secondary)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.file.path)])
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }

            Divider().overlay(DesignSystem.hairline)

            // Footer
            HStack {
                Text("\(DesignSystem.countString(selectedPaths.count, singular: "file")) selected · \(Self.formatBytes(selectedBytes)) · Trash only, undoable")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                if !currentFiles.isEmpty {
                    Button(selectedPaths.count == currentFiles.count ? "Deselect All" : "Select All") {
                        if selectedPaths.count == currentFiles.count {
                            selectedPaths.removeAll()
                        } else {
                            selectedPaths = Set(currentFiles.map(\.file.path))
                        }
                    }
                }
                Button("Move to Trash") {
                    trashSelected()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedPaths.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(DesignSystem.canvas)
        .onAppear {
            if findings == nil {
                refresh()
            }
        }
    }

    private func refresh() {
        isScanning = true
        let db = state.database
        Task.detached(priority: .userInitiated) {
            let result = try? CleanupAnalyzer(database: db).analyze()
            await MainActor.run {
                self.findings = result
                self.isScanning = false
                if let result {
                    state.reclaimableText = result.totalReclaimableBytes > 0 ? Self.formatBytes(result.totalReclaimableBytes) : ""
                }
            }
        }
    }

    private func trashSelected() {
        let plans = selectedPaths.map { TrashPlan(source: URL(fileURLWithPath: $0)) }
        guard !plans.isEmpty else { return }
        do {
            let batchID = try state.ledger.executeTrash(plans, intentDescription: "Cleanup: Move \(DesignSystem.countString(plans.count, singular: "file")) to Trash")
            undoBatchID = batchID
            undoStripText = "Moved \(DesignSystem.countString(plans.count, singular: "file")) to Trash."
            selectedPaths.removeAll()
            refresh()
        } catch {
            undoStripText = "Some files couldn't be moved to Trash: \(error.localizedDescription)"
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

// MARK: - Library & Screenshots Browser

struct LibraryBrowserView: View {
    @ObservedObject var state: DowseAppState
    @State private var searchText = ""
    @State private var filter = "All"
    @State private var items: [LibraryItem] = []
    @State private var selectedItem: LibraryItem?
    @State private var copiedToast = false

    struct LibraryItem: Identifiable, Equatable {
        let id: String
        let fileName: String
        let path: String
        let ext: String
        let byteSize: Int64
        let modifiedAt: TimeInterval
        let previewText: String?
    }

    private let filters = ["All", "Screenshots", "PDFs", "Images", "Code", "Docs"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library")
                        .font(DesignSystem.windowTitleFont)
                    Text("\(DesignSystem.countString(items.count, singular: "file")) indexed")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Filter", selection: $filter) {
                    ForEach(filters, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                TextField("Filter files…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider().overlay(DesignSystem.hairline)

            HSplitView {
                List(items, selection: Binding(
                    get: { selectedItem?.id },
                    set: { id in selectedItem = items.first { $0.id == id } }
                )) { item in
                    let visual = FileKindVisuals.iconAndTint(for: item.fileName)
                    HStack(spacing: 10) {
                        Image(systemName: visual.icon)
                            .foregroundStyle(visual.tint)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.fileName)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                            Text(item.previewText ?? (item.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(.tertiary)
                    }
                    .tag(item.id)
                }
                .frame(minWidth: 320)

                if let selected = selectedItem {
                    VStack(spacing: 0) {
                        SplitPreviewView(
                            path: selected.path,
                            fileName: selected.fileName,
                            snippet: selected.previewText,
                            onOpen: { NSWorkspace.shared.open(URL(fileURLWithPath: selected.path)) },
                            onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: selected.path)]) }
                        )
                        if let text = selected.previewText, !text.isEmpty {
                            HStack {
                                Button(copiedToast ? "Copied!" : "Copy Extracted Text") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(text, forType: .string)
                                    copiedToast = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedToast = false }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Spacer()
                            }
                            .padding(8)
                        }
                    }
                    .frame(minWidth: 280)
                } else {
                    Text("Select a file to preview")
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(DesignSystem.canvas)
        .onAppear(perform: reload)
        .onChange(of: filter) { _, _ in reload() }
        .onChange(of: searchText) { _, _ in reload() }
    }

    private func reload() {
        let currentFilter = filter
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let loaded: [LibraryItem] = (try? state.database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, f.file_extension, f.byte_size, f.modified_at,
                       (SELECT text_content FROM chunks c WHERE c.file_id = f.id LIMIT 1) AS preview_text
                FROM files f
                WHERE f.is_deleted = 0
                ORDER BY f.modified_at DESC
                LIMIT 300
                """)
            return rows.compactMap { row in
                let name: String = row["file_name"]
                let ext: String = (row["file_extension"] as String?)?.lowercased() ?? ""
                let preview: String? = row["preview_text"]
                let lowerName = name.lowercased()
                let matchesFilter: Bool = switch currentFilter {
                case "Screenshots":
                    lowerName.hasPrefix("screenshot ") || lowerName.hasPrefix("screen shot ") || lowerName.hasPrefix("cleanshot ")
                case "PDFs": ext == "pdf"
                case "Images": ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"].contains(ext)
                case "Code": ["swift", "py", "js", "ts", "tsx", "rs", "go", "c", "cpp", "json", "sql", "sh"].contains(ext)
                case "Docs": ["md", "txt", "rtf", "doc", "docx", "pages", "csv"].contains(ext)
                default: true
                }
                guard matchesFilter else { return nil }
                if !query.isEmpty {
                    let hitName = lowerName.contains(query)
                    let hitText = preview?.lowercased().contains(query) ?? false
                    guard hitName || hitText else { return nil }
                }
                return LibraryItem(
                    id: row["id"],
                    fileName: name,
                    path: row["current_path"],
                    ext: ext,
                    byteSize: row["byte_size"],
                    modifiedAt: row["modified_at"],
                    previewText: preview.map { String($0.prefix(240)) }
                )
            }
        }) ?? []
        items = loaded
        if selectedItem == nil {
            selectedItem = loaded.first
        }
    }
}

// MARK: - Inbox View (Drag & Drop + Quick Index)

struct InboxView: View {
    @ObservedObject var state: DowseAppState
    @State private var isDropTargeted = false
    @State private var statusBanner: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Inbox")
                        .font(DesignSystem.windowTitleFont)
                    Text("Drop files or folders to index them immediately on-device.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add Files…") { pickFiles() }
                Button("Add Folder…") { state.promptAddWatchedFolder() }
                    .buttonStyle(.borderedProminent)
            }

            VStack(spacing: 10) {
                Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                    .font(.system(size: 32))
                    .foregroundStyle(isDropTargeted ? AnyShapeStyle(DesignSystem.ore) : AnyShapeStyle(.tertiary))
                Text("Drop files or folders here to add to Dowse")
                    .font(.system(size: 14, weight: .medium))
                Text("Files stay right where they are. Dowse reads them locally with Spotlight, PDFKit, Vision OCR, and Apple Speech.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
            .background(isDropTargeted ? DesignSystem.ore.opacity(0.10) : Color.primary.opacity(0.025))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isDropTargeted ? DesignSystem.ore : DesignSystem.hairline, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
                return true
            }

            if let statusBanner {
                Label(statusBanner, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Watched folders")
                    .font(DesignSystem.sectionLabelFont)
                    .foregroundStyle(.tertiary)
                if state.watchedFolders.isEmpty {
                    Text("No folders added yet. Add Downloads, Desktop, or Documents to get started.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.watchedFolders) { folder in
                        HStack {
                            Image(systemName: folder.isUnplugged ? "externaldrive.badge.xmark" : "folder.fill")
                                .foregroundStyle(folder.isUnplugged ? .orange : DesignSystem.ore)
                            Text(folder.name)
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text(folder.isUnplugged ? "Unplugged" : "Watching")
                                .font(DesignSystem.monoFont)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.03))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            ingest(urls: panel.urls)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    Task { @MainActor in
                        ingest(urls: [url])
                    }
                }
            }
        }
    }

    private func ingest(urls: [URL]) {
        var added = 0
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                state.addWatchedFolder(url: url)
                added += 1
            } else {
                let parent = url.deletingLastPathComponent()
                state.addWatchedFolder(url: parent)
                added += 1
            }
        }
        statusBanner = "Queued \(DesignSystem.countString(added, singular: "location")) for local indexing."
    }
}

// MARK: - Deterministic Rules View

struct RulesView: View {
    @ObservedObject var state: DowseAppState
    @State private var rules: [CompiledRule] = []
    @State private var naturalInput = ""
    @State private var draftRule: CompiledRule?
    @State private var previewMatches: [URL] = []
    @State private var activeRuleName: String?
    @State private var statusText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Rules")
                    .font(DesignSystem.windowTitleFont)
                Text("Write a rule in plain English, review the compiled chips, dry-run, and undo anytime.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            // Plain-English compiler input
            HStack(spacing: 8) {
                TextField("e.g. Move PDFs containing invoice from Downloads to Documents/Invoices", text: $naturalInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(compileDraft)
                Button("Compile Rule", action: compileDraft)
                    .buttonStyle(.borderedProminent)
            }

            // Editable chip preview
            if let draft = draftRule {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        if let ext = draft.fileExtension {
                            chip("Kind: .\(ext.uppercased())")
                        }
                        if let contains = draft.nameOrTextContains {
                            chip("Contains: “\(contains)”")
                        }
                        if let src = draft.sourceFolderContains {
                            chip("From: \(src.capitalized)")
                        }
                        chip("To: \(draft.destinationPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                        Spacer()
                        Button("Clear") { draftRule = nil }
                        Button("Save Rule") {
                            rules.append(draft)
                            saveRules()
                            draftRule = nil
                            naturalInput = ""
                            statusText = "Saved rule “\(draft.name)”."
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(10)
                .background(DesignSystem.ore.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let statusText {
                Text(statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            }

            if rules.isEmpty {
                Text("No rules yet. Type a plain-English rule above to get started.")
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 20)
            } else {
                List {
                    ForEach(rules) { rule in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name)
                                    .font(.system(size: 13, weight: .semibold))
                                Text("\(rule.fileExtension.map { ".\($0)" } ?? "Any")\(rule.nameOrTextContains.map { " containing “\($0)”" } ?? "") → \(rule.destinationPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                                    .font(DesignSystem.monoFont)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Dry Run") { runPreview(rule) }
                            Button("Delete") {
                                rules.removeAll { $0.id == rule.id }
                                saveRules()
                            }
                            .foregroundStyle(.red)
                        }
                    }
                }
                .listStyle(.inset)
            }

            if let activeRuleName, !previewMatches.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Preview for “\(activeRuleName)”: \(DesignSystem.countString(previewMatches.count, singular: "file"))")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button("Apply with Undo") {
                            if let rule = rules.first(where: { $0.name == activeRuleName }) {
                                executeRule(rule)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Text(previewMatches.prefix(5).map(\.lastPathComponent).joined(separator: ", "))
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(12)
                .background(DesignSystem.ore.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
        .onAppear(perform: loadRules)
    }

    private func chip(_ label: String) -> some View {
        Text(label)
            .font(DesignSystem.monoFont)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func compileDraft() {
        let input = naturalInput
        Task {
            if let compiled = await RuleCompiler().compile(input) {
                draftRule = compiled
                statusText = nil
            } else {
                statusText = "Couldn't parse that rule yet — try: “Move PDFs containing invoice from Downloads to Documents/Invoices”."
            }
        }
    }

    private func loadRules() {
        guard let json = try? state.database.setting(forKey: "savedRulesJSON"),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([CompiledRule].self, from: data) else {
            return
        }
        rules = decoded
    }

    private func saveRules() {
        if let data = try? JSONEncoder().encode(rules),
           let json = String(data: data, encoding: .utf8) {
            try? state.database.setSetting(json, forKey: "savedRulesJSON")
        }
    }

    private func runPreview(_ rule: CompiledRule) {
        let matches: [URL] = (try? state.database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT current_path, file_name, file_extension FROM files WHERE is_deleted = 0
                """)
            return rows.compactMap { row in
                let ext = ((row["file_extension"] as String?) ?? "").lowercased()
                let name = ((row["file_name"] as String?) ?? "").lowercased()
                let path: String = row["current_path"]
                if let expectedExt = rule.fileExtension, ext != expectedExt.lowercased() {
                    return nil
                }
                if let src = rule.sourceFolderContains, !path.lowercased().contains(src.lowercased()) {
                    return nil
                }
                if let contains = rule.nameOrTextContains, !name.contains(contains.lowercased()) {
                    return nil
                }
                if path.hasPrefix(rule.destinationPath) { return nil }
                return URL(fileURLWithPath: path)
            }
        }) ?? []
        activeRuleName = rule.name
        previewMatches = matches
        statusText = matches.isEmpty ? "No matching files found for “\(rule.name)”." : nil
    }

    private func executeRule(_ rule: CompiledRule) {
        let destURL = URL(fileURLWithPath: rule.destinationPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)
        let plans = previewMatches.map {
            MovePlan(source: $0, destination: destURL.appendingPathComponent($0.lastPathComponent))
        }
        guard !plans.isEmpty else { return }
        if (try? state.ledger.executeMoves(plans, intentDescription: "Rule: \(rule.name)")) != nil {
            statusText = "Moved \(DesignSystem.countString(plans.count, singular: "file")). Undo anytime in History."
            previewMatches = []
        }
    }
}
