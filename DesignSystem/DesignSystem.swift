import SwiftUI

/// Design tokens from Docs/DESIGN.md §2–§3. One accent moment per screen; everything else grey.
public enum DesignSystem {

    // MARK: - Colour tokens

    /// "ore" accent — fills in both modes, text in dark mode.
    public static let ore = Color(light: Color(red: 0.788, green: 0.604, blue: 0.180), dark: oreDark)
    private static let oreDark = Color(red: 0.898, green: 0.722, blue: 0.294)

    /// Light-mode accessible accent text (#9A5B0B, 4.5:1 on canvas).
    public static let oreLightText = Color(red: 0x9A / 255.0, green: 0x5B / 255.0, blue: 0x0B / 255.0)

    /// Accent for text: adapts per mode so body contrast stays above 4.5:1.
    public static let accentText = Color(light: oreLightText, dark: oreDark)

    /// Window background behind content: #0B0B0D dark, #F5F5F7 light.
    public static let canvas = Color(light: Color(red: 0xF5 / 255.0, green: 0xF5 / 255.0, blue: 0xF7 / 255.0),
                                     dark: Color(red: 0x0B / 255.0, green: 0x0B / 255.0, blue: 0x0D / 255.0))

    /// Selected list row: white 7% dark / black 6% light.
    public static let rowSelected = Color(light: Color.black.opacity(0.06), dark: Color.white.opacity(0.07))

    /// Hairline divider / panel border: black 8% light, white 8% dark.
    public static let hairline = Color(light: Color.black.opacity(0.08), dark: Color.white.opacity(0.08))

    /// Text on the ore fill (primary undoable-action button).
    public static let onOreFill = Color(red: 0x1A / 255.0, green: 0x14 / 255.0, blue: 0x08 / 255.0)

    /// Solid panel fallback for Reduce Transparency: dark ≈ rgb(24,24,27), light white.
    public static let panelSolid = Color(light: .white, dark: Color(red: 24 / 255.0, green: 24 / 255.0, blue: 27 / 255.0))

    // MARK: - Type tokens

    public static let bodyFont = Font.system(size: 13)
    public static let queryFont = Font.system(size: 20)
    public static let sectionLabelFont = Font.system(size: 11, weight: .semibold)
    public static let windowTitleFont = Font.system(size: 15, weight: .semibold)
    public static let firstRunTitleFont = Font.system(size: 24, weight: .bold)
    public static let answerFont = Font.system(size: 26, weight: .semibold)
    /// SF Mono — only file paths, sizes, numbers in tables and keycaps.
    public static let monoFont = Font.system(size: 12, design: .monospaced)
    public static let keycapFont = Font.system(size: 11, design: .monospaced)

    // MARK: - Motion tokens (§9)

    /// Command Bar appears: 120 ms fade + 0.98→1 scale.
    public static let appearDuration: Double = 0.12
    /// Command Bar disappears in 80 ms.
    public static let disappearDuration: Double = 0.08

    // MARK: - Controls

    /// Primary non-destructive button: white fill/black text in dark mode, inverse in light mode.
    public struct PrimaryButtonStyle: ButtonStyle {
        public init() {}
        public func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color(light: .black, dark: .white))
                .foregroundStyle(Color(light: .white, dark: .black))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }

    /// Primary button for an undoable Trash/move action: ore fill with dark text.
    public struct OreButtonStyle: ButtonStyle {
        public init() {}
        public func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(DesignSystem.ore)
                .foregroundStyle(DesignSystem.onOreFill)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }

    /// Plural-correct count strings: "1 file", "2 files". Use everywhere counts appear
    /// in copy so the UI never reads "1 files".
    public static func countString(_ count: Int, singular: String, plural: String? = nil) -> String {
        let noun = count == 1 ? singular : (plural ?? singular + "s")
        return "\(count) \(noun)"
    }

    /// Keycap for shortcuts: monospaced, bordered.
    public struct Keycap: View {
        let text: String
        public init(_ text: String) {
            self.text = text
        }
        public var body: some View {
            Text(text)
                .font(DesignSystem.keycapFont)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(DesignSystem.hairline, lineWidth: 1)
                )
        }
    }
}

extension Color {
    init(light: Color, dark: Color) {
        let lightNS = AppKit.NSColor(light)
        let darkNS = AppKit.NSColor(dark)
        self = Color(nsColor: AppKit.NSColor(name: nil, dynamicProvider: { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? darkNS
                : lightNS
        }))
    }
}
