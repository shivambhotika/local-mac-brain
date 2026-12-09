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
            // The first-run flow is captured through its own screen; never as a stray sheet.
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
                SettingsNetworkView(
                    networkEnabled: Binding(
                        get: { state.networkEnabled },
                        set: { state.networkEnabled = $0 }
                    ),
                    entries: state.networkLog.map { event in
                        NetworkLogEntry(
                            timeText: Self.timeFormatter.string(from: Date(timeIntervalSince1970: event.occurredAt)),
                            purpose: event.purpose.rawValue,
                            host: event.host,
                            outcome: event.outcome.rawValue,
                            bytesText: Self.byteString(event.byteCount)
                        )
                    }
                )
                .frame(minWidth: 640, minHeight: 420)
                .onAppear { state.loadNetworkLog() }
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
    private var hotkeyManager: HotkeyManager?
    private let commandBarController = CommandBarController()
    private var commandBarHost: CommandBarHost?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // Fixture capture mode: real windows, temp-folder data only, compiled out of
        // Release builds entirely. Used by DowseUITests on CI and locally.
        if let configuration = AppServices.fixtureConfiguration, let state {
            // Activation makes this agent app's windows proper onscreen windows,
            // which ScreenCaptureKit capture relies on.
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
        let result = manager.register(.optionSpace)
        hotkeyManager = manager
        if result == .conflict {
            // First run and Settings surface this: the shortcut is already taken,
            // so offer control-option-space per PRODUCT_DECISIONS 3.
            _ = manager.register(.controlOptionSpace)
        }
    }

    @objc func toggleCommandBar() {
        guard let state else {
            return
        }
        if commandBarHost == nil {
            commandBarHost = CommandBarHost(state: state)
        }
        commandBarController.toggle { [weak self] in
            guard let host = self?.commandBarHost else {
                return AnyView(EmptyView())
            }
            return AnyView(CommandBarContainerView(host: host))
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

/// Live container bridging app state into the Command Bar view.
struct CommandBarContainerView: View {
    @ObservedObject var host: CommandBarHost

    var body: some View {
        let state = host.state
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
            tokens: [],
            groups: resultGroups(state),
            statusText: state.statusText,
            toast: nil,
            onSubmit: { openSelection(state) },
            onReveal: { revealSelection(state) },
            onActions: {}
        )
    }

    private func resultGroups(_ state: DowseAppState) -> [(label: String, rows: [CommandBarRow])] {
        guard !state.results.isEmpty else {
            return []
        }
        let rows = state.results.map { result in
            CommandBarRow(
                id: result.id,
                title: result.fileName,
                snippet: nil,
                location: abbreviatePath(result.directory),
                kindIcon: "doc",
                kindTint: .gray,
                matchRanges: result.matchRanges
            )
        }
        var groups: [(label: String, rows: [CommandBarRow])] = []
        if let first = rows.first {
            groups.append((label: "Best match", rows: [first]))
        }
        if rows.count > 1 {
            groups.append((label: "Files", rows: Array(rows.dropFirst())))
        }
        return groups
    }

    private func abbreviatePath(_ path: String) -> String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func openSelection(_ state: DowseAppState) {
        guard state.results.indices.contains(state.selection) else {
            return
        }
        let result = state.results[state.selection]
        NSWorkspace.shared.open(URL(fileURLWithPath: result.path))
    }

    private func revealSelection(_ state: DowseAppState) {
        guard state.results.indices.contains(state.selection) else {
            return
        }
        let result = state.results[state.selection]
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.path)])
    }
}

/// Main window: sidebar shell with Cleanup content.
struct DowseMainWindow: View {
    @ObservedObject var state: DowseAppState
    @State private var selection: SidebarItem? = .cleanup
    @State private var tiles: [CleanupTile] = [
        CleanupTile(id: "duplicates", title: "Duplicates", detail: "—"),
        CleanupTile(id: "installers", title: "Old installers", detail: "—"),
        CleanupTile(id: "screenshots", title: "Old screenshots", detail: "—")
    ]
    @State private var selectedTileID = "duplicates"
    @State private var rows: [CleanupRowItem] = []
    @State private var showingFirstRun = false

    var body: some View {
        MainWindowView(
            selection: $selection,
            inboxCount: 0,
            reclaimableText: "",
            watchedFolders: [],
            searchableCount: state.searchableCount
        ) { item in
            switch item {
            case .history:
                AnyView(HistoryView(state: state))
            case .cleanup:
                AnyView(CleanupView(
                    tiles: $tiles,
                    selectedTileID: $selectedTileID,
                    rows: $rows,
                    undoStripText: nil,
                    selectionSummary: "0 selected · keeps one copy of each · goes to Trash, undoable for 30 days",
                    actionLabel: "Move to Trash",
                    onAction: {}
                ))
            default:
                AnyView(
                    VStack {
                        Text(item.rawValue)
                            .font(DesignSystem.windowTitleFont)
                        Text("Nothing changes until you confirm.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DesignSystem.canvas)
                )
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
