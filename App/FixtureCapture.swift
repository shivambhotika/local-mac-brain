import SwiftUI
import AppKit
import ScreenCaptureKit
import Engine
import AppUI
import DesignSystem

// Fixture capture exists only for the capture pipeline (DowseUITests, canonical
// renders). It must never ship: Release builds compile it out entirely, and the
// launch-argument handling in DowseApp is wrapped the same way, so a Release binary
// ignores -fixtureMode and behaves as the normal app. DowseUITests verifies this.
#if DEBUG

/// Fixture capture mode (launch arguments):
///   -fixtureMode YES -fixtureScreen <name> -fixtureAppearance <dark|light> -fixtureOutputDir <path>
///
/// Seeds real fixture data in a temporary folder, presents one real window of the app,
/// captures it through ScreenCaptureKit (compositor-level: materials, vibrancy and sheets
/// render exactly as the user sees them), writes the PNG and exits. One screen per launch
/// keeps every capture deterministic; the UI test drives the matrix.
@MainActor
enum FixtureCapture {

    /// CI debugging trail: every significant step and failure is appended to
    /// capture-log.txt in the output directory, since fixture-mode stderr is not
    /// always collectable when the app is launched via LaunchServices.
    nonisolated static func log(_ message: String, to configuration: Configuration?) {
        let line = "\(message)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
        guard let configuration else {
            return
        }
        let url = configuration.outputDirectory.appendingPathComponent("capture-log.txt")
        try? FileManager.default.createDirectory(at: configuration.outputDirectory, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    struct Configuration {
        var screen: String
        var appearance: NSAppearance.Name
        var outputDirectory: URL
        /// ScreenCaptureKit captures are compositor-true (materials, vibrancy) but
        /// require Screen Capture permission, and macOS re-prompts for every ad-hoc
        /// rebuild because the cdhash changes. SCK is therefore opt-in: the default
        /// engine renders the real window's own view hierarchy, which needs no
        /// permission, never prompts and works identically on CI. Pass
        /// `-fixtureCaptureEngine sck` to regenerate canonical renders locally.
        var useScreenCaptureKit: Bool = false
    }

    static func configuration(from arguments: [String]) -> Configuration? {
        guard arguments.contains("-fixtureMode") else {
            return nil
        }
        func value(for key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), arguments.indices.contains(index + 1) else {
                return nil
            }
            return arguments[index + 1]
        }
        guard let screen = value(for: "-fixtureScreen"),
              let outputPath = value(for: "-fixtureOutputDir") else {
            return nil
        }
        let appearance: NSAppearance.Name = value(for: "-fixtureAppearance") == "light" ? .aqua : .darkAqua
        return Configuration(
            screen: screen,
            appearance: appearance,
            outputDirectory: URL(fileURLWithPath: outputPath, isDirectory: true),
            useScreenCaptureKit: value(for: "-fixtureCaptureEngine") == "sck"
        )
    }

    // MARK: - Entry point

    /// A single launch captures the whole matrix: every screen in both appearances.
    /// Appearance is forced per window (`window.appearance`), which SwiftUI hosting
    /// views and materials honour, so one process can produce light and dark captures.
    /// One launch matters because XCTest pays a large per-launch cost waiting for the
    /// app to idle; ten separate launches made the CI pipeline slow and flaky.
    static func run(configuration: Configuration, state: DowseAppState) async {
        do {
            let fixture = try FixtureData(state: state)
            try fixture.seed()

            let appearances: [(suffix: String, name: NSAppearance.Name)] =
                configuration.screen == "all"
                    ? [("dark", .darkAqua), ("light", .aqua)]
                    : [(configuration.appearance == .aqua ? "light" : "dark", configuration.appearance)]
            let screens = configuration.screen == "all"
                ? ["command-bar", "main-window", "undo-sheet", "first-run", "settings"]
                : [configuration.screen]

            for (suffix, appearanceName) in appearances {
                let appearance = NSAppearance(named: appearanceName)
                NSApp.appearance = appearance
                for screen in screens {
                    log("starting \(screen)-\(suffix)", to: configuration)
                    do {
                        try await capture(screen: screen, fixture: fixture, configuration: configuration, suffix: suffix, appearance: appearance, measureWarmOpen: suffix == "dark")
                    } catch {
                        log("capture \(screen)-\(suffix) failed: \(error)", to: configuration)
                    }
                }
            }
        } catch {
            log("fixture capture failed: \(error)", to: configuration)
        }
        log("fixture run complete", to: configuration)
        exit(0)
    }

    private static func capture(screen: String, fixture: FixtureData, configuration: Configuration, suffix: String, appearance: NSAppearance?, measureWarmOpen: Bool = true) async throws {
        switch screen {
        case "command-bar":
            try await captureCommandBar(fixture: fixture, configuration: configuration, suffix: suffix, appearance: appearance, measureWarmOpen: measureWarmOpen)
        case "main-window":
            try await captureMainWindow(configuration: configuration, suffix: suffix, appearance: appearance)
        case "undo-sheet":
            try await captureUndoSheet(fixture: fixture, configuration: configuration, suffix: suffix, appearance: appearance)
        case "first-run":
            try await captureWindow(
                rootView: FirstRunView(
                    step: .constant(2),
                    folders: .constant(fixture.firstRunFolders),
                    semanticSearchEnabled: .constant(true),
                    hotkeyDisplay: "⌥Space",
                    hotkeyConflict: nil,
                    onAddFolder: {}, onStart: {}, onChangeHotkey: {}, onFinish: {}
                ).frame(width: 520, height: 480),
                size: NSSize(width: 520, height: 480),
                named: "first-run-\(suffix)",
                configuration: configuration,
                appearance: appearance
            )
        case "settings":
            fixture.state.loadNetworkLog()
            try await captureWindow(
                rootView: SettingsNetworkView(
                    networkEnabled: .constant(false),
                    entries: fixture.networkLogEntries
                ).frame(width: 640, height: 420),
                size: NSSize(width: 640, height: 420),
                named: "settings-network-\(suffix)",
                configuration: configuration,
                appearance: appearance
            )
        default:
            FileHandle.standardError.write(Data("unknown fixture screen\n".utf8))
        }
    }

    // MARK: - Screens

    private static func captureCommandBar(fixture: FixtureData, configuration: Configuration, suffix: String, appearance: NSAppearance?, measureWarmOpen: Bool) async throws {
        let state = fixture.state
        state.query = "receipt"
        state.search()

        let controller = CommandBarController()
        controller.present {
            CommandBarContainerView(host: CommandBarHost(state: state))
        }
        try await settle()

        // Measure warm open: dismiss, then re-present 10 times, timing from the present
        // call to the animation-completed callback. Median goes into warm-open.txt.
        // Only measured once per launch (the dark run) since the number is appearance-independent.
        if measureWarmOpen {
            controller.dismiss()
            try await pause(0.4)
            var samples: [Double] = []
            for _ in 0..<10 {
                var elapsed = -1.0
                let start = CFAbsoluteTimeGetCurrent()
                controller.onPresented = {
                    elapsed = CFAbsoluteTimeGetCurrent() - start
                }
                controller.present {
                    CommandBarContainerView(host: CommandBarHost(state: state))
                }
                try await pause(0.45)
                if elapsed >= 0 {
                    samples.append(elapsed)
                }
                controller.dismiss()
                try await pause(0.25)
            }
            if !samples.isEmpty {
                samples.sort()
                let median = samples[samples.count / 2]
                let text = "warm-open median: \(String(format: "%.0f", median * 1000)) ms over \(samples.count) samples\n"
                try text.write(to: configuration.outputDirectory.appendingPathComponent("warm-open.txt"), atomically: true, encoding: .utf8)
            }
        }

        // Final presentation is the one we capture.
        controller.present {
            CommandBarContainerView(host: CommandBarHost(state: state))
        }
        if let panel = controller.panel {
            panel.appearance = appearance
        }
        try await settle()
        if let panel = controller.panel {
            try await capture(window: panel, named: "command-bar-\(suffix)", configuration: configuration)
        }

        // The action panel is a view, captured inside a real material window.
        try await captureWindow(
            rootView: ActionPanelView(items: ActionPanelItem.standard, filter: "", onSelect: { _ in })
                .padding(.vertical, 6),
            size: NSSize(width: 300, height: 268),
            named: "action-panel-\(suffix)",
            configuration: configuration,
            materialBackground: true,
            appearance: appearance
        )
    }

    private static func captureMainWindow(configuration: Configuration, suffix: String, appearance: NSAppearance?) async throws {
        try await pause(1.0)
        guard let window = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.frame.width > 400 }) else {
            FileHandle.standardError.write(Data("no main window found\n".utf8))
            return
        }
        window.appearance = appearance
        window.setContentSize(NSSize(width: 1000, height: 620))
        window.center()
        try await settle()
        try await capture(window: window, named: "main-window-\(suffix)", configuration: configuration)
    }

    private static func captureUndoSheet(fixture: FixtureData, configuration: Configuration, suffix: String, appearance: NSAppearance?) async throws {
        // A real attached sheet: the parent is the running main window, the sheet content
        // is the production UndoSheetView fed by the fixture's real ledger batch.
        guard let parent = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else {
            FileHandle.standardError.write(Data("no parent window for sheet\n".utf8))
            return
        }
        parent.appearance = appearance
        parent.setContentSize(NSSize(width: 1000, height: 620))
        parent.center()

        let rows = try fixture.undoRows()
        let sheetView = UndoSheetView(
            batchName: fixture.batchName,
            summaryLine: fixture.summaryLine(for: rows),
            rows: rows,
            choices: .constant([:]),
            onCancel: {}, onUndo: {}
        )
        let hosting = NSHostingController(rootView: sheetView)
        let sheet = NSWindow(contentViewController: hosting)
        sheet.styleMask = [.titled]
        sheet.titleVisibility = .hidden
        parent.beginSheet(sheet) { _ in }
        try await settle()
        if configuration.useScreenCaptureKit {
            // Compositor capture of the parent includes the attached sheet exactly as
            // the user sees it; fall back to the sheet alone if that fails.
            do {
                try await capture(window: parent, named: "undo-sheet-\(suffix)", configuration: configuration)
            } catch {
                log("parent capture failed, capturing sheet window directly", to: configuration)
                try await capture(window: sheet, named: "undo-sheet-\(suffix)", configuration: configuration)
            }
        } else {
            // View rendering cannot see attached sheets (they are separate windows),
            // so the sheet itself is the capture subject. The sheet is real and
            // attached — only the composited presentation is lost.
            try await capture(window: sheet, named: "undo-sheet-\(suffix)", configuration: configuration)
        }
        parent.endSheet(sheet)
    }

    // MARK: - Capture plumbing

    private static func captureWindow<Content: View>(
        rootView: Content,
        size: NSSize,
        named: String,
        configuration: Configuration,
        materialBackground: Bool = false,
        appearance: NSAppearance? = nil
    ) async throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        if materialBackground {
            window.backgroundColor = .clear
            window.isOpaque = false
        }
        window.contentView = NSHostingView(rootView: rootView)
        window.appearance = appearance
        window.center()
        window.orderFront(nil)
        try await settle()
        try await capture(window: window, named: named, configuration: configuration)
        window.orderOut(nil)
    }

    private static func capture(window: NSWindow, named: String, configuration: Configuration) async throws {
        // Both the shareable-content listing and the capture itself fail transiently
        // (-3811, missing windows) while the window server settles, so the whole
        // lookup-and-capture sequence is retried with growing backoff. Two structural
        // cases shortcut the retry loop: a timeout means Screen Capture permission is
        // denied (TCC denial leaves SCK completion handlers permanently unfired), in
        // which case every later capture in this run is denied too; and when captures
        // are impossible the fallback renders the real on-screen window's own view
        // hierarchy — layout, sheets and split views are genuine, only compositor-level
        // material blending is approximated.
        var image: CGImage?
        var lastError: Error?
        if configuration.useScreenCaptureKit && !screenCaptureDenied {
            for attempt in 0..<8 {
                do {
                    if attempt > 0 {
                        try await pause(0.6 + Double(attempt) * 0.5)
                        window.orderFront(nil)
                    }
                    let content = try await withTimeout(5) {
                        SendableBox(try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false))
                    }.value
                    guard let scWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
                        lastError = NSError(domain: "FixtureCapture", code: 2, userInfo: [
                            NSLocalizedDescriptionKey: "window not shareable for \(named)"
                        ])
                        continue
                    }
                    let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                    let streamConfiguration = SCStreamConfiguration()
                    streamConfiguration.width = Int(scWindow.frame.width * 2)
                    streamConfiguration.height = Int(scWindow.frame.height * 2)
                    streamConfiguration.showsCursor = false
                    let filterBox = SendableBox(filter)
                    let configurationBox = SendableBox(streamConfiguration)
                    image = try await withTimeout(5) {
                        SendableBox(try await SCScreenshotManager.captureImage(contentFilter: filterBox.value, configuration: configurationBox.value))
                    }.value
                    lastError = nil
                    break
                } catch {
                    lastError = error
                    if (error as NSError).code == 3 {
                        screenCaptureDenied = true
                        log("screen capture permission denied — falling back to view rendering for this run", to: configuration)
                        break
                    }
                }
            }
        }
        if image == nil, let fallback = renderWindowView(window) {
            log("\(named): using view-rendered capture (materials approximated)", to: configuration)
            writePNG(fallback, named: named, configuration: configuration)
            return
        }
        guard let image else {
            throw lastError ?? NSError(domain: "FixtureCapture", code: 1)
        }
        let bitmap = NSBitmapImageRep(cgImage: image)
        writePNG(bitmap, named: named, configuration: configuration)
    }

    private static var screenCaptureDenied = false

    /// Renders the window's real content view hierarchy into a bitmap. Everything
    /// structural — split view columns, rows, attached sheet contents, labels — is
    /// exactly what is on screen; NSVisualEffectView material blending is compositor
    /// work and renders as its flat base colour here.
    private static func renderWindowView(_ window: NSWindow) -> NSBitmapImageRep? {
        guard let view = window.contentView else {
            return nil
        }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func writePNG(_ bitmap: NSBitmapImageRep, named: String, configuration: Configuration) {
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            return
        }
        try? FileManager.default.createDirectory(at: configuration.outputDirectory, withIntermediateDirectories: true)
        try? png.write(to: configuration.outputDirectory.appendingPathComponent("\(named).png"))
        log("captured \(named)", to: configuration)
    }

    /// ScreenCaptureKit's types predate strict concurrency annotations; the box
    /// carries them across the timeout task group without tripping Sendable checks.
    private struct SendableBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) {
            self.value = value
        }
    }

    /// ScreenCaptureKit's completion handlers may never fire at all when TCC denies
    /// access (no error, no result), which would hang the fixture run forever. Race
    /// every SCK call against a timeout so a denied capture fails fast and the matrix
    /// still completes its remaining windows.
    private static func withTimeout<T: Sendable>(_ seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw NSError(domain: "FixtureCapture", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "capture timed out — Screen Capture permission is likely denied for this process"
                ])
            }
            let result = try await group.next()
            group.cancelAll()
            guard let result else {
                throw NSError(domain: "FixtureCapture", code: 4)
            }
            return result
        }
    }

    /// Give the window server and SwiftUI enough run-loop time to layout and composite.
    private static func settle() async throws {
        try await pause(1.2)
    }

    private static func pause(_ seconds: Double) async throws {
        // Main-actor sleep yields the run loop, so layout and window-server
        // round-trips complete on their own.
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

// MARK: - Fixture data

@MainActor
final class FixtureData {
    let state: DowseAppState
    let root: URL
    var batchID: UUID?
    let batchName = "Move receipts to Finance"

    init(state: DowseAppState) throws {
        self.state = state
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-fixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Seeds real files on disk plus index rows and one ledger batch with a conflict.
    func seed() throws {
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let finance = root.appendingPathComponent("Finance", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: finance, withIntermediateDirectories: true)

        let names = [
            "receipt-march-2026.pdf",
            "receipts-2025.zip",
            "receipt-april.pdf",
            "receipt-may.pdf",
            "notes.txt",
            "photo-scan.jpg"
        ]
        for name in names {
            try Data("fixture content for \(name)".utf8).write(to: downloads.appendingPathComponent(name))
        }
        let store = FileIdentityStore(database: state.database)
        _ = try store.registerFiles(at: names.map { downloads.appendingPathComponent($0) })

        // A real move batch so History and the undo sheet have production data.
        let movedNames = ["receipt-january.pdf", "receipt-february.pdf", "invoice-october.pdf", "tax-summary.pdf"]
        var plans: [MovePlan] = []
        for name in movedNames {
            let source = downloads.appendingPathComponent(name)
            try Data("fixture \(name)".utf8).write(to: source)
            plans.append(MovePlan(source: source, destination: finance.appendingPathComponent(name)))
        }
        batchID = try state.ledger.executeMoves(plans, intentDescription: batchName)

        // One conflict: a new file now occupies invoice-october's original path (name taken),
        // and one file was edited since the move (content drift is move-agnostic here).
        try Data("a newer file with the same name".utf8)
            .write(to: downloads.appendingPathComponent("invoice-october.pdf"))

        state.refreshStatus()
    }

    /// Real undo rows derived from the engine's planUndo.
    func undoRows() throws -> [UndoRow] {
        guard let batchID else {
            return []
        }
        let plan = try state.ledger.planUndo(batchID: batchID)
        return plan.entries.map { entry in
            UndoRow(
                id: entry.entryID,
                fileName: (entry.sourcePath as NSString).lastPathComponent,
                summary: entry.sourcePath,
                status: status(for: entry.status)
            )
        }
    }

    func summaryLine(for rows: [UndoRow]) -> String {
        let ready = rows.filter { $0.status == .ready }.count
        let conflicts = rows.count - ready
        if conflicts == 0 {
            return "\(DesignSystem.countString(ready, singular: "file")) go\(ready == 1 ? "es" : "") straight back."
        }
        return "\(DesignSystem.countString(ready, singular: "file")) go\(ready == 1 ? "es" : "") straight back. \(DesignSystem.countString(conflicts, singular: "file")) changed since, so choose for each."
    }

    private func status(for analysis: UndoEntryStatus) -> UndoRowStatus {
        switch analysis {
        case .ready: return .ready
        case .conflict(.nameTaken): return .nameTaken
        case .conflict(.editedSince): return .editedSince
        case .unavailable(let reason): return .unavailable(reason: reason)
        }
    }

    var firstRunFolders: [FirstRunFolder] {
        [
            FirstRunFolder(name: "Downloads", path: "~/Downloads", fileCountText: "2,140 files", estimateText: "2 min"),
            FirstRunFolder(name: "Desktop", path: "~/Desktop", fileCountText: "480 files", estimateText: "30 s"),
            FirstRunFolder(name: "Documents", path: "~/Documents", fileCountText: "12,880 files", estimateText: "9 min")
        ]
    }

    var networkLogEntries: [NetworkLogEntry] {
        [
            NetworkLogEntry(timeText: "10:41:03", purpose: "updateCheck", host: "github.com", outcome: "deniedKillSwitch", bytesText: "—"),
            NetworkLogEntry(timeText: "09:12:55", purpose: "modelDownload", host: "huggingface.co", outcome: "allowed", bytesText: "865 MB")
        ]
    }
}

#endif
