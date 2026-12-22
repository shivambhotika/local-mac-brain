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
    @StateObject private var vault = EssentialsVault()

    var body: some View {
        TabView {
            SearchTabView(client: client)
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            VaultTabView(client: client, vault: vault)
                .tabItem { Label("Vault", systemImage: "lock.shield") }
            AskTabView(client: client)
                .tabItem { Label("Ask", systemImage: "sparkles") }
            SettingsTabView(client: client)
                .tabItem { Label("Connection", systemImage: "network") }
        }
    }
}

struct VaultTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @ObservedObject var vault: EssentialsVault
    @State private var previewURL: URL?

    var body: some View {
        NavigationStack {
            Group {
                if !vault.isUnlocked {
                    VStack(spacing: 16) {
                        Spacer()
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(oreGold)
                        Text("Essentials Vault")
                            .font(.title2.bold())
                        Text("Your ID proofs, bank docs, travel & recovery kits stored offline and encrypted on this iPhone.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button {
                            Task { await vault.unlock() }
                        } label: {
                            Label("Unlock with Face ID", systemImage: "faceid")
                                .font(.headline)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 12)
                                .background(oreGold)
                                .foregroundStyle(Color(red: 0x1A/255, green: 0x14/255, blue: 0x08/255))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        Spacer()
                    }
                } else {
                    List {
                        Section {
                            HStack {
                                Text(vault.statusText)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    Task { await vault.syncEssentials(from: client) }
                                } label: {
                                    Label(vault.isSyncing ? "Syncing…" : "Sync", systemImage: "arrow.clockwise")
                                        .font(.caption.weight(.semibold))
                                }
                                .disabled(vault.isSyncing)
                            }
                        }
                        Section("Offline Files (0 ms)") {
                            if vault.items.isEmpty {
                                Text("Tap Sync while connected to your Mac to save your local ID proofs, bank docs, and recovery kits offline.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(vault.items) { item in
                                    Button {
                                        previewURL = vault.localURL(for: item)
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(item.fileName).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                                HStack(spacing: 6) {
                                                    Text(item.categoryLabel)
                                                        .font(.caption2.weight(.semibold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(oreGold.opacity(0.18))
                                                        .foregroundStyle(oreGold)
                                                        .clipShape(Capsule())
                                                    Text(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))
                                                        .font(.caption2.monospaced())
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            Spacer()
                                            Image(systemName: "checkmark.shield.fill")
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    .swipeActions {
                                        Button(role: .destructive) {
                                            vault.remove(item: item)
                                        } label: { Label("Remove", systemImage: "trash") }
                                    }
                                }
                            }
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Lock") { vault.lock() }
                        }
                    }
                }
            }
            .quickLookPreview($previewURL)
            .navigationTitle("Vault")
        }
    }
}

struct SearchTabView: View {
    @ObservedObject var client: DowseCompanionClient
    @State private var query = ""
    @State private var kind = "all"
    @State private var results: [SearchHit] = []
    @State private var recents: [RecentFile] = []
    @State private var previewURL: URL?
    @State private var statusText = "Ready"
    @State private var alertMessage: String?
    @State private var searchTask: Task<Void, Never>?

    private let kinds: [(id: String, label: String)] = [
        ("all", "All"), ("pdf", "PDFs"), ("doc", "Docs"), ("img", "Images"), ("code", "Code")
    ]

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
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(kinds, id: \.id) { item in
                                let active = kind == item.id
                                Button {
                                    kind = item.id
                                    scheduleSearch()
                                } label: {
                                    Text(item.label)
                                        .font(.caption.weight(active ? .semibold : .medium))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(active ? oreGold.opacity(0.2) : Color(.tertiarySystemFill))
                                        .foregroundStyle(active ? oreGold : .secondary)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section("On-the-Go & Recent") {
                        ForEach(recents) { file in
                            Button {
                                openFile(id: file.fileID, name: file.fileName)
                            } label: {
                                fileRow(
                                    name: file.fileName,
                                    ext: file.ext,
                                    byteSize: file.byteSize,
                                    path: file.path,
                                    snippet: nil,
                                    pageNumber: nil
                                )
                            }
                        }
                    }
                } else {
                    Section("Matches") {
                        if results.isEmpty {
                            Text("No matches for “\(query)”.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(results) { hit in
                                Button {
                                    openFile(id: hit.fileID, name: hit.fileName)
                                } label: {
                                    fileRow(
                                        name: hit.fileName,
                                        ext: hit.ext ?? (hit.fileName as NSString).pathExtension,
                                        byteSize: hit.byteSize,
                                        path: hit.path,
                                        snippet: hit.snippet,
                                        pageNumber: hit.pageNumber,
                                        categoryLabel: hit.categoryLabel,
                                        isICloudOffloaded: hit.isICloudOffloaded ?? false
                                    )
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search your Mac's files…")
            .onChange(of: query) { _, _ in scheduleSearch() }
            .task { await loadRecent() }
            .quickLookPreview($previewURL)
            .alert("Dowse", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("OK", role: .cancel) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
            .navigationTitle("Dowse")
        }
    }

    private func fileRow(
        name: String,
        ext: String,
        byteSize: Int64?,
        path: String,
        snippet: String?,
        pageNumber: Int?,
        categoryLabel: String? = nil,
        isICloudOffloaded: Bool = false
    ) -> some View {
        let lower = ext.lowercased()
        let tint: Color = lower == "pdf" ? .red : (["png","jpg","jpeg","heic"].contains(lower) ? .indigo : (["swift","py","js","ts","cpp","kt"].contains(lower) ? .green : .blue))
        let badge = lower.isEmpty ? "FILE" : String(lower.prefix(4)).uppercased()
        let shortDir = (path as NSString).deletingLastPathComponent
            .replacingOccurrences(of: "/Users/", with: "~/")
        let sizeStr = byteSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return HStack(alignment: .top, spacing: 10) {
            Text(badge)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 38, height: 38)
                .background(tint.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                    Spacer()
                    if let p = pageNumber {
                        Text("p. \(p)").font(.caption.monospaced()).foregroundStyle(oreGold)
                    }
                }
                if categoryLabel != nil || isICloudOffloaded {
                    HStack(spacing: 6) {
                        if let categoryLabel {
                            Text(categoryLabel)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(oreGold.opacity(0.18))
                                .foregroundStyle(oreGold)
                                .clipShape(Capsule())
                        }
                        if isICloudOffloaded {
                            Label("iCloud", systemImage: "icloud.and.arrow.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let snippet, !snippet.isEmpty {
                    Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text([sizeStr, shortDir].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            results = []
            searchTask = Task { await loadRecent() }
            return
        }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            if let res = try? await client.search(query: q, kind: kind) {
                results = res.results
                statusText = "\(res.results.count) · \(Int(res.latencyMs)) ms"
            }
        }
    }

    private func loadRecent() async {
        if let list = try? await client.recent(kind: kind) {
            recents = list
            statusText = "\(list.count) recent"
        }
    }

    private func openFile(id: String, name: String) {
        let currentQuery = query
        if !currentQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            client.recordEvent(query: currentQuery, fileID: id, action: "preview")
        }
        statusText = "Fetching…"
        Task {
            do {
                let local = try await client.downloadFile(fileID: id, fileName: name, query: currentQuery)
                previewURL = local
                statusText = "Ready"
            } catch {
                alertMessage = error.localizedDescription
                statusText = "Ready"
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
