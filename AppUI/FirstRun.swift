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

/// First run flow: three steps in one centred window. Voice is short and literal (§8).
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

    public init(
        step: Binding<Int>,
        folders: Binding<[FirstRunFolder]>,
        semanticSearchEnabled: Binding<Bool>,
        hotkeyDisplay: String,
        hotkeyConflict: String?,
        onAddFolder: @escaping () -> Void,
        onStart: @escaping () -> Void,
        onChangeHotkey: @escaping () -> Void,
        onFinish: @escaping () -> Void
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
    }

    public var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 1: welcomeStep
                case 2: foldersStep
                default: shortcutStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 520, height: 480)
        .background(DesignSystem.canvas)
    }

    // MARK: - Step 1: welcome + privacy promise, one screen, one button

    private var welcomeStep: some View {
        VStack(spacing: 16) {
            Spacer()
            Text("Dowse")
                .font(.system(size: 40, weight: .bold))
                .tracking(-1.4) // wordmark: system font bold, letter-spacing -1.4 at 40pt
            Text("Finds anything on your Mac and tidies it up.\nEvery change is previewed and undoable.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text("Nothing leaves your Mac.")
                .font(.system(size: 13, weight: .medium))
            Spacer()
            Button {
                step = 2
            } label: {
                Text("Continue")
            }
            .buttonStyle(DesignSystem.PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .padding(.bottom, 28)
        }
        .padding(.horizontal, 40)
    }

    // MARK: - Step 2: folders checklist with counts and time estimates

    private var foldersStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Choose what to search")
                .font(DesignSystem.firstRunTitleFont)
                .padding(.bottom, 4)
            Text("You can search while indexing runs.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)

            ForEach($folders) { $folder in
                HStack {
                    Toggle("", isOn: $folder.isIncluded)
                        .toggleStyle(.checkbox)
                        .accessibilityLabel(Text("Include \(folder.name)"))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(folder.name)
                            .font(DesignSystem.bodyFont)
                        Text(folder.path)
                            .font(DesignSystem.monoFont)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Text("\(folder.fileCountText) · \(folder.estimateText)")
                        .font(DesignSystem.monoFont)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 5)
            }

            Button(action: onAddFolder) {
                Label("Add a folder or drive…", systemImage: "plus")
                    .font(DesignSystem.bodyFont)
            }
            .buttonStyle(.plain)
            .foregroundStyle(DesignSystem.accentText)
            .padding(.vertical, 8)

            Toggle(isOn: $semanticSearchEnabled) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Search by meaning, not just words")
                        .font(DesignSystem.bodyFont)
                    Text("Downloads 865 MB once. Runs on this Mac.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)

            Spacer()
            HStack {
                Spacer()
                Button(action: onStart) {
                    Text("Start")
                }
                .buttonStyle(DesignSystem.PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 20)
        }
        .padding(.horizontal, 32)
        .padding(.top, 24)
    }

    // MARK: - Step 3: shortcut, conflict detection, try it now

    private var shortcutStep: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("Open Dowse anywhere")
                .font(DesignSystem.firstRunTitleFont)
            Text(hotkeyDisplay)
                .font(.system(size: 22, design: .monospaced))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(DesignSystem.hairline, lineWidth: 1)
                )
                .accessibilityLabel(Text("Shortcut \(hotkeyDisplay)"))
            if let hotkeyConflict {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text("\(hotkeyDisplay) is already used by \(hotkeyConflict).")
                        .font(.system(size: 12))
                    Button("Change it", action: onChangeHotkey)
                        .font(.system(size: 12))
                }
                .accessibilityElement(children: .combine)
            }
            Text("Try it now: press \(hotkeyDisplay).")
                .foregroundStyle(.secondary)
                .font(.system(size: 13))
            Spacer()
            Button(action: onFinish) {
                Text("Done")
            }
            .buttonStyle(DesignSystem.PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .padding(.bottom, 28)
        }
        .padding(.horizontal, 40)
    }
}
