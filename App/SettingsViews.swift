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
            .onAppear { state.loadNetworkLog() }
            .tabItem { Label("Network", systemImage: "network") }
        }
        .frame(minWidth: 660, minHeight: 440)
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
    @State private var selectedPreset = "optionSpace"
    @State private var statusMessage: String?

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
                    .foregroundStyle(statusMessage.contains("registered") ? .green : .orange)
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
