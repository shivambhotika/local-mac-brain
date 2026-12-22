import SwiftUI
import DesignSystem

/// One entry in the Settings → Network live log (PRODUCT_DECISIONS §6).
public struct NetworkLogEntry: Identifiable, Equatable {
    public let id = UUID()
    public let timeText: String
    public let purpose: String
    public let host: String
    public let outcome: String
    public let bytesText: String

    public var wasAllowed: Bool {
        outcome == "allowed"
    }

    public init(timeText: String, purpose: String, host: String, outcome: String, bytesText: String) {
        self.timeText = timeText
        self.purpose = purpose
        self.host = host
        self.outcome = outcome
        self.bytesText = bytesText
    }
}

/// Settings → Network: the persisted off switch plus a live log of every allowed or
/// denied request, with time, purpose, host and bytes. Empty on a fresh install.
public struct SettingsNetworkView: View {
    @Binding var networkEnabled: Bool
    let entries: [NetworkLogEntry]

    public init(networkEnabled: Binding<Bool>, entries: [NetworkLogEntry]) {
        _networkEnabled = networkEnabled
        self.entries = entries
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Network")
                        .font(DesignSystem.windowTitleFont)
                    Text("Review requests allowed or blocked by Dowse.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Network off", isOn: Binding(
                    get: { !networkEnabled },
                    set: { networkEnabled = !$0 }
                ))
                .accessibilityLabel(Text("Network off switch"))
            }
            .padding(.horizontal, 20)
            .frame(height: 52)

            if entries.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    Text("No requests yet.")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                Spacer()
            } else {
                HStack(spacing: 10) {
                    Text("Time").frame(width: 70, alignment: .leading)
                    Text("Purpose").frame(width: 110, alignment: .leading)
                    Text("Host")
                    Spacer()
                    Text("Outcome").frame(width: 75, alignment: .leading)
                    Text("Bytes").frame(width: 70, alignment: .trailing)
                }
                .font(DesignSystem.sectionLabelFont)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 20)
                .padding(.vertical, 6)

                List(entries) { entry in
                    HStack(spacing: 10) {
                        Text(entry.timeText)
                            .font(DesignSystem.monoFont)
                            .frame(width: 70, alignment: .leading)
                        Text(entry.purpose)
                            .frame(width: 110, alignment: .leading)
                        Text(entry.host)
                            .font(DesignSystem.monoFont)
                        Spacer()
                        Label(entry.wasAllowed ? "Allowed" : "Denied",
                              systemImage: entry.wasAllowed ? "checkmark.circle" : "xmark.circle")
                            .foregroundStyle(entry.wasAllowed ? .green : .red)
                            .frame(width: 75, alignment: .leading)
                        Text(entry.bytesText)
                            .font(DesignSystem.monoFont)
                            .frame(width: 70, alignment: .trailing)
                    }
                    .font(.system(size: 12))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("\(entry.outcome) \(entry.purpose) request to \(entry.host) at \(entry.timeText), \(entry.bytesText)"))
                }
                .listStyle(.inset)
            }
        }
        .background(DesignSystem.canvas)
    }
}
