import SwiftUI
import DesignSystem

/// Per-row undo status (DESIGN §6): green ready, orange conflict, red can't undo now.
public enum UndoRowStatus: Equatable {
    case ready
    case nameTaken
    case editedSince
    case unavailable(reason: String)
}

public struct UndoRow: Identifiable, Equatable {
    public let id: String
    public let fileName: String
    public let summary: String
    public let status: UndoRowStatus
    public let wasCreated: Bool

    public init(id: String, fileName: String, summary: String, status: UndoRowStatus, wasCreated: Bool = false) {
        self.id = id
        self.fileName = fileName
        self.summary = summary
        self.status = status
        self.wasCreated = wasCreated
    }
}

public enum ConflictChoice: String, Equatable {
    // Name taken
    case keepBoth = "Keep both"
    case replace = "Replace"
    case leaveIt = "Leave it"
    // Edited since
    case moveBackKeepEdits = "Keep edits"
    case restoreSnapshot = "Replace with snapshot"
    case trashEditedCopy = "Move edited copy to Trash"

    public static func defaults(for status: UndoRowStatus, wasCreated: Bool = false) -> [ConflictChoice] {
        switch status {
        case .nameTaken:
            [.keepBoth, .replace, .leaveIt]
        case .editedSince:
            [.moveBackKeepEdits, wasCreated ? .trashEditedCopy : .restoreSnapshot]
        default:
            []
        }
    }
}

/// The undo sheet: 560 wide, attached to the window. Never overwrites a file silently.
public struct UndoSheetView: View {
    let batchName: String
    let summaryLine: String
    let rows: [UndoRow]
    @Binding var choices: [String: ConflictChoice]
    let onCancel: () -> Void
    let onUndo: () -> Void

    public init(
        batchName: String,
        summaryLine: String,
        rows: [UndoRow],
        choices: Binding<[String: ConflictChoice]>,
        onCancel: @escaping () -> Void,
        onUndo: @escaping () -> Void
    ) {
        self.batchName = batchName
        self.summaryLine = summaryLine
        self.rows = rows
        _choices = choices
        self.onCancel = onCancel
        self.onUndo = onUndo
    }

    /// Ready rows and conflicts that will change a file.
    private var undoableCount: Int {
        rows.filter { row in
            switch row.status {
            case .ready:
                return true
            case .nameTaken, .editedSince:
                let available = ConflictChoice.defaults(for: row.status, wasCreated: row.wasCreated)
                let choice = choices[row.id] ?? available.first ?? .leaveIt
                return choice != .leaveIt && choice != .moveBackKeepEdits
            case .unavailable:
                return false
            }
        }.count
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Undo \"\(batchName)\"?")
                    .font(DesignSystem.windowTitleFont)
                Text(summaryLine)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            List {
                readySection
                conflictSection
                unavailableSection
            }
            .listStyle(.inset)
            .frame(minHeight: 200, maxHeight: 320)

            Text("If this stops halfway, History shows exactly where, and you can resume.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(action: onUndo) {
                    Text("Undo \(DesignSystem.countString(undoableCount, singular: "file"))")
                }
                .buttonStyle(DesignSystem.PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(undoableCount == 0)
                .accessibilityLabel(Text("Undo \(DesignSystem.countString(undoableCount, singular: "file"))"))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 560)
    }

    private var readyRows: [UndoRow] {
        rows.filter { $0.status == .ready }
    }

    @ViewBuilder
    private var readySection: some View {
        if !readyRows.isEmpty {
            Section {
                HStack(spacing: 10) {
                    statusDot(.green, label: "Ready")
                    Text("\(DesignSystem.countString(readyRows.count, singular: "file")) go\(readyRows.count == 1 ? "es" : "") straight back")
                        .font(DesignSystem.bodyFont)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var conflictRows: [UndoRow] {
        rows.filter { $0.status == .nameTaken || $0.status == .editedSince }
    }

    @ViewBuilder
    private var conflictSection: some View {
        if !conflictRows.isEmpty {
            Section("Changed since — choose for each") {
                ForEach(conflictRows) { row in
                    HStack(spacing: 10) {
                        statusDot(.orange, label: "Conflict")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.fileName)
                                .font(DesignSystem.bodyFont)
                            Text(row.status == .nameTaken ? "Name taken at the original spot" : "Edited since the change")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { choices[row.id] ?? ConflictChoice.defaults(for: row.status, wasCreated: row.wasCreated).first ?? .leaveIt },
                            set: { choices[row.id] = $0 }
                        )) {
                            ForEach(ConflictChoice.defaults(for: row.status, wasCreated: row.wasCreated), id: \.self) { choice in
                                Text(choice.rawValue).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel(Text("Resolution for \(row.fileName)"))
                    }
                }
            }
        }
    }

    private var unavailableRows: [UndoRow] {
        rows.filter {
            if case .unavailable = $0.status {
                return true
            }
            return false
        }
    }

    @ViewBuilder
    private var unavailableSection: some View {
        if !unavailableRows.isEmpty {
            Section("Can't undo now") {
                ForEach(unavailableRows) { row in
                    HStack(spacing: 10) {
                        statusDot(.red, label: "Can't undo")
                        Text(row.fileName)
                            .font(DesignSystem.bodyFont)
                        Spacer()
                        if case .unavailable(let reason) = row.status {
                            Text(reason)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func statusDot(_ color: Color, label: String) -> some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(Text(label))
    }
}
