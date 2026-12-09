import SwiftUI
import Engine
import Models
import Actions

@main
struct DowseApp: App {
    var body: some Scene {
        WindowGroup("Dowse") {
            VStack(spacing: 16) {
                Image(systemName: "brain")
                    .font(.system(size: 44))
                    .accessibilityHidden(true)
                Text("Dowse")
                    .font(.title)
                Text("Milestone 1 foundation build")
                    .foregroundStyle(.secondary)
            }
            .padding(40)
            .frame(minWidth: 420, minHeight: 240)
        }
    }
}
