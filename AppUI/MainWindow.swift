import SwiftUI
import DesignSystem

/// Sidebar sections (DESIGN §5).
public enum SidebarItem: String, CaseIterable, Identifiable {
    case inbox = "Inbox"
    case library = "Library"
    case cleanup = "Cleanup"
    case rules = "Rules"
    case history = "History"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .inbox: "tray"
        case .library: "folder"
        case .cleanup: "sparkles"
        case .rules: "checklist"
        case .history: "clock.arrow.circlepath"
        }
    }
}

public struct WatchedFolder: Identifiable, Equatable {
    public let id = UUID()
    public let name: String
    public let isUnplugged: Bool

    public init(name: String, isUnplugged: Bool = false) {
        self.name = name
        self.isUnplugged = isUnplugged
    }
}

/// Main Window shell: NavigationSplitView, 220 pt vibrant sidebar, offline footer.
public struct MainWindowView: View {
    @Binding var selection: SidebarItem?
    let inboxCount: Int
    let reclaimableText: String
    let watchedFolders: [WatchedFolder]
    let searchableCount: Int
    let indexingStatus: String
    let content: (SidebarItem) -> AnyView

    public init(
        selection: Binding<SidebarItem?>,
        inboxCount: Int,
        reclaimableText: String,
        watchedFolders: [WatchedFolder],
        searchableCount: Int,
        indexingStatus: String = "Idle",
        content: @escaping (SidebarItem) -> AnyView
    ) {
        _selection = selection
        self.inboxCount = inboxCount
        self.reclaimableText = reclaimableText
        self.watchedFolders = watchedFolders
        self.searchableCount = searchableCount
        self.indexingStatus = indexingStatus
        self.content = content
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(220)
        } detail: {
            if let selection {
                content(selection)
            } else {
                Text("Select an item")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 900, minHeight: 560)
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section {
                sidebarRow(.inbox, trailing: inboxCount > 0 ? "\(inboxCount)" : nil)
                sidebarRow(.library, trailing: nil)
                sidebarRow(.cleanup, trailing: reclaimableText.isEmpty ? nil : reclaimableText, accentTrailing: true)
                sidebarRow(.rules, trailing: nil)
                sidebarRow(.history, trailing: nil)
            }
            Section("Watching") {
                ForEach(watchedFolders) { folder in
                    HStack {
                        Image(systemName: folder.isUnplugged ? "externaldrive.badge.xmark" : "externaldrive")
                            .accessibilityHidden(true)
                        Text(folder.isUnplugged ? "\(folder.name) · unplugged" : folder.name)
                            .foregroundStyle(folder.isUnplugged ? .tertiary : .primary)
                    }
                    .foregroundStyle(folder.isUnplugged ? .tertiary : .primary)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                if indexingStatus.hasPrefix("Indexing") || indexingStatus.hasPrefix("Paused") {
                    Label(indexingStatus, systemImage: indexingStatus.hasPrefix("Paused") ? "pause.circle" : "clock")
                        .font(.caption)
                        .foregroundStyle(indexingStatus.hasPrefix("Paused") ? .orange : .secondary)
                        .help(indexingStatus.hasPrefix("Paused") ? "Indexing resumes automatically when conditions improve." : "Indexed files are available while Dowse works.")
                }
                HStack(spacing: 6) {
                    Circle().fill(.green).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text("Offline").font(.system(size: 12))
                    Text("·")
                    Text(DesignSystem.countString(searchableCount, singular: "file"))
                        .font(DesignSystem.monoFont)
                }
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .accessibilityElement(children: .combine)

        }
    }

    private func sidebarRow(_ item: SidebarItem, trailing: String?, accentTrailing: Bool = false) -> some View {
        HStack {
            Label(item.rawValue, systemImage: item.icon)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(DesignSystem.monoFont)
                    .foregroundStyle(accentTrailing ? DesignSystem.accentText : .secondary)
            }
        }
        .tag(item)
    }
}

/// A Cleanup category tile (§5): the selected tile has an accent border — the screen's
/// one accent moment besides the action button.
public struct CleanupTile: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let detail: String

    public init(id: String, title: String, detail: String) {
        self.id = id
        self.title = title
        self.detail = detail
    }
}

public struct CleanupRowItem: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let keptCopy: String
    public let copies: Int
    public let sizeText: String
    public var isSelected: Bool

    public init(id: String, name: String, keptCopy: String, copies: Int, sizeText: String, isSelected: Bool) {
        self.id = id
        self.name = name
        self.keptCopy = keptCopy
        self.copies = copies
        self.sizeText = sizeText
        self.isSelected = isSelected
    }
}

/// Cleanup view: summary tiles, table with checkboxes, undo strip, bottom action bar.
public struct CleanupView: View {
    @Binding var tiles: [CleanupTile]
    @Binding var selectedTileID: String
    @Binding var rows: [CleanupRowItem]
    let undoStripText: String?
    let selectionSummary: String
    let actionLabel: String
    let onAction: () -> Void

    public init(
        tiles: Binding<[CleanupTile]>,
        selectedTileID: Binding<String>,
        rows: Binding<[CleanupRowItem]>,
        undoStripText: String?,
        selectionSummary: String,
        actionLabel: String,
        onAction: @escaping () -> Void
    ) {
        _tiles = tiles
        _selectedTileID = selectedTileID
        _rows = rows
        self.undoStripText = undoStripText
        self.selectionSummary = selectionSummary
        self.actionLabel = actionLabel
        self.onAction = onAction
    }

    public var body: some View {
        VStack(spacing: 0) {
            contentHeader
            HStack(spacing: 12) {
                ForEach(tiles) { tile in
                    tileView(tile)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            tableHeader
            List {
                ForEach($rows) { $row in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $row.isSelected)
                            .toggleStyle(.checkbox)
                            .accessibilityLabel(Text("Select \(row.name)"))
                        Text(row.name).lineLimit(1)
                        Text("keeps \(row.keptCopy)")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(row.copies) copies")
                            .foregroundStyle(.secondary)
                        Text(row.sizeText)
                            .font(DesignSystem.monoFont)
                            .frame(minWidth: 70, alignment: .trailing)
                    }
                }
            }
            .listStyle(.inset)

            if let undoStripText {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text(undoStripText)
                        .font(.system(size: 12))
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.1))
                .accessibilityElement(children: .combine)
            }

            HStack {
                Text(selectionSummary)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: onAction) {
                    Text(actionLabel)
                }
                .buttonStyle(DesignSystem.OreButtonStyle())
                .accessibilityLabel(Text(actionLabel))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(DesignSystem.canvas)
    }

    /// Content header (52 pt): title, one-line explainer, secondary button right.
    private var contentHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Cleanup")
                    .font(DesignSystem.windowTitleFont)
                Text("Nothing changes until you confirm. Everything is undoable.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Select all") {}
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
    }

    private func tileView(_ tile: CleanupTile) -> some View {
        let selected = tile.id == selectedTileID
        return Button {
            selectedTileID = tile.id
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(tile.title)
                    .font(DesignSystem.bodyFont)
                Text(tile.detail)
                    .font(DesignSystem.monoFont)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(DesignSystem.rowSelected)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? DesignSystem.ore : DesignSystem.hairline, lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(tile.title), \(tile.detail)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var tableHeader: some View {
        HStack(spacing: 10) {
            Text("").frame(width: 16)
            Text("Item")
            Spacer()
            Text("Copies")
            Text("Size")
                .frame(minWidth: 70, alignment: .trailing)
        }
        .font(DesignSystem.sectionLabelFont)
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }
}
