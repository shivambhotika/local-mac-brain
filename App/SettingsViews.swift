import SwiftUI
import AppKit
import Engine
import AppUI
import DesignSystem

/// Full native tabbed macOS Settings window covering Folders, AI & Models,
/// Shortcuts, and Network (kill switch + live audit log).
struct DowseSettingsView: View {
    @ObservedObject var state: DowseAppState
    let onSelectHotkey: (HotkeyManager.Hotkey) -> HotkeyManager.RegistrationResult

    var body: some View {
        TabView {
            FoldersSettingsTab(state: state)
                .tabItem { Label("Folders", systemImage: "folder") }

            ModelsSettingsTab(state: state)
                .tabItem { Label("AI & Models", systemImage: "cpu") }

            ShortcutsSettingsTab(onSelectHotkey: onSelectHotkey)
                .tabItem { Label("Shortcuts", systemImage: "command") }

            MCPSettingsTab(state: state)
                .tabItem { Label("Agents", systemImage: "terminal") }

            StorageSettingsTab(state: state)
                .tabItem { Label("Storage", systemImage: "internaldrive") }

            SettingsNetworkView(
                networkEnabled: Binding(
                    get: { state.networkEnabled },
                    set: { state.networkEnabled = $0 }
                ),
                entries: state.networkLog.map { event in
                    NetworkLogEntry(
                        timeText: DowseApp.timeFormatter.string(from: Date(timeIntervalSince1970: event.occurredAt)),
                        purpose: event.purpose.rawValue,
                        host: event.host,
                        outcome: event.outcome.rawValue,
                        bytesText: DowseApp.byteString(event.byteCount)
                    )
                }
            )
            .task {
                while !Task.isCancelled {
                    state.loadNetworkLog()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            .tabItem { Label("Network", systemImage: "network") }

            PhoneSettingsTab()
                .tabItem { Label("Phone", systemImage: "iphone") }
        }
        .frame(minWidth: 720, minHeight: 460)
    }
}

private struct FoldersSettingsTab: View {
    @ObservedObject var state: DowseAppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Watched Folders")
                        .font(DesignSystem.windowTitleFont)
                    Text("Dowse only reads folders you explicitly add. Access persists via security-scoped bookmarks.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Rescan All") { state.rescanAllWatchedFolders() }
                Button("Add Folder…") { state.promptAddWatchedFolder() }
                    .buttonStyle(.borderedProminent)
            }

            if state.storedFolders.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("No folders selected yet.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(state.storedFolders) { folder in
                        HStack {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(DesignSystem.ore)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.name)
                                    .font(.system(size: 13, weight: .medium))
                                Text(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .font(DesignSystem.monoFont)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Button("Remove") {
                                state.removeWatchedFolder(id: folder.id)
                            }
                            .foregroundStyle(.red)
                        }
                    }
                }
                .listStyle(.inset)
            }

            HStack {
                Text("Default exclusions: .git, node_modules, DerivedData, .build, target, Library, caches")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(state.indexingProgressText)
                    .font(DesignSystem.monoFont)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .background(DesignSystem.canvas)
    }
}

private struct MCPSettingsTab: View {
    @ObservedObject var state: DowseAppState
    @State private var statusText: String?
    @State private var auditEntries: [MCPAuditEntry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AI Agents (Local MCP)")
                    .font(DesignSystem.windowTitleFont)
                Text("Read-only stdio MCP server for Claude Code, Cursor, and Codex. Zero network; all file text is tagged as untrusted data.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                ForEach(MCPInstaller.Client.allCases) { client in
                    Button("Install in \(client.rawValue)") {
                        do {
                            let url = try MCPInstaller.install(for: client)
                            statusText = "Installed into \(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))"
                        } catch {
                            statusText = "Failed: \(error.localizedDescription)"
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Copy JSON") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MCPInstaller.configSnippetJSON(), forType: .string)
                    statusText = "Copied MCP JSON config."
                }
                Spacer()
                Button("Refresh Log") { auditEntries = MCPAuditLog.recent(database: state.database) }
            }

            if let statusText {
                Text(statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(statusText.hasPrefix("Failed") ? .red : .green)
            }

            Text("Recent agent calls")
                .font(DesignSystem.sectionLabelFont)
                .foregroundStyle(.tertiary)

            if auditEntries.isEmpty {
                Text("No MCP tool calls logged yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                List(auditEntries) { entry in
                    HStack(spacing: 10) {
                        Text(entry.tool)
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(DesignSystem.accentText)
                            .frame(width: 96, alignment: .leading)
                        Text(entry.summary)
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Spacer()
                        Text(DowseApp.timeFormatter.string(from: Date(timeIntervalSince1970: entry.timestamp)))
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(.tertiary)
                    }
                }
                .listStyle(.inset)
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
        .onAppear { auditEntries = MCPAuditLog.recent(database: state.database) }
    }
}

private struct StorageSettingsTab: View {
    @ObservedObject var state: DowseAppState
    @State private var report: StorageUsageReport?
    @State private var lastResult: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Storage & Maintenance")
                        .font(DesignSystem.windowTitleFont)
                    Text("Caps thumbnails at 500 MB, expires undo snapshots after 14 days, and vacuums SQLite safely.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Optimize & Clean Cache") {
                    let result = state.storageMaintenance.runMaintenance()
                    let freed = ByteCountFormatter.string(fromByteCount: result.bytesReclaimed, countStyle: .file)
                    lastResult = "Removed \(result.expiredSnapshotsRemoved) old snapshot(s), \(result.evictedThumbnailsRemoved) thumbnail(s) · Freed \(freed)."
                    report = state.storageMaintenance.usageReport()
                }
                .buttonStyle(.borderedProminent)
            }

            if let report {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        row("Search Index (SQLite)", report.indexBytes)
                        Divider()
                        row("Write-Ahead Log (WAL)", report.walBytes)
                        Divider()
                        row("Undo Snapshots (APFS clones)", report.snapshotBytes)
                        Divider()
                        row("Thumbnail Cache (cap 500 MB)", report.thumbnailBytes)
                        Divider()
                        row("Optional Models", report.modelBytes)
                        Divider()
                        row("Total", report.totalBytes, bold: true)
                    }
                    .padding(8)
                }
            }

