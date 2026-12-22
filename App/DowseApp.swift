import SwiftUI
import AppKit
import Engine
import AppUI
import DesignSystem

/// Holds the eagerly created app state. Created in the App struct's init, which runs
/// before any scene body or the application delegate, so no view ever renders without it.
@MainActor
enum AppServices {
    static var state: DowseAppState?
    static var hotkeyManager: HotkeyManager?

    @discardableResult
    static func registerShortcut(_ preset: String) -> Bool {
        let shortcut: HotkeyManager.Hotkey = preset == "controlOptionSpace" ? .controlOptionSpace : .optionSpace
        guard hotkeyManager?.register(shortcut) == .registered else { return false }
        UserDefaults.standard.set(preset, forKey: "dowse.hotkey")
        return true
    }
    #if DEBUG
    static var fixtureConfiguration: FixtureCapture.Configuration?
    #endif
}

@main
struct DowseApp: App {
    @NSApplicationDelegateAdaptor(DowseAppDelegate.self) private var delegate

    init() {
        #if DEBUG
        if let configuration = FixtureCapture.configuration(from: CommandLine.arguments) {
            AppServices.fixtureConfiguration = configuration
            let fixtureRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("dowse-fixture-state-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
            AppServices.state = try? DowseAppState(storageRoot: fixtureRoot)
            try? AppServices.state?.database.setSetting("1", forKey: "hasCompletedFirstRun")
            return
        }
        #endif
        AppServices.state = try? DowseAppState()
    }

    var body: some Scene {
        WindowGroup("Dowse") {
            if let state = AppServices.state {
                DowseMainWindow(state: state)
            } else {
                ProgressView()
            }
        }
        .windowResizability(.contentMinSize)

        Settings {
            if let state = AppServices.state {
                DowseSettingsView(state: state) { hotkey in
                    guard let manager = AppServices.hotkeyManager else { return .conflict }
                    return manager.register(hotkey)
                }
            }
        }
    }

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static func byteString(_ bytes: Int64) -> String {
        if bytes <= 0 {
            return "—"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

@MainActor
final class DowseAppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    var state: DowseAppState? {
        AppServices.state
    }
    private var statusItem: NSStatusItem?
    private let commandBarController = CommandBarController()
    private var commandBarHost: CommandBarHost?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let configuration = AppServices.fixtureConfiguration, let state {
            NSApp.activate(ignoringOtherApps: true)
            Task {
                await FixtureCapture.run(configuration: configuration, state: state)
            }
            return
        }
        #endif

        setupMenuBarItem()
        registerDefaultHotkey()
    }

    /// Menu bar glyph: the gold line and dot, 18 pt template image.
    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(named: "MenuBarGlyph") ?? NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Dowse")
            image?.isTemplate = true
            button.image = image
            button.action = #selector(toggleCommandBar)
            button.target = self
        }
        statusItem = item
    }

    private func registerDefaultHotkey() {
        let manager = HotkeyManager { [weak self] in
            Task { @MainActor in
                self?.toggleCommandBar()
            }
        }
        AppServices.hotkeyManager = manager
        let preset = UserDefaults.standard.string(forKey: "dowse.hotkey") ?? "optionSpace"
        if !AppServices.registerShortcut(preset) {
            AppServices.registerShortcut(preset == "optionSpace" ? "controlOptionSpace" : "optionSpace")
        }
    }

    @objc func toggleCommandBar() {
        guard let state else {
            return
        }
        state.preWarmInference()
        if commandBarHost == nil {
            commandBarHost = CommandBarHost(state: state)
        }
        commandBarController.toggle { [weak self] in
            guard let host = self?.commandBarHost else {
                return AnyView(EmptyView())
            }
            return AnyView(CommandBarContainerView(host: host, onDismiss: { [weak self] in
                self?.commandBarController.dismiss()
            }, onResize: { [weak self] wide in
                self?.commandBarController.resize(wide: wide)
            }))
        }
    }
}

/// Holds command-bar interaction state across panel presentations.
@MainActor
final class CommandBarHost: ObservableObject {
    let state: DowseAppState

    init(state: DowseAppState) {
        self.state = state
    }

    var mode: CommandBarMode {
        if state.query.hasPrefix("?") {
            return .ask
        }
        if state.query.hasPrefix(">") {
            return .do
        }
        return .search
    }
}

