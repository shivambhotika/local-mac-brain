import SwiftUI
import DesignSystem

/// First run folder candidate with its estimate (§7 step 2).
public struct FirstRunFolder: Identifiable, Equatable {
    public let id = UUID()
    public let name: String
    public let path: String
    public let fileCountText: String
    public let estimateText: String
    public var isIncluded: Bool

    public init(name: String, path: String, fileCountText: String, estimateText: String, isIncluded: Bool = true) {
        self.name = name
        self.path = path
        self.fileCountText = fileCountText
        self.estimateText = estimateText
        self.isIncluded = isIncluded
    }
}

/// One attached sheet for folder selection, local intelligence, and shortcut setup.
public struct FirstRunView: View {
    @Binding var step: Int
    @Binding var folders: [FirstRunFolder]
    @Binding var semanticSearchEnabled: Bool
    let hotkeyDisplay: String
    let hotkeyConflict: String?
    let onAddFolder: () -> Void
    let onStart: () -> Void
    let onChangeHotkey: () -> Void
    let onFinish: () -> Void
    var askRuntime: String
    var semanticAvailable: Bool
    var setupError: String?

    public init(
        step: Binding<Int>,
        folders: Binding<[FirstRunFolder]>,
        semanticSearchEnabled: Binding<Bool>,
        hotkeyDisplay: String,
        hotkeyConflict: String?,
        onAddFolder: @escaping () -> Void,
        onStart: @escaping () -> Void,
        onChangeHotkey: @escaping () -> Void,
        onFinish: @escaping () -> Void,
        askRuntime: String = "Local cited extraction",
        semanticAvailable: Bool = true,
        setupError: String? = nil
    ) {
        _step = step
        _folders = folders
        _semanticSearchEnabled = semanticSearchEnabled
        self.hotkeyDisplay = hotkeyDisplay
        self.hotkeyConflict = hotkeyConflict
        self.onAddFolder = onAddFolder
        self.onStart = onStart
        self.onChangeHotkey = onChangeHotkey
        self.onFinish = onFinish
        self.askRuntime = askRuntime
        self.semanticAvailable = semanticAvailable
        self.setupError = setupError
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Set up Dowse", systemImage: "scope")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("Step \(step) of 3")
                    .font(DesignSystem.sectionLabelFont).foregroundStyle(.secondary)
            }
            .padding(.bottom, 26)

            Group {
                switch step {
                case 1: foldersStep
                case 2: intelligenceStep
                default: shortcutStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let setupError {
                Label(setupError, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .padding(.bottom, 10)
            }

            Divider().padding(.bottom, 15)
            HStack {
                if step > 1 { Button("Back") { step -= 1 } }
                Spacer()
                Button(step == 3 ? (folders.contains(where: \.isIncluded) ? "Start Indexing" : "Open Dowse") : "Continue") {
                    switch step {
                    case 1: step = 2
                    case 2: onStart()
                    default: onFinish()
                    }
                }
                .buttonStyle(DesignSystem.PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 520, height: 450)
        .background(DesignSystem.canvas)
    }

    private var foldersStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Choose folders to search", detail: "Files stay where they are. You can change these folders in Settings.")
            ScrollView {
                VStack(spacing: 7) {
                    ForEach($folders) { $folder in
                        Toggle(isOn: $folder.isIncluded) {
                            HStack(spacing: 10) {
                                Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name).font(.callout.weight(.medium))
                                    Text(folder.path).font(DesignSystem.monoFont).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(folder.fileCountText).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(10)
                        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            Button(action: onAddFolder) { Label("Add Folder…", systemImage: "plus") }
            Spacer(minLength: 0)
        }
    }

    private var intelligenceStep: some View {
        VStack(alignment: .leading, spacing: 17) {
            heading("Intelligence & privacy", detail: "Nothing leaves your Mac while you search, ask, or organize.")
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "quote.bubble").foregroundStyle(DesignSystem.accentText)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cited answers").font(.callout.weight(.semibold))
                    Text(askRuntime).foregroundStyle(.secondary)
                }
                Spacer()
                Label("On device", systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            Divider()
            Toggle(isOn: $semanticSearchEnabled) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Rank matches by meaning").font(.callout.weight(.semibold))
                    Text(semanticAvailable ? "Apple’s built-in NaturalLanguage model. No download needed." : "The system embedding is unavailable on this Mac. Keyword search still works.")
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!semanticAvailable)
            Label("Network access starts off. Check the request log in Settings → Network.", systemImage: "lock")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var shortcutStep: some View {
        VStack(alignment: .leading, spacing: 17) {
            heading("Open Dowse from anywhere", detail: "Use the shortcut to search, ask a question, or preview a file chore.")
            Text(hotkeyDisplay)
                .font(.system(size: 24, weight: .medium, design: .monospaced))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DesignSystem.hairline))
                .accessibilityLabel("Shortcut \(hotkeyDisplay)")
            if let hotkeyConflict {
                Label(hotkeyConflict, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Button("Use the other shortcut", action: onChangeHotkey)
            Label("Search is available during indexing. Recent files are processed first.", systemImage: "clock")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func heading(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(DesignSystem.firstRunTitleFont).accessibilityAddTraits(.isHeader)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
