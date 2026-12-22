import SwiftUI
import Engine
import AppUI
import DesignSystem

/// History content: recent batches with undo. The Undo sheet is the conflict-resolution
/// surface from DESIGN 6, driven by the engine's planUndo data.
struct HistoryView: View {
    let state: DowseAppState
    @State private var batches: [ActionLedger.BatchSummary] = []
    @State private var undoSheet: UndoSheetModel?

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
            }
            .padding(.horizontal, 20)
            .frame(height: 52)

            if batches.isEmpty {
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
        if conflicts == 0 {
            return "\(DesignSystem.countString(ready, singular: "file")) go\(ready == 1 ? "es" : "") straight back."
        }
        return "\(DesignSystem.countString(ready, singular: "file")) go\(ready == 1 ? "es" : "") straight back. \(DesignSystem.countString(conflicts, singular: "file")) changed since, so choose for each."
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
                    status: status(for: entry.status)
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
            case .replace: resolutions[entryID] = .replace
            case .leaveIt: resolutions[entryID] = .leaveIt
            case .moveBackKeepEdits: resolutions[entryID] = .keepEdits
            }
        }
        _ = try? state.ledger.undo(batchID: uuid, resolutions: resolutions)
        onDismiss()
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
    @State private var semantic = true
    @State private var hotkeyConflict: String?

    var body: some View {
        FirstRunView(
            step: $step,
            folders: $folders,
            semanticSearchEnabled: $semantic,
            hotkeyDisplay: hotkeyConflict == nil ? "⌥Space" : "⌃⌥Space",
            hotkeyConflict: hotkeyConflict,
            onAddFolder: {
                state.promptAddWatchedFolder()
                folders = state.storedFolders.map {
                    FirstRunFolder(name: $0.name, path: $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), fileCountText: "Selected", estimateText: "On-device")
                }
            },
            onStart: {
                if let manager = AppServices.hotkeyManager, manager.register(.optionSpace) == .conflict {
                    hotkeyConflict = "⌥Space is already in use; fell back to ⌃⌥Space."
                    _ = manager.register(.controlOptionSpace)
                }
                state.rescanAllWatchedFolders()
                step = 3
            },
            onChangeHotkey: {
                if let manager = AppServices.hotkeyManager {
                    _ = manager.register(.controlOptionSpace)
                    hotkeyConflict = nil
                }
            },
            onFinish: {
                try? state.database.setSetting("1", forKey: "hasCompletedFirstRun")
                onFinish()
            }
        )
    }
}