/// Full live container bridging hybrid search, split preview, `?` Ask, `>` Do,
/// and ⌘Z undo into the Command Bar.
struct CommandBarContainerView: View {
    let host: CommandBarHost
    @ObservedObject private var state: DowseAppState
    let onDismiss: () -> Void
    let onResize: (Bool) -> Void
    @State private var showingActions = false
    @State private var pendingTrash: URL?
    @State private var citation: AskResponse.Source?
    @State private var undo: HistoryView.UndoSheetModel?
    @State private var actionError: String?
    @FocusState private var modeInputFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(host: CommandBarHost, onDismiss: @escaping () -> Void = {}, onResize: @escaping (Bool) -> Void = { _ in }) {
        self.host = host
        _state = ObservedObject(wrappedValue: host.state)
        self.onDismiss = onDismiss
        self.onResize = onResize
    }

    private struct UnifiedItem: Identifiable {
        let id: String
        let fileName: String
        let path: String
        let snippet: String?
        let pageNumber: Int?
        let lineStart: Int?
        let mediaTimestampMs: Int?
        let matchRanges: [Range<String.Index>]
    }

    private var unifiedItems: [UnifiedItem] {
        var seenPaths = Set<String>()
        var output: [UnifiedItem] = []

        for hit in state.hybridResults {
            if seenPaths.insert(hit.path).inserted {
                let badge = FileKindVisuals.locationBadge(page: hit.pageNumber, lineStart: hit.lineStart, mediaTimestampMs: hit.mediaTimestampMs)
                let displaySnippet = badge.map { "[\($0)] \(hit.snippet)" } ?? hit.snippet
                output.append(UnifiedItem(
                    id: hit.chunkID,
                    fileName: hit.fileName,
                    path: hit.path,
                    snippet: displaySnippet,
                    pageNumber: hit.pageNumber,
                    lineStart: hit.lineStart,
                    mediaTimestampMs: hit.mediaTimestampMs,
                    matchRanges: []
                ))
            }
        }
        for hit in state.results {
            if seenPaths.insert(hit.path).inserted {
                output.append(UnifiedItem(
                    id: hit.id,
                    fileName: hit.fileName,
                    path: hit.path,
                    snippet: nil,
                    pageNumber: nil,
                    lineStart: nil,
                    mediaTimestampMs: nil,
                    matchRanges: hit.matchRanges
                ))
            }
        }
        guard let first = output.first else { return [] }
        let remainder = output.dropFirst()
        func isScreenshot(_ item: UnifiedItem) -> Bool {
            FileKindVisuals.iconAndTint(for: item.fileName).icon == "camera.viewfinder"
        }
        return [first] + remainder.filter { !isScreenshot($0) } + remainder.filter(isScreenshot)
    }

    private var selectedItem: UnifiedItem? {
        let items = unifiedItems
        guard items.indices.contains(state.selection) else { return items.first }
        return items[state.selection]
    }

