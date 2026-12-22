import SwiftUI
import QuickLook

private let oreGold = Color(red: 0xF5 / 255.0, green: 0xB8 / 255.0, blue: 0x4A / 255.0)

@main
struct DowseMobileApp: App {
    @StateObject private var client = DowseCompanionClient()

    var body: some Scene {
        WindowGroup {
            if client.isPaired {
                MainTabView(client: client)
                    .tint(oreGold)
            } else {
                PairingView(client: client)
                    .tint(oreGold)
            }
        }
    }
}

struct PairingView: View {
    @ObservedObject var client: DowseCompanionClient
    @State private var code = ""
    @State private var errorText: String?
    @State private var isPairing = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer()
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 48))
                    .foregroundStyle(oreGold)
                Text("Connect to your Mac")
                    .font(.title.bold())
                Text("Enter your Mac's Tailscale IP or Wi-Fi URL and the 6-digit pairing code shown in Dowse → Settings → Phone.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                VStack(spacing: 12) {
                    TextField("http://100.x.y.z:7842", text: $client.serverURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                    TextField("6-digit pairing code", text: $code)
                        .keyboardType(.numberPad)
                        .font(.system(.title3, design: .monospaced))
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal)

                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Button {
                    Task {
                        isPairing = true
                        errorText = nil
                        do {
                            try await client.pair(code: code)
                        } catch {
                            errorText = "Couldn't pair. Check Tailscale/Wi-Fi, URL, and 6-digit code."
                        }
                        isPairing = false
                    }
                } label: {
                    Text(isPairing ? "Connecting…" : "Pair Mac")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(oreGold)
                        .foregroundStyle(Color(red: 0x1A/255, green: 0x14/255, blue: 0x08/255))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal)
                .disabled(isPairing || code.count < 6)

                Spacer()
                Text("End-to-end local network · Zero cloud · 30-day revocable token")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 16)
            }
            .navigationTitle("Dowse")
        }
    }
}

struct MainTabView: View {
    @ObservedObject var client: DowseCompanionClient

    var body: some View {
        TabView {
            SearchTabView(client: client)
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            AskTabView(client: client)
                .tabItem { Label("Ask", systemImage: "sparkles") }
            SettingsTabView(client: client)
                .tabItem { Label("Connection", systemImage: "network") }
        }
    }
}

struct SearchTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @State private var query = ""
    @State private var results: [SearchHit] = []
    @State private var recents: [RecentFile] = []
    @State private var previewURL: URL?
    @State private var statusText = "Ready"

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Circle().fill(client.isConnected ? .green : .orange).frame(width: 8, height: 8)
                        Text(client.isConnected ? "Connected · \(client.macHostName)" : "Reconnecting…")
                            .font(.caption)
                        Spacer()
                        Text(statusText)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                if query.isEmpty {
                    Section("Recent on your Mac") {
                        ForEach(recents) { file in
                            Button {
                                openFile(id: file.fileID, name: file.fileName)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(file.fileName).font(.body.weight(.medium)).foregroundStyle(.primary)
                                    Text(file.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                } else {
                    Section("Matches") {
                        ForEach(results) { hit in
                            Button {
                                openFile(id: hit.fileID, name: hit.fileName)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(hit.fileName).font(.body.weight(.medium)).foregroundStyle(.primary)
                                        Spacer()
                                        if let p = hit.pageNumber {
                                            Text("p. \(p)").font(.caption.monospaced()).foregroundStyle(oreGold)
                                        }
                                    }
                                    if let snippet = hit.snippet {
                                        Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Text(hit.path).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search your Mac's files…")
            .onSubmit(of: .search) { runSearch() }
            .onChange(of: query) { _, newValue in
                if newValue.isEmpty { results = []; statusText = "Recent" }
            }
            .task {
                if let list = try? await client.recent() {
                    recents = list
                }
            }
            .quickLookPreview($previewURL)
            .navigationTitle("Dowse")
        }
    }

    private func runSearch() {
        Task {
            if let res = try? await client.search(query: query) {
                results = res.results
                statusText = "\(res.results.count) · \(Int(res.latencyMs)) ms"
            }
        }
    }

    private func openFile(id: String, name: String) {
        Task {
            if let local = try? await client.downloadFile(fileID: id, fileName: name) {
                previewURL = local
            }
        }
    }
}

struct AskTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @State private var question = ""
    @State private var response: AskAPIResponse?
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                HStack {
                    TextField("Ask across your Mac's files…", text: $question)
                        .padding(12)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .onSubmit(runAsk)
                    Button("Ask", action: runAsk)
                        .buttonStyle(.borderedProminent)
                        .disabled(question.isEmpty || isLoading)
                }
                .padding(.horizontal)

                if isLoading {
                    ProgressView("Checking your Mac…")
                        .padding(.top, 24)
                } else if let response {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if response.outcome == "answered", let sentences = response.sentences {
                                if let headline = sentences.first?.text {
                                    Text(headline).font(.title3.weight(.semibold))
                                }
                                ForEach(Array(sentences.dropFirst().enumerated()), id: \.offset) { _, s in
                                    Text("\(s.text) " + s.citations.map { "[\($0)]" }.joined())
                                        .font(.body)
                                }
                                if let sources = response.sources, !sources.isEmpty {
                                    Divider()
                                    Text("Sources").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    ForEach(sources) { src in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("[\(src.index)] \(src.fileName)").font(.subheadline.weight(.medium))
                                            Text(src.path).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                                        }
                                        .padding(10)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color(.secondarySystemBackground))
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                    }
                                }
                            } else {
                                Text("I couldn't find that in your Mac's files.")
                                    .font(.headline)
                                if let closest = response.closestFiles, !closest.isEmpty {
                                    Text("Closest: \(closest.joined(separator: ", "))")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding()
                    }
                }
                Spacer()
                Text("No source, no answer · Runs on your Mac")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 8)
            }
            .padding(.top, 8)
            .navigationTitle("Ask")
        }
    }

    private func runAsk() {
        isLoading = true
        Task {
            response = try? await client.ask(question: question)
            isLoading = false
        }
    }
}

struct SettingsTabView: View {
    @ObservedObject var client: DowseCompanionClient

    var body: some View {
        NavigationStack {
            Form {
                Section("Connected Mac") {
                    LabeledContent("Host", value: client.macHostName)
                    LabeledContent("URL", value: client.serverURL)
                    if let ms = client.lastLatencyMs {
                        LabeledContent("Last latency", value: "\(Int(ms)) ms")
                    }
                }
                Section("Privacy") {
                    Text("Connected directly over Tailscale or home Wi-Fi. No cloud server, no telemetry, read-only access.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Disconnect / Unpair", role: .destructive) {
                        client.disconnect()
                    }
                }
            }
            .navigationTitle("Connection")
        }
    }
}
