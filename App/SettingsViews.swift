import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins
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

            PhoneTailscaleSettingsTab()
                .tabItem { Label("Phone", systemImage: "iphone") }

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
    @State private var proposals: [MCPProposal] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AI Agents (Local MCP)")
                    .font(DesignSystem.windowTitleFont)
                Text("Read-only by default. Write tools only propose actions for you to approve here via Action Ledger.")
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
                Button("Refresh") { reload() }
            }

            if let statusText {
                Text(statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(statusText.hasPrefix("Failed") ? .red : .green)
            }

            if !proposals.isEmpty {
                Text("Pending agent proposals (\(proposals.count))")
                    .font(DesignSystem.sectionLabelFont)
                    .foregroundStyle(DesignSystem.accentText)
                ForEach(proposals) { proposal in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(proposal.action.rawValue.uppercased()): \((proposal.sourcePath as NSString).lastPathComponent)")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(proposal.reason)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Dismiss") {
                            MCPProposalStore.remove(database: state.database, id: proposal.id)
                            reload()
                        }
                        Button("Approve") {
                            approve(proposal)
                        }
                        .buttonStyle(DesignSystem.OreButtonStyle())
                    }
                    .padding(8)
                    .background(DesignSystem.ore.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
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
                            .frame(width: 104, alignment: .leading)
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
        .onAppear(perform: reload)
    }

    private func reload() {
        auditEntries = MCPAuditLog.recent(database: state.database)
        proposals = MCPProposalStore.all(database: state.database)
    }

    private func approve(_ proposal: MCPProposal) {
        let src = URL(fileURLWithPath: proposal.sourcePath)
        switch proposal.action {
        case .trash:
            _ = try? state.ledger.executeTrash([TrashPlan(source: src)], intentDescription: "Agent: Trash \(src.lastPathComponent)")
        case .move:
            if let destPath = proposal.destinationPath {
                _ = try? state.ledger.executeMoves([MovePlan(source: src, destination: URL(fileURLWithPath: destPath))], intentDescription: "Agent: Move \(src.lastPathComponent)")
            }
        }
        MCPProposalStore.remove(database: state.database, id: proposal.id)
        statusText = "Approved \(proposal.action.rawValue) for \(src.lastPathComponent). Undo anytime in History."
        reload()
    }
}

/// Manages the companion `dowse-server` process for iOS, Android, and Phone Web App
/// access over home Wi-Fi or Tailscale (off by default).
@MainActor
private final class CompanionServerController: ObservableObject {
    @Published var isRunning = false
    @Published var pairingCode = String(format: "%06d", Int.random(in: 100_000...999_999))
    @Published var serverURL = "Not running"
    @Published var errorText: String?
    private var process: Process?

    func toggle() {
        if isRunning { stop() } else { start() }
    }

    func start() {
        let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("dowse-server").path
            ?? "/Applications/Dowse.app/Contents/MacOS/dowse-server"
        guard FileManager.default.fileExists(atPath: sibling) else {
            errorText = "dowse-server binary not found beside app."
            return
        }
        pairingCode = String(format: "%06d", Int.random(in: 100_000...999_999))
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: sibling)
        proc.arguments = ["--port", "7842", "--code", pairingCode]
        let pipe = Pipe()
        proc.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let url = obj["url"] as? String else { return }
            Task { @MainActor in
                self?.serverURL = url
            }
        }
        do {
            try proc.run()
            self.process = proc
            self.isRunning = true
            self.errorText = nil
        } catch {
            self.errorText = error.localizedDescription
        }
    }

    func stop() {
        process?.terminate()
        process = nil
        isRunning = false
        serverURL = "Not running"
    }
}

private struct PhoneTailscaleSettingsTab: View {
    @StateObject private var server = CompanionServerController()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Phone & Tailscale Access")
                        .font(DesignSystem.windowTitleFont)
                    Text("Access your Mac's files on the go from iOS, Android, or any mobile browser over Wi-Fi or Tailscale.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if server.isRunning {
                    Button("Stop Server") { server.stop() }
                        .buttonStyle(.bordered)
                } else {
                    Button("Start Companion Server") { server.start() }
                        .buttonStyle(.borderedProminent)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Status")
                        Spacer()
                        Text(server.isRunning ? "Running (read-only)" : "Off")
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(server.isRunning ? .green : .secondary)
                    }
                    Divider()
                    HStack {
                        Text("Tailscale / Local URL")
                        Spacer()
                        Text(server.serverURL)
                            .font(DesignSystem.monoFont)
                            .textSelection(.enabled)
                        if server.isRunning {
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(server.serverURL, forType: .string)
                            }
                            .controlSize(.small)
                        }
                    }
                    Divider()
                    HStack {
                        Text("6-digit pairing code")
                        Spacer()
                        Text(server.isRunning ? server.pairingCode : "—")
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(DesignSystem.accentText)
                            .textSelection(.enabled)
                    }
                    if server.isRunning,
                       let qrImage = Self.makeQRCode(from: "dowse://pair?url=\(server.serverURL)&code=\(server.pairingCode)") {
                        Divider()
                        HStack(spacing: 16) {
                            Image(nsImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 112, height: 112)
                                .padding(6)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Scan to pair iPhone or Android")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("Points straight to \(server.serverURL) with your 6-digit code. Zero cloud.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(8)
            }

            if let errorText = server.errorText {
                Text(errorText).font(.system(size: 12)).foregroundStyle(.red)
            }

            Text("Leave your Mac awake and connected to Tailscale (`100.x.y.z:7842`) to search, ask cited questions, and download files from iOS or Android anywhere. Paired tokens expire after 30 days.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(20)
        .background(DesignSystem.canvas)
    }

    private static func makeQRCode(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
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