    var body: some View {
        let items = unifiedItems
        HStack(spacing: 0) {
            if host.mode == .search {
                HStack(spacing: 0) {
                    CommandBarView(
                        query: Binding(
                            get: { state.query },
                            set: { state.query = $0; state.search() }
                        ),
                        selection: Binding(
                            get: { state.selection },
                            set: { state.selection = $0 }
                        ),
                        mode: host.mode,
                        tokens: state.activeTokens,
                        groups: resultGroups(items),
                        statusText: state.statusText,
                        toast: state.toastMessage,
                        onSubmit: { openSelection(items) },
                        onReveal: { revealSelection(items) },
                        onActions: { showingActions.toggle() },
                        isEmbedded: true,
                        onTogglePreview: { state.showPreview.toggle() }
                    )
                    if state.showPreview, let selected = selectedItem {
                        Divider().overlay(DesignSystem.hairline)
                        SplitPreviewView(
                            path: selected.path,
                            fileName: selected.fileName,
                            snippet: selected.snippet,
                            pageNumber: selected.pageNumber,
                            lineStart: selected.lineStart,
                            mediaTimestampMs: selected.mediaTimestampMs,
                            onOpen: { NSWorkspace.shared.open(URL(fileURLWithPath: selected.path)) },
                            onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: selected.path)]) }
                        )
                        .frame(width: 339, height: 500)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    // Header reused cleanly with mode chip
                    HStack(spacing: 10) {
                        Text(host.mode == .ask ? "Ask" : "Do")
                            .font(DesignSystem.sectionLabelFont)
                            .foregroundStyle(DesignSystem.onOreFill)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(DesignSystem.ore.opacity(0.9))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        TextField(
                            host.mode == .ask ? "Ask across your files…" : "Describe a file chore…",
                            text: Binding(
                                get: { state.query },
                                set: { state.query = $0; state.search() }
                            )
                        )
                        .textFieldStyle(.plain)
                        .font(DesignSystem.queryFont)
                        .focused($modeInputFocused)
                        .onAppear { modeInputFocused = true }
                        .onSubmit {
                            if host.mode == .ask {
                                state.runAsk()
                            } else if state.doPreview != nil {
                                state.executeCurrentChore()
                            } else {
                                state.buildChorePreview()
                            }
                        }
                        Spacer()
                        if host.mode == .ask || state.doPreview == nil {
                            Button(host.mode == .ask ? "Ask" : "Preview") {
                                if host.mode == .ask { state.runAsk() }
                                else { state.buildChorePreview() }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 60)

                    Divider().overlay(DesignSystem.hairline)

                    if host.mode == .ask {
                        AskResultView(
                            isLoading: state.askIsLoading,
                            response: state.askResponse,
                            tierLabel: state.askTierLabel,
                            onOpenSource: { citation = $0 },
                            onSearchFile: { fileName in
                                state.query = fileName
                                state.search()
                            }
                        )
                    } else {
                        DoPreviewView(
                            preview: state.doPreview,
                            errorMessage: state.doError,
                            isRunning: state.doIsRunning,
                            onRun: { state.executeCurrentChore() },
                            onCancel: {
                                state.doPreview = nil
                                state.doPlan = nil
                                state.doError = nil
                            }
                        )
                    }
                    Spacer(minLength: 0)
                    Divider().overlay(DesignSystem.hairline)
                    HStack {
                        Label(state.toastMessage ?? state.statusText, systemImage: "circle.fill")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if state.lastBatchID != nil {
                            Button("Undo") { showUndo() }.keyboardShortcut("z", modifiers: .command)
                        }
                    }
                    .padding(.horizontal, 16).frame(height: 40)
                }
                .frame(width: 760, height: 500)
                if host.mode == .ask, let source = citation {
                    Divider().overlay(DesignSystem.hairline)
                    SplitPreviewView(
                        path: source.path, fileName: source.fileName, snippet: nil,
                        pageNumber: source.pageNumber, lineStart: source.lineStart,
                        mediaTimestampMs: source.mediaTimestampMs,
                        onOpen: { NSWorkspace.shared.open(URL(fileURLWithPath: source.path)) },
                        onReveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: source.path)]) }
                    )
                    .frame(width: 339, height: 500)
                }
            }
        }
        .frame(height: 500)
        .background {
            if reduceTransparency { DesignSystem.panelSolid } else { Rectangle().fill(.regularMaterial) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DesignSystem.hairline))
        .onChange(of: wide, initial: true) { _, value in onResize(value) }
        .onChange(of: state.query) { _, _ in citation = nil }
        .onExitCommand {
            if showingActions { showingActions = false }
            else if citation != nil { citation = nil }
            else if state.showPreview && host.mode == .search { state.showPreview = false }
            else if state.doPreview != nil { state.doPreview = nil; state.doPlan = nil }
            else { onDismiss() }
        }
        .background {
            Group {
                Button("Actions") { if host.mode == .search, selectedItem != nil { showingActions.toggle() } }
                    .keyboardShortcut("k", modifiers: .command)
                Button("Reveal") { revealSelection(items) }
                    .keyboardShortcut(.return, modifiers: .command)
                Button("Undo") { showUndo() }
                    .keyboardShortcut("z", modifiers: .command)
                Button("Move") { handleAction("move") }
                    .keyboardShortcut("m", modifiers: .command)
                Button("Trash") { handleAction("trash") }
                    .keyboardShortcut(.delete, modifiers: .command)
            }.opacity(0).accessibilityHidden(true).frame(width: 0, height: 0)
        }
        .sheet(item: $undo) { model in
            UndoSheetContainer(state: state, batchID: model.id, batchName: model.batchName) {
                undo = nil
                state.search()
            }
        }
        .confirmationDialog("Move to Trash?", isPresented: Binding(
            get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }
        ), presenting: pendingTrash) { url in
            Button("Move to Trash", role: .destructive) {
                do {
                    state.lastBatchID = try state.ledger.executeTrash([TrashPlan(source: url)], intentDescription: "Trash \(url.lastPathComponent)")
                    state.showToast("Moved \(url.lastPathComponent) to Trash. ⌘Z to undo.")
                    state.search()
                } catch { actionError = error.localizedDescription }
            }
        } message: { url in
            Text("\((url.path as NSString).abbreviatingWithTildeInPath) → Trash. You can undo this in History.")
        }
        .alert("File action unavailable", isPresented: Binding(
            get: { actionError != nil }, set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: { Text(actionError ?? "") }
        .popover(isPresented: $showingActions, arrowEdge: .bottom) {
            ActionPanelView(items: ActionPanelItem.standard, filter: "") { item in
                showingActions = false
                handleAction(item.id)
            }
        }
        .onKeyPress(.rightArrow) {
            guard host.mode == .search, !items.isEmpty else { return .ignored }
            state.showPreview = true
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard host.mode == .search, !items.isEmpty else { return .ignored }
            state.selection = min(items.count - 1, state.selection + 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard host.mode == .search, !items.isEmpty else { return .ignored }
            state.selection = max(0, state.selection - 1)
            return .handled
        }
    }

    private var wide: Bool {
        (host.mode == .search && state.showPreview && selectedItem != nil)
            || (host.mode == .ask && citation != nil)
    }

    private func showUndo() {
        guard let summaries = try? state.ledger.recentBatches(),
              let batch = summaries.first(where: { !$0.isReverted }) else {
            state.showToast("Nothing to undo.")
            return
        }
        undo = HistoryView.UndoSheetModel(id: batch.id, batchName: batch.intentDescription)
    }

    private func resultGroups(_ items: [UnifiedItem]) -> [(label: String, rows: [CommandBarRow])] {
        guard !items.isEmpty else { return [] }
        let rows = items.map { item in
            let visual = FileKindVisuals.iconAndTint(for: item.fileName)
            return CommandBarRow(
                id: item.id,
                title: item.fileName,
                snippet: item.snippet,
                location: abbreviatePath((item.path as NSString).deletingLastPathComponent),
                kindIcon: visual.icon,
                kindTint: visual.tint,
                matchRanges: item.matchRanges
            )
        }
        var groups: [(label: String, rows: [CommandBarRow])] = []
        if let first = rows.first {
            groups.append((label: "Best match", rows: [first]))
        }
        let rest = Array(rows.dropFirst())
        let screenshots = rest.filter { $0.kindIcon == "camera.viewfinder" }
        let files = rest.filter { $0.kindIcon != "camera.viewfinder" }
        if !files.isEmpty {
            groups.append((label: "Files", rows: files))
        }
        if !screenshots.isEmpty {
            groups.append((label: "Screenshots", rows: screenshots))
        }
        return groups
    }

    private func handleAction(_ id: String) {
        guard let selected = selectedItem else { return }
        let url = URL(fileURLWithPath: selected.path)
        switch id {
        case "open": NSWorkspace.shared.open(url)
        case "reveal": NSWorkspace.shared.activateFileViewerSelecting([url])
        case "quicklook": state.showPreview.toggle()
        case "copypath":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(selected.path, forType: .string)
            state.showToast("Copied path")
        case "ask":
            state.query = "? Tell me about \(selected.fileName)"
            state.runAsk()
        case "move":
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.prompt = "Preview Move"
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            do {
                let plan = ChorePlan.move(files: [url], destination: destination)
                let preview = try state.choreExecutor.preview(plan)
                state.query = "> move \(selected.fileName)"
                state.doPlan = plan
                state.doPreview = preview
            } catch { actionError = error.localizedDescription }
        case "trash":
            pendingTrash = url
        default:
            break
        }
    }

    private func abbreviatePath(_ path: String) -> String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func openSelection(_ items: [UnifiedItem]) {
        guard let selected = selectedItem else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: selected.path))
    }

    private func revealSelection(_ items: [UnifiedItem]) {
        guard let selected = selectedItem else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: selected.path)])
    }
}

/// Main window: sidebar shell with all five live views.
struct DowseMainWindow: View {
    @ObservedObject var state: DowseAppState
    @State private var selection: SidebarItem? = .inbox
    @State private var showingFirstRun = false

    var body: some View {
        MainWindowView(
            selection: $selection,
            inboxCount: state.watchedFolders.count,
            reclaimableText: state.reclaimableText,
            watchedFolders: state.watchedFolders,
            searchableCount: state.searchableCount,
            indexingStatus: state.indexingProgressText
        ) { item in
            switch item {
            case .inbox:
                AnyView(InboxView(state: state))
            case .library:
                AnyView(LibraryBrowserView(state: state))
            case .cleanup:
                AnyView(LiveCleanupView(state: state))
            case .rules:
                AnyView(RulesView(state: state))
            case .history:
                AnyView(HistoryView(state: state))
            }
        }
        .onAppear {
            state.refreshStatus()
            if (try? state.database.setting(forKey: "hasCompletedFirstRun")) != "1" {
                showingFirstRun = true
            }
        }
        .sheet(isPresented: $showingFirstRun) {
            FirstRunContainer(state: state) {
                showingFirstRun = false
            }
        }
    }
}
