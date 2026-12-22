import SwiftUI
import AppKit
import Engine
import AppUI
import DesignSystem

/// History content: recent batches with undo. The Undo sheet is the conflict-resolution
/// surface from DESIGN 6, driven by the engine's planUndo data.
struct HistoryView: View {
    let state: DowseAppState
    @State private var batches: [ActionLedger.BatchSummary] = []
    @State private var undoSheet: UndoSheetModel?
    @State private var showingAgents = false
    @State private var agentCalls: [MCPAuditEntry] = []

    struct UndoSheetModel: Identifiable {
        let id: String
        let batchName: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("History")
                        .font(DesignSystem.windowTitleFont)
                    Text("Everything Dowse changed, and how to reverse it.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("History type", selection: $showingAgents) {
                    Text("File Actions").tag(false)
                    Text("MCP Agent Calls").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 230)
            }
            .padding(.horizontal, 20)
            .frame(height: 52)

            if showingAgents {
                if agentCalls.isEmpty {
                    ContentUnavailableView("No agent calls yet", systemImage: "terminal",
                                           description: Text("Local read-only calls will appear here."))
                } else {
                    List(agentCalls) { call in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(call.tool).font(.callout.weight(.semibold))
                                Text(call.summary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Date(timeIntervalSince1970: call.timestamp), format: .dateTime.month().day().hour().minute())
                                .font(DesignSystem.monoFont).foregroundStyle(.secondary)
                        }
                    }.listStyle(.inset)
                }
            } else if batches.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    Text("Nothing yet.")
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                Spacer()
            } else {
                List(batches, id: \.id) { batch in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(batch.intentDescription)
                                .font(DesignSystem.bodyFont)
                            Text("\(DesignSystem.countString(batch.entryCount, singular: "file")) · \(Self.dateFormatter.string(from: Date(timeIntervalSince1970: batch.createdAt)))")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if batch.isReverted {
                            Text("Undone")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        } else {
                            Button("Undo…") {
                                undoSheet = UndoSheetModel(id: batch.id, batchName: batch.intentDescription)
                            }
                            .accessibilityLabel(Text("Undo \(batch.intentDescription)"))
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .background(DesignSystem.canvas)
        .onAppear {
            batches = (try? state.ledger.recentBatches()) ?? []
        }
        .task(id: showingAgents) {
            guard showingAgents else { return }
            while !Task.isCancelled {
                agentCalls = MCPAuditLog.recent(database: state.database)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .sheet(item: $undoSheet) { model in
            UndoSheetContainer(state: state, batchID: model.id, batchName: batchName(for: model)) {
                undoSheet = nil
                batches = (try? state.ledger.recentBatches()) ?? []
            }
        }
    }

    private func batchName(for model: UndoSheetModel) -> String {
        model.batchName
    }

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

/// Loads planUndo for a batch and renders the sheet; conflicts get per-row choices.
struct UndoSheetContainer: View {
    let state: DowseAppState
    let batchID: String
    let batchName: String
    let onDismiss: () -> Void

    @State private var rows: [UndoRow] = []
    @State private var choices: [String: ConflictChoice] = [:]
    @State private var errorText: String?

    var body: some View {
        Group {
            if let errorText {
                VStack(spacing: 12) {
                    Text(errorText)
                        .foregroundStyle(.secondary)
                    Button("Close", action: onDismiss)
                }
                .frame(width: 560, height: 160)
            } else {
                UndoSheetView(
                    batchName: batchName,
                    summaryLine: summaryLine,
                    rows: rows,
                    choices: $choices,
                    onCancel: onDismiss,
                    onUndo: performUndo
                )
            }
        }
        .onAppear(perform: loadPlan)
    }

    private var summaryLine: String {
        let ready = rows.filter { $0.status == .ready }.count
        let conflicts = rows.count - ready
        let readyText = "\(DesignSystem.countString(ready, singular: "file")) ready to undo."
        return conflicts == 0 ? readyText : "\(readyText) Review \(DesignSystem.countString(conflicts, singular: "other file")) below."
    }

    private func loadPlan() {
        guard let uuid = UUID(uuidString: batchID) else {
            errorText = "This batch can't be undone."
            return
        }
        do {
            let plan = try state.ledger.planUndo(batchID: uuid)
            rows = plan.entries.map { entry in
                UndoRow(
                    id: entry.entryID,
                    fileName: (entry.sourcePath as NSString).lastPathComponent,
                    summary: entry.sourcePath,
                    status: status(for: entry.status),
                    wasCreated: entry.operationType == "create"
                )
            }
        } catch {
            errorText = "This batch can't be undone."
        }
    }

    private func status(for analysis: UndoEntryStatus) -> UndoRowStatus {
        switch analysis {
        case .ready:
            return .ready
        case .conflict(.nameTaken):
            return .nameTaken
        case .conflict(.editedSince):
            return .editedSince
        case .unavailable(let reason):
            return .unavailable(reason: reason)
        }
    }

    private func performUndo() {
        guard let uuid = UUID(uuidString: batchID) else {
            return
        }
        var resolutions: [String: UndoConflictResolution] = [:]
        for (entryID, choice) in choices {
            switch choice {
            case .keepBoth: resolutions[entryID] = .keepBoth
            case .replace, .restoreSnapshot, .trashEditedCopy: resolutions[entryID] = .replace
            case .leaveIt: resolutions[entryID] = .leaveIt
            case .moveBackKeepEdits: resolutions[entryID] = .keepEdits
            }
        }
        do {
            let report = try state.ledger.undo(batchID: uuid, resolutions: resolutions)
            if report.failed > 0 {
                errorText = "Restored \(report.undone). \(report.failed) couldn't be restored. You can retry from History."
                return
            }
            state.showToast("Undid \(DesignSystem.countString(report.undone, singular: "file")).")
            onDismiss()
        } catch {
            errorText = "Undo couldn’t finish. \(error.localizedDescription)"
        }
    }
}

/// First-run presentation: shown once, recorded in the settings table.
struct FirstRunContainer: View {
    @ObservedObject var state: DowseAppState
    let onFinish: () -> Void

    @State private var step = 1
    @State private var folders: [FirstRunFolder] = [
        FirstRunFolder(name: "Downloads", path: "~/Downloads", fileCountText: "Recommended", estimateText: "Ready"),
        FirstRunFolder(name: "Desktop", path: "~/Desktop", fileCountText: "Recommended", estimateText: "Ready"),
        FirstRunFolder(name: "Documents", path: "~/Documents", fileCountText: "Recommended", estimateText: "Ready")
    ]
    @State private var semantic = AppleNaturalLanguageEmbeddingProvider.isNativeEmbeddingAvailable
    @State private var hotkeyConflict: String?
    @State private var setupError: String?
    @AppStorage("dowse.hotkey") private var shortcut = "optionSpace"

    var body: some View {
        FirstRunView(
            step: $step,
            folders: $folders,
            semanticSearchEnabled: $semantic,
            hotkeyDisplay: shortcut == "optionSpace" ? "⌥Space" : "⌃⌥Space",
            hotkeyConflict: hotkeyConflict,
            onAddFolder: pickFolder,
            onStart: {
                checkShortcut()
                step = 3
            },
            onChangeHotkey: {
                let alternative = shortcut == "optionSpace" ? "controlOptionSpace" : "optionSpace"
                guard AppServices.registerShortcut(alternative) else {
                    hotkeyConflict = "That shortcut is in use. Dowse kept your current shortcut."
                    return
                }
                shortcut = alternative
                hotkeyConflict = nil
            },
            onFinish: finish,
            askRuntime: state.askTierLabel,
            semanticAvailable: AppleNaturalLanguageEmbeddingProvider.isNativeEmbeddingAvailable,
            setupError: setupError
        )
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = (url.standardizedFileURL.path as NSString).abbreviatingWithTildeInPath
            if let index = folders.firstIndex(where: { $0.path == path }) {
                folders[index].isIncluded = true
            } else {
                folders.append(FirstRunFolder(name: url.lastPathComponent, path: path, fileCountText: "Added", estimateText: ""))
            }
        }
    }

    private func checkShortcut() {
        guard let manager = AppServices.hotkeyManager else { return }
        if manager.registeredHotkey == nil, !AppServices.registerShortcut(shortcut) {
            let alternative = shortcut == "optionSpace" ? "controlOptionSpace" : "optionSpace"
            if AppServices.registerShortcut(alternative) {
                shortcut = alternative
                hotkeyConflict = "Dowse selected an available alternate shortcut."
            } else {
                hotkeyConflict = "Both shortcuts are in use. You can still open Dowse from the menu bar."
            }
        }
    }

    private func finish() {
        do {
            for folder in folders where folder.isIncluded {
                let path = (folder.path as NSString).expandingTildeInPath
                _ = try state.bookmarkStore.addFolder(url: URL(fileURLWithPath: path, isDirectory: true))
            }
            try state.database.setSetting(semantic ? "1" : "0", forKey: "semanticSearchEnabled")
            try state.database.setSetting("1", forKey: "hasCompletedFirstRun")
            state.reloadFolders()
            state.rescanAllWatchedFolders()
            onFinish()
        } catch {
            setupError = "Setup couldn’t be saved. \(error.localizedDescription)"
        }
    }
}
