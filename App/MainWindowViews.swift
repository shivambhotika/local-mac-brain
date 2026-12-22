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
    @State private var trashReview: [String] = []
    @State private var reviewingTrash = false
    @State private var showingUndo = false
    @State private var cleanupError: String?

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
            // Header matching 03-main-window-cleanup.png (52 pt)
            HStack(spacing: 10) {
                Text("Cleanup")
                    .font(DesignSystem.windowTitleFont)
                Text("Nothing changes until you choose")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(isScanning ? "Scanning…" : "Scan again") {
                    refresh()
                }
                .disabled(isScanning)
            }
            .padding(.horizontal, 20)
            .frame(height: 52)

            // Summary tiles with 24 pt tabular figure + ore border on active tile
            HStack(spacing: 12) {
                ForEach(tiles) { tile in
                    let parts = tile.detail.components(separatedBy: " · ")
                    let primaryMetric = parts.count >= 2 ? parts[1] : tile.detail
                    let subLabel = parts.count >= 2 ? parts[0] : (tile.id == "near" ? "suggestions" : "")
                    Button {
                        selectedTileID = tile.id
                        selectedPaths.removeAll()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tile.title)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Text(primaryMetric)
                                .font(.system(size: 24, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                            if !subLabel.isEmpty {
                                Text(subLabel)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.primary.opacity(0.025))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(selectedTileID == tile.id ? DesignSystem.ore : DesignSystem.hairline, lineWidth: selectedTileID == tile.id ? 1.2 : 1)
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
                    if undoBatchID != nil {
                        Button("Undo") {
                            showingUndo = true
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
                        .accessibilityLabel("Select \(item.file.fileName)")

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
                        .foregroundStyle(.secondary)
                        .help("Reveal in Finder")
                        .accessibilityLabel("Reveal \(item.file.fileName) in Finder")
                    }
                    .padding(.vertical, 4)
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
                if !currentFiles.isEmpty && selectedTileID != "near" {
                    Button(selectedPaths.count == currentFiles.count ? "Deselect All" : "Select All") {
                        if selectedPaths.count == currentFiles.count {
                            selectedPaths.removeAll()
                        } else {
                            selectedPaths = Set(currentFiles.map(\.file.path))
                        }
                    }
                }
                Button("Move \(Self.formatBytes(selectedBytes)) to Trash") {
                    trashReview = selectedPaths.sorted()
                    reviewingTrash = true
                }
                .buttonStyle(DesignSystem.OreButtonStyle())
                .disabled(selectedPaths.isEmpty || isScanning)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(DesignSystem.canvas)
        .sheet(isPresented: $reviewingTrash) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Move \(DesignSystem.countString(trashReview.count, singular: "file")) to Trash?", systemImage: "trash")
                        .font(.title2.weight(.semibold))
                    Text("Review the originals below. You can restore this batch from History.")
                        .foregroundStyle(.secondary)
                }.padding(18)
                Divider()
                List(trashReview, id: \.self) { path in
                    VStack(alignment: .leading, spacing: 3) {
                        Text((path as NSString).lastPathComponent).font(.callout.weight(.medium))
                        Text((path as NSString).abbreviatingWithTildeInPath).font(DesignSystem.monoFont).foregroundStyle(.secondary)
                    }.padding(.vertical, 3)
                }
                Divider()
                HStack {
                    Text(Self.formatBytes(selectedBytes)).font(DesignSystem.monoFont).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { reviewingTrash = false }.keyboardShortcut(.cancelAction)
                    Button("Move to Trash", role: .destructive) {
                        reviewingTrash = false
                        trashSelected(trashReview)
                    }.buttonStyle(.borderedProminent).tint(.red)
                }.padding(16)
            }.frame(width: 560, height: 390)
        }
        .sheet(isPresented: $showingUndo) {
            if let batchID = undoBatchID {
                UndoSheetContainer(state: state, batchID: batchID.uuidString, batchName: "Move to Trash") {
                    showingUndo = false
                    if (try? state.ledger.planUndo(batchID: batchID).entries.isEmpty) == true {
                        undoBatchID = nil
                        undoStripText = nil
                    }
                    refresh()
                }
            }
        }
        .alert("Cleanup couldn’t finish", isPresented: Binding(
            get: { cleanupError != nil }, set: { if !$0 { cleanupError = nil } }
        )) { Button("OK", role: .cancel) { cleanupError = nil } } message: { Text(cleanupError ?? "") }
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
                self.selectedPaths.formIntersection(self.currentFiles.map(\.file.path))
                if let result {
                    state.reclaimableText = result.totalReclaimableBytes > 0 ? Self.formatBytes(result.totalReclaimableBytes) : ""
                }
            }
        }
    }

    private func trashSelected(_ selection: [String]) {
        let plans = selection.map { TrashPlan(source: URL(fileURLWithPath: $0)) }
        guard !plans.isEmpty else { return }
        do {
            let batchID = try state.ledger.executeTrash(plans, intentDescription: "Cleanup: Move \(DesignSystem.countString(plans.count, singular: "file")) to Trash")
            undoBatchID = batchID
            undoStripText = "Moved \(DesignSystem.countString(plans.count, singular: "file")) to Trash."
            selectedPaths.removeAll()
            refresh()
        } catch {
            cleanupError = "\(error.localizedDescription) Check History for any completed changes."
            refresh()
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

// MARK: - Library, Smart Spaces & Visual Masonry Grid

struct LibraryBrowserView: View {
    @ObservedObject var state: DowseAppState
    @State private var searchText = ""
    @State private var spaces: [SmartSpace] = SmartSpace.builtIns
    @State private var selectedSpaceID = "all"
    @State private var viewMode: ViewMode = .grid
    @State private var items: [LibraryItem] = []
    @State private var selectedItem: LibraryItem?
    @State private var copiedToast = false

    enum ViewMode: String, CaseIterable {
        case grid = "Grid"
        case list = "List"
    }

    struct LibraryItem: Identifiable, Equatable {
        let id: String
        let fileName: String
        let path: String
        let ext: String
        let byteSize: Int64
        let modifiedAt: TimeInterval
        let previewText: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library")
                        .font(DesignSystem.windowTitleFont)
                    Text("\(DesignSystem.countString(items.count, singular: "file")) in \(spaces.first(where: { $0.id == selectedSpaceID })?.name ?? "Library")")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Search text, filename, color:blue…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                Picker("View", selection: $viewMode) {
                    Image(systemName: "square.grid.2x2").tag(ViewMode.grid)
                    Image(systemName: "list.bullet").tag(ViewMode.list)
                }
                .pickerStyle(.segmented)
                .frame(width: 76)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Smart Spaces strip (mymind-inspired dynamic collections)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(spaces) { space in
                        let active = selectedSpaceID == space.id
                        Button {
                            selectedSpaceID = space.id
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: space.icon)
                                    .font(.system(size: 11))
                                Text(space.name)
                                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(active ? DesignSystem.ore.opacity(0.18) : Color.primary.opacity(0.04))
                            .foregroundStyle(active ? DesignSystem.accentText : .secondary)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().strokeBorder(active ? DesignSystem.ore.opacity(0.45) : DesignSystem.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }

            Divider().overlay(DesignSystem.hairline)

            HSplitView {
                Group {
                    if viewMode == .grid {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 156, maximum: 220), spacing: 12)], spacing: 12) {
                                ForEach(items) { item in
                                    LibraryCardView(item: item, isSelected: selectedItem?.id == item.id)
                                        .onTapGesture { selectedItem = item }
                                        .onTapGesture(count: 2) { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
                                }
                            }
                            .padding(14)
                        }
                    } else {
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
                        .listStyle(.inset)
                    }
                }
                .frame(minWidth: 360)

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
                                Button(copiedToast ? "Copied" : "Copy Extracted Text") {
                                    copyIndexedText(for: selected)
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
        .onAppear {
            spaces = SmartSpaceStore.all(database: state.database)
            reload()
        }
        .onChange(of: selectedSpaceID) { _, _ in reload() }
        .onChange(of: searchText) { _, _ in reload() }
        .onChange(of: state.searchableCount) { _, _ in reload() }
        .onChange(of: selectedItem?.id) { _, _ in copiedToast = false }
    }

    private func copyIndexedText(for file: LibraryItem) {
        let chunks = (try? state.database.queue.read { db in
            try String.fetchAll(db, sql: "SELECT text_content FROM chunks WHERE file_id = ? ORDER BY chunk_index", arguments: [file.id])
        }) ?? []
        guard !chunks.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(chunks.joined(separator: "\n\n"), forType: .string)
        copiedToast = true
        Task {
            try? await Task.sleep(for: .milliseconds(1500))
            if selectedItem?.id == file.id { copiedToast = false }
        }
    }

    private func reload() {
        let activeSpace = spaces.first(where: { $0.id == selectedSpaceID }) ?? SmartSpace.builtIns[0]
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let loaded: [LibraryItem] = (try? state.database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT f.id, f.file_name, f.current_path, f.file_extension, f.byte_size, f.modified_at,
                       (SELECT text_content FROM chunks c WHERE c.file_id = f.id LIMIT 1) AS preview_text
                FROM files f
                WHERE f.is_deleted = 0
                ORDER BY f.modified_at DESC
                LIMIT 360
                """)
            return rows.compactMap { row in
                let name: String = row["file_name"]
                let ext: String = (row["file_extension"] as String?)?.lowercased() ?? ""
                let preview: String? = row["preview_text"]
                let modified: Double = row["modified_at"]
                guard activeSpace.matches(fileName: name, ext: ext, previewText: preview, modifiedAt: modified) else {
                    return nil
                }
                if !query.isEmpty {
                    let hitName = name.lowercased().contains(query)
                    let hitText = preview?.lowercased().contains(query) ?? false
                    guard hitName || hitText else { return nil }
                }
                return LibraryItem(
                    id: row["id"],
                    fileName: name,
                    path: row["current_path"],
                    ext: ext,
                    byteSize: row["byte_size"],
                    modifiedAt: modified,
                    previewText: preview.map { String($0.prefix(220)) }
                )
            }
        }) ?? []
        items = loaded
        selectedItem = loaded.first(where: { $0.id == selectedItem?.id }) ?? loaded.first
    }
}

/// Visual card for the Library masonry grid with lightweight on-demand thumbnailing.
private struct LibraryCardView: View {
    let item: LibraryBrowserView.LibraryItem
    let isSelected: Bool
    @State private var thumbnail: NSImage?

    var body: some View {
        let visual = FileKindVisuals.iconAndTint(for: item.fileName)
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .frame(height: 108)
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 108)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if let preview = item.previewText, !preview.isEmpty, ["md", "txt", "swift", "py", "json"].contains(item.ext) {
                    Text(preview)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: 108, alignment: .topLeading)
                        .clipped()
                } else {
                    Image(systemName: visual.icon)
                        .font(.system(size: 28))
                        .foregroundStyle(visual.tint.opacity(0.85))
                }
            }

            Text(item.fileName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            HStack {
                Text(FileKindVisuals.shortBadge(for: item.fileName) ?? item.ext.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(visual.tint)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(8)
        .background(isSelected ? DesignSystem.rowSelected : Color.primary.opacity(0.025))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? DesignSystem.ore : DesignSystem.hairline, lineWidth: isSelected ? 1.5 : 1)
        )
        .task(id: item.path) {
            guard ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"].contains(item.ext) else { return }
            let path = item.path
            let img: NSImage? = await Task.detached(priority: .utility) {
                let url = URL(fileURLWithPath: path)
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 320,
                    kCGImageSourceCreateThumbnailWithTransform: true
                ]
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            self.thumbnail = img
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
    @State private var editingField: RuleField?
    @State private var preview: RuleReview?
    @State private var statusText: String?
    @State private var isCompiling = false

    private struct RuleReview: Identifiable {
        let id = UUID()
        let name: String
        let plan: ChorePlan
        let preview: ChorePreview
    }

    private enum RuleField: String, CaseIterable, Identifiable {
        case source = "Source", kind = "Kind", contains = "Contains", destination = "Destination"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Rules").font(DesignSystem.windowTitleFont)
                Text("Describe a file move. Review the rule, then dry run it against your index.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                TextField("Move PDFs containing invoice from Downloads to Finance", text: $naturalInput)
                    .textFieldStyle(.roundedBorder).onSubmit(compileDraft)
                Button(isCompiling ? "Compiling…" : "Compile Rule", action: compileDraft)
                    .disabled(isCompiling || naturalInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if let draft = draftRule {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Move files", systemImage: "arrow.right").font(.callout.weight(.semibold))
                        Spacer()
                        Button("Clear") { draftRule = nil; naturalInput = "" }
                        Button("Save Rule") { saveDraft(draft) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!validDestination(draft))
                    }
                    HStack(spacing: 7) {
                        ForEach(RuleField.allCases) { field in
                            ruleChip(field, draft: draft)
                        }
                    }
                }
                .padding(12)
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(DesignSystem.hairline))
            }

            if let statusText {
                Text(statusText)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Text("Saved rules").font(.callout.weight(.semibold))
            if rules.isEmpty {
                ContentUnavailableView("No saved rules", systemImage: "checklist",
                                       description: Text("Compile a file move to create one."))
            } else {
                List(rules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.name).font(.callout.weight(.semibold))
                            Text((rule.destinationPath as NSString).abbreviatingWithTildeInPath)
                                .font(DesignSystem.monoFont).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Dry Run") { runPreview(rule) }.buttonStyle(.bordered)
                        Menu {
                            Button("Edit") { draftRule = rule; statusText = nil }
                            Button("Delete Rule", role: .destructive) { persist(rules.filter { $0.id != rule.id }) }
                        } label: {
                            Label("Rule actions", systemImage: "ellipsis.circle")
                        }.menuStyle(.borderlessButton).labelStyle(.iconOnly)
                    }
                    .padding(.vertical, 4)
                }.listStyle(.inset)
            }
        }
        .padding(20)
        .background(DesignSystem.canvas)
        .onAppear(perform: loadRules)
        .task(id: naturalInput) {
            guard !naturalInput.isEmpty else { return }
            let input = naturalInput
            do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
            if let result = RuleCompiler().compileDeterministically(input), !Task.isCancelled {
                draftRule = result
                statusText = nil
            }
        }
        .sheet(item: $preview) { review in
            DoPreviewView(
                preview: review.preview,
                errorMessage: nil,
                isRunning: false,
                onRun: { executeRule(review) },
                onCancel: { preview = nil },
                runTitle: "Apply with Undo"
            ).frame(width: 660)
        }
    }

    private func ruleChip(_ field: RuleField, draft: CompiledRule) -> some View {
        Button {
            editingField = field
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(field.rawValue).font(.caption).foregroundStyle(.secondary)
                Text(value(field, in: draft)).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help("Edit \(field.rawValue.lowercased())")
        .popover(isPresented: Binding(get: { editingField == field }, set: { if !$0 { editingField = nil } })) {
            VStack(alignment: .leading, spacing: 10) {
                Text(field.rawValue).font(.headline)
                TextField(field.rawValue, text: Binding(
                    get: { value(field, in: draftRule ?? draft, usePlaceholder: false) },
                    set: { setValue($0, for: field) }
                )).textFieldStyle(.roundedBorder)
                  .onSubmit { editingField = nil }
                if field == .destination {
                    Button("Choose Folder…", action: chooseDestination)
                }
                Button("Done") { editingField = nil }.keyboardShortcut(.defaultAction)
            }.padding(16).frame(width: 280)
        }
    }

    private func value(_ field: RuleField, in draft: CompiledRule, usePlaceholder: Bool = true) -> String {
        switch field {
        case .source: draft.sourceFolderContains ?? (usePlaceholder ? "Any folder" : "")
        case .kind: draft.fileExtension ?? (usePlaceholder ? "Any type" : "")
        case .contains: draft.nameOrTextContains ?? (usePlaceholder ? "Any text" : "")
        case .destination: (draft.destinationPath as NSString).abbreviatingWithTildeInPath
        }
    }

    private func setValue(_ value: String, for field: RuleField) {
        let match = value.isEmpty ? nil : value
        switch field {
        case .source: draftRule?.sourceFolderContains = match
        case .kind: draftRule?.fileExtension = match
        case .contains: draftRule?.nameOrTextContains = match
        case .destination: draftRule?.destinationPath = (value as NSString).expandingTildeInPath
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Choose Folder"
        if panel.runModal() == .OK, let url = panel.url {
            draftRule?.destinationPath = url.path
            editingField = nil
        }
    }

    private func compileDraft() {
        let input = naturalInput
        guard !isCompiling, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isCompiling = true
        Task {
            let result = await RuleCompiler().compile(input)
            isCompiling = false
            guard input == naturalInput else { return }
            if let result {
                draftRule = result
                statusText = nil
            } else {
                statusText = "Try describing a file type, source folder, and destination."
            }
        }
    }

    private func loadRules() {
        guard let json = try? state.database.setting(forKey: "savedRulesJSON"),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([CompiledRule].self, from: data) else { return }
        rules = decoded
    }

    private func validDestination(_ rule: CompiledRule) -> Bool {
        rule.destinationPath.trimmingCharacters(in: .whitespaces).hasPrefix("/")
    }

    private func saveDraft(_ draft: CompiledRule) {
        var record = draft
        record.fileExtension = normalized(record.fileExtension)?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        if record.fileExtension == "" { record.fileExtension = nil }
        record.sourceFolderContains = normalized(record.sourceFolderContains)
        record.nameOrTextContains = normalized(record.nameOrTextContains)
        let destination = URL(fileURLWithPath: record.destinationPath, isDirectory: true).standardizedFileURL
        record.destinationPath = destination.path
        let target = destination.lastPathComponent.isEmpty ? destination.path : destination.lastPathComponent
        let kind = record.fileExtension.map { $0.uppercased() + " files" } ?? "files"
        let scope = record.sourceFolderContains.map { " from \($0)" } ?? ""
        let filter = record.nameOrTextContains.map { " containing “\($0)”" } ?? ""
        record.name = "Move \(kind)\(filter)\(scope) → \(target)"
        guard record.fileExtension != nil || record.sourceFolderContains != nil || record.nameOrTextContains != nil else {
            statusText = "Give the rule a file type, source, or text match."
            return
        }
        let updated = rules.contains { $0.id == record.id }
            ? rules.map { $0.id == record.id ? record : $0 }
            : rules + [record]
        if persist(updated) {
            draftRule = nil
            naturalInput = ""
            statusText = "Saved rule."
        }
    }

    private func normalized(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    @discardableResult
    private func persist(_ updated: [CompiledRule]) -> Bool {
        do {
            let data = try JSONEncoder().encode(updated)
            try state.database.setSetting(String(decoding: data, as: UTF8.self), forKey: "savedRulesJSON")
            rules = updated
            return true
        } catch {
            statusText = "Couldn’t save rules. \(error.localizedDescription)"
            return false
        }
    }

    private func runPreview(_ rule: CompiledRule) {
        let destination = URL(fileURLWithPath: rule.destinationPath, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            statusText = "The destination folder is unavailable. Edit this rule to choose a folder."
            return
        }
        do {
            let matches: [URL] = try state.database.queue.read { db in
                let term = rule.nameOrTextContains ?? ""
                let rows = try Row.fetchAll(db, sql: """
                    SELECT current_path, file_extension FROM files f
                    WHERE is_deleted = 0 AND (
                        ? = '' OR instr(lower(file_name), lower(?)) > 0 OR EXISTS (
                            SELECT 1 FROM chunks c WHERE c.file_id = f.id AND instr(lower(c.text_content), lower(?)) > 0
                        )
                    ) ORDER BY current_path
                    """, arguments: [term, term, term])
                return rows.compactMap { row in
                    let ext: String? = row["file_extension"]
                    let path: String = row["current_path"]
                    let url = URL(fileURLWithPath: path).standardizedFileURL
                    if let expected = rule.fileExtension, ext?.caseInsensitiveCompare(expected) != .orderedSame { return nil }
                    if let source = rule.sourceFolderContains,
                       !url.deletingLastPathComponent().pathComponents.contains(where: { $0.caseInsensitiveCompare(source) == .orderedSame }) { return nil }
                    if url.deletingLastPathComponent().path == destination.path { return nil }
                    return url
                }
            }
            guard !matches.isEmpty else {
                statusText = "No indexed files match this rule."
                return
            }
            let plan = ChorePlan.move(files: matches, destination: destination)
            preview = RuleReview(name: rule.name, plan: plan, preview: try state.choreExecutor.preview(plan))
            statusText = nil
        } catch {
            statusText = "Couldn’t prepare the dry run. \(error.localizedDescription)"
        }
    }

    private func executeRule(_ review: RuleReview) {
        defer { preview = nil }
        do {
            state.lastBatchID = try state.choreExecutor.execute(review.plan, intentDescription: "Rule: \(review.name)")
            statusText = "Moved \(DesignSystem.countString(review.preview.rows.count, singular: "file")). Undo from History."
        } catch {
            statusText = "\(error.localizedDescription) Check History for any completed changes."
        }
    }
}
