import SwiftUI
import AppKit
import AppUI
import DesignSystem

// Renders every screen in light and dark mode to Docs/design/rendered/ so layout can be
// reviewed against the source-of-truth images without needing screen recording permission.

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

@MainActor func render<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name, name: String) {
    let hosting = NSHostingView(rootView: view)
    hosting.frame = NSRect(origin: .zero, size: size)
    hosting.appearance = NSAppearance(named: appearance)

    let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.appearance = NSAppearance(named: appearance)
    window.contentView = hosting
    window.orderBack(nil)
    hosting.layoutSubtreeIfNeeded()

    // Pump the run loop so SwiftUI finishes layout and rendering.
    for _ in 0..<6 {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
        print("failed to make bitmap for \(name)")
        return
    }
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        print("failed to encode \(name)")
        return
    }
    let out = URL(fileURLWithPath: "Docs/design/rendered/\(name).png")
    try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? png.write(to: out)
    print("rendered \(name)")
}

// MARK: - Sample data

@MainActor
func renderAll() {
    let rows = [
        CommandBarRow(id: "1", title: "receipt-march-2026.pdf", snippet: "Invoice total $480 due…", location: "~/Downloads", kindIcon: "doc", kindTint: .red, matchRanges: []),
        CommandBarRow(id: "2", title: "receipts-2025.zip", snippet: nil, location: "~/Downloads", kindIcon: "doc.zipper", kindTint: .gray, matchRanges: []),
        CommandBarRow(id: "3", title: "receipt-april.pdf", snippet: "Payment of $1,204…", location: "~/Documents/Finance", kindIcon: "doc", kindTint: .red, matchRanges: [])
    ]
    let groups: [(label: String, rows: [CommandBarRow])] = [
        (label: "Best match", rows: [rows[0]]),
        (label: "Files", rows: [rows[1], rows[2]])
    ]

    for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (NSAppearance.Name.aqua, "light")] {
        render(
            CommandBarView(
                query: .constant("receipt"),
                selection: .constant(0),
                mode: .search,
                tokens: [FilterToken(label: "Kind: PDF")],
                groups: groups,
                statusText: "48,210 files · 0.09 s · offline",
                toast: nil,
                onSubmit: {}, onReveal: {}, onActions: {}
            ).padding(20).background(Color.gray),
            size: NSSize(width: 800, height: 420),
            appearance: appearance,
            name: "command-bar-\(suffix)"
        )

        render(
            ActionPanelView(items: ActionPanelItem.standard, filter: "", onSelect: { _ in })
                .padding(8).background(Color.gray),
            size: NSSize(width: 320, height: 300),
            appearance: appearance,
            name: "action-panel-\(suffix)"
        )

        render(
            MainWindowView(
                selection: .constant(.cleanup),
                inboxCount: 3,
                reclaimableText: "1.46 GB",
                watchedFolders: [WatchedFolder(name: "Documents"), WatchedFolder(name: "Backup SSD", isUnplugged: true)],
                searchableCount: 48210
            ) { _ in
                AnyView(CleanupView(
                    tiles: .constant([
                        CleanupTile(id: "duplicates", title: "Duplicates", detail: "1.1 GB"),
                        CleanupTile(id: "installers", title: "Old installers", detail: "310 MB"),
                        CleanupTile(id: "screenshots", title: "Old screenshots", detail: "55 MB")
                    ]),
                    selectedTileID: .constant("duplicates"),
                    rows: .constant([
                        CleanupRowItem(id: "a", name: "scan-receipt.pdf", keptCopy: "Documents copy", copies: 3, sizeText: "4.2 MB", isSelected: true),
                        CleanupRowItem(id: "b", name: "invoice-march.pdf", keptCopy: "Downloads copy", copies: 2, sizeText: "1.1 MB", isSelected: true),
                        CleanupRowItem(id: "c", name: "photo-backup.jpg", keptCopy: "Pictures copy", copies: 2, sizeText: "8.4 MB", isSelected: false)
                    ]),
                    undoStripText: "Yesterday: moved 23 receipts to Finance. Undo",
                    selectionSummary: "13 of 14 selected · keeps one copy of each · goes to Trash, undoable for 30 days",
                    actionLabel: "Move 1.46 GB to Trash",
                    onAction: {}
                ))
            },
            size: NSSize(width: 1000, height: 620),
            appearance: appearance,
            name: "main-window-\(suffix)"
        )

        render(
            UndoSheetView(
                batchName: "Move 20 receipts to Finance",
                summaryLine: "20 files go straight back. 3 changed since, so choose for each.",
                rows: [
                    UndoRow(id: "1", fileName: "receipt-march.pdf", summary: "", status: .ready),
                    UndoRow(id: "2", fileName: "invoice-october.pdf", summary: "", status: .nameTaken),
                    UndoRow(id: "3", fileName: "tax-summary.pdf", summary: "", status: .editedSince),
                    UndoRow(id: "4", fileName: "backup-drive-file.pdf", summary: "", status: .unavailable(reason: "Volume unplugged"))
                ],
                choices: .constant([:]),
                onCancel: {}, onUndo: {}
            ),
            size: NSSize(width: 560, height: 460),
            appearance: appearance,
            name: "undo-sheet-\(suffix)"
        )

        render(
            FirstRunView(
                step: .constant(2),
                folders: .constant([
                    FirstRunFolder(name: "Downloads", path: "~/Downloads", fileCountText: "2,140 files", estimateText: "2 min"),
                    FirstRunFolder(name: "Desktop", path: "~/Desktop", fileCountText: "480 files", estimateText: "30 s"),
                    FirstRunFolder(name: "Documents", path: "~/Documents", fileCountText: "12,880 files", estimateText: "9 min")
                ]),
                semanticSearchEnabled: .constant(true),
                hotkeyDisplay: "⌥Space",
                hotkeyConflict: nil,
                onAddFolder: {}, onStart: {}, onChangeHotkey: {}, onFinish: {}
            ),
            size: NSSize(width: 520, height: 480),
            appearance: appearance,
            name: "first-run-\(suffix)"
        )

        render(
            SettingsNetworkView(
                networkEnabled: .constant(false),
                entries: [
                    NetworkLogEntry(timeText: "10:41:03", purpose: "updateCheck", host: "github.com", outcome: "deniedKillSwitch", bytesText: "—"),
                    NetworkLogEntry(timeText: "09:12:55", purpose: "modelDownload", host: "huggingface.co", outcome: "allowed", bytesText: "865 MB")
                ]
            ),
            size: NSSize(width: 640, height: 420),
            appearance: appearance,
            name: "settings-network-\(suffix)"
        )
    }
    print("done")
}

DispatchQueue.main.async {
    renderAll()
    exit(0)
}
app.run()