            if let lastResult {
                Label(lastResult, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
        .onAppear { report = state.storageMaintenance.usageReport() }
    }

    private func row(_ label: String, _ bytes: Int64, bold: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13, weight: bold ? .semibold : .regular))
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file))
                .font(DesignSystem.monoFont)
                .foregroundStyle(bold ? .primary : .secondary)
        }
    }
}

private struct ModelsSettingsTab: View {
    @ObservedObject var state: DowseAppState
    @State private var appleStatus = AppleFoundationModelsSupport.currentAvailability()
    @State private var hasNLEmbeddings = AppleNaturalLanguageEmbeddingProvider.isNativeEmbeddingAvailable

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AI & Models (Apple Silicon)")
                    .font(DesignSystem.windowTitleFont)
                Text("All inference runs locally on-device with zero telemetry and automatic 120s idle unload.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    statusRow(
                        title: "Tier 0 · Apple Foundation Models",
                        subtitle: appleStatus.detail,
                        badge: appleStatus.isAvailable ? "Active" : "Fallback active",
                        active: appleStatus.isAvailable
                    )
                    Divider()
                    statusRow(
                        title: "Tier 1 · Semantic Embeddings (NaturalLanguage)",
                        subtitle: hasNLEmbeddings
                            ? "On-device 512-dim NLEmbedding sentence vectors stored as INT8 in sqlite-vec — zero download."
                            : "OS sentence embedding asset unavailable; using deterministic lexical/vector fallback.",
                        badge: hasNLEmbeddings ? "Active" : "Fallback",
                        active: hasNLEmbeddings
                    )
                    Divider()
                    statusRow(
                        title: "Tier 1 (Optional) · EmbeddingGemma 300M Q8",
                        subtitle: "Manifest pinned for release. Download is always user-initiated via NetworkGate.",
                        badge: "Optional",
                        active: false
                    )
                }
                .padding(8)
            }

            HStack {
                Text("Ask (?) mode:")
                    .font(.system(size: 12, weight: .medium))
                Text(appleStatus.isAvailable ? "Apple Intelligence (verified citations)" : "Extractive cited answers (verified citations)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Refresh Status") {
                    appleStatus = AppleFoundationModelsSupport.currentAvailability()
                    hasNLEmbeddings = AppleNaturalLanguageEmbeddingProvider.isNativeEmbeddingAvailable
                }
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
    }

    private func statusRow(title: String, subtitle: String, badge: String, active: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: active ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(active ? .green : .secondary)
                .font(.system(size: 16))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(badge)
                .font(DesignSystem.monoFont)
                .foregroundStyle(active ? .green : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background((active ? Color.green : Color.secondary).opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

private struct ShortcutsSettingsTab: View {
    let onSelectHotkey: (HotkeyManager.Hotkey) -> HotkeyManager.RegistrationResult
    @AppStorage("dowse.hotkey") private var selectedPreset = "optionSpace"
    @State private var statusMessage: String?
    @State private var attemptedConflict = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Shortcuts")
                .font(DesignSystem.windowTitleFont)
            Text("Choose the global shortcut that toggles the Dowse Command Bar.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                presetRow(id: "optionSpace", label: "⌥Space (Default)", hotkey: .optionSpace)
                presetRow(id: "controlOptionSpace", label: "⌃⌥Space", hotkey: .controlOptionSpace)
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(attemptedConflict ? .orange : .green)
            }
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
    }

    private func presetRow(id: String, label: String, hotkey: HotkeyManager.Hotkey) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13, weight: .medium))
            Spacer()
            Button(selectedPreset == id ? "Active" : "Use") {
                let result = onSelectHotkey(hotkey)
                attemptedConflict = result == .conflict
                if result == .registered {
                    selectedPreset = id
                    statusMessage = "\(hotkey.displayString) registered."
                } else {
                    statusMessage = "\(hotkey.displayString) is already used by another app."
                }
            }
            .disabled(selectedPreset == id)
        }
        .padding(10)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}


private struct PhoneSettingsTab: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Phone").font(DesignSystem.windowTitleFont)
            Text("Use Dowse on your phone to search, ask, and send items to the Mac Inbox.")
                .foregroundStyle(.secondary)
            Divider()
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 28, weight: .light)).foregroundStyle(DesignSystem.accentText)
                    .symbolRenderingMode(.monochrome)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Pairing unavailable").font(.headline)
                    Text("This build has no local pairing service. Open the sample library on iOS or Android to explore the companion.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
    }
}
