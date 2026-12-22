import SwiftUI
import PhotosUI
import UIKit
import VisionKit

struct IndexedFile: Decodable, Identifiable, Hashable {
    let id, title, kind, folder, modified: String
    let page, total: Int
    let locator, label, snippet, keywords, asset: String
    var symbol: String {
        switch kind {
        case "PDFs": "doc.richtext"
        case "Screenshots": "photo"
        case "Docs": "doc.text"
        default: "waveform"
        }
    }
    var access: URL? {
        Bundle.main.url(forResource: asset, withExtension: nil, subdirectory: "Fixtures")
    }
    func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let corpus = [title, folder, snippet, keywords].joined(separator: " ")
        return words.allSatisfy { corpus.localizedStandardContains(String($0)) }
    }
}

enum CompanionTab: String, CaseIterable {
    case search = "Search", ask = "Ask", inbox = "Inbox", settings = "Settings"
    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .ask: "text.bubble"
        case .inbox: "tray"
        case .settings: "gearshape"
        }
    }
}

struct Intake: Codable, Identifiable {
    let id: UUID
    let name, symbol, filename: String
    let date: Date
}

@MainActor
@Observable
final class CompanionModel {
    var demo = UserDefaults.standard.bool(forKey: "companion.demo")
    var offline = false
    var tab: CompanionTab = .search
    var preview: IndexedFile?
    var query = ""
    var question = ""
    var submitted = ""
    var answer: IndexedFile?
    var asking = false
    var queue: [Intake] = []
    var notice: String?
    private var askTask: Task<Void, Never>?
    let files: [IndexedFile]
    private let queueURL = URL.documentsDirectory.appending(path: "Dowse Inbox")

    init() {
        if let url = Bundle.main.url(forResource: "library", withExtension: "json", subdirectory: "Fixtures"),
           let data = try? Data(contentsOf: url),
           let files = try? JSONDecoder().decode([IndexedFile].self, from: data) {
            self.files = files
        } else {
            files = []
        }
        if let bytes = try? Data(contentsOf: queueURL.appending(path: "queue.json")),
           let saved = try? JSONDecoder().decode([Intake].self, from: bytes) { queue = saved }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--show"), let screen = args.dropFirst(index + 1).first {
            demo = screen != "pairing"
            tab = CompanionTab.allCases.first { $0.rawValue.lowercased() == screen } ?? .search
            if screen == "ask" {
                submitted = "When is my lease renewal deadline?"
                answer = files.first
            } else if screen == "viewer" {
                preview = files.first
            }
        }
        #endif
    }

    func enterDemo() {
        demo = true
        offline = false
        tab = .search
        UserDefaults.standard.set(true, forKey: "companion.demo")
        feedback()
    }

    func leaveDemo() {
        askTask?.cancel()
        asking = false
        submitted = ""
        answer = nil
        demo = false
        UserDefaults.standard.set(false, forKey: "companion.demo")
    }

    func open(_ file: IndexedFile) {
        feedback()
        preview = file
    }

    func ask(_ text: String) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        askTask?.cancel()
        submitted = request
        question = ""
        answer = nil
        asking = true
        askTask = Task {
            do { try await Task.sleep(for: .milliseconds(330)) } catch { return }
            let lower = request.lowercased()
            let intents: [String: [[String]]] = [
                "lease": [["lease", "apartment"], ["renewal", "deadline", "notice"]],
                "warranty": [["monitor", "display"], ["warranty", "expires"]],
                "invoice": [["invoice", "bill"], ["due", "amount", "payment"]],
                "screenshot": [["order", "screenshot"], ["delivery", "arrive"]],
                "meeting": [["revised proof", "check-in"], ["when", "due", "friday"]],
                "field": [["site visit", "field notes"], ["where", "entrance", "location"]]
            ]
            answer = files.first { file in
                guard let groups = intents[file.id] else { return false }
                return groups.allSatisfy { group in group.contains { lower.contains($0) } }
            }
            asking = false
        }
    }

    var closest: [IndexedFile] {
        let words = submitted.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { $0.count > 3 }.map(String.init)
        return Array(files.sorted { a, b in
            words.filter(a.matches).count > words.filter(b.matches).count
        }.prefix(3))
    }

    @discardableResult
    func queueData(_ data: Data, name: String, symbol: String, extension ext: String, id: UUID = UUID()) -> Bool {
        if queue.contains(where: { $0.id == id }) { return true }
        let safeExtension = String(ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(12))
        let filename = id.uuidString + "." + (safeExtension.isEmpty ? "data" : safeExtension)
        let file = queueURL.appending(path: filename)
        do {
            try FileManager.default.createDirectory(at: queueURL, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            let entry = Intake(id: id, name: name, symbol: symbol, filename: filename, date: .now)
            let entries = [entry] + queue
            do {
                try JSONEncoder().encode(entries).write(to: queueURL.appending(path: "queue.json"), options: .atomic)
            } catch {
                try? FileManager.default.removeItem(at: file)
                throw error
            }
            queue = entries
            feedback()
            return true
        } catch {
            notice = "The item couldn’t be saved on this device."
            return false
        }
    }

    func importShareIntake() {
        for item in ShareIntake.stagedItems() {
            guard let data = try? Data(contentsOf: item.url.appending(path: "payload")),
                  queueData(data, name: item.details.title, symbol: item.details.symbol,
                            extension: item.details.fileExtension, id: item.id) else { continue }
            try? FileManager.default.removeItem(at: item.url)
        }
    }

    func copy(_ text: String) {
        UIPasteboard.general.string = text
        feedback()
    }

    func feedback() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

enum Ore {
    static let fill = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.90, green: 0.72, blue: 0.29, alpha: 1)
        : UIColor(red: 0.79, green: 0.60, blue: 0.18, alpha: 1) })
    static let ink = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.92, green: 0.76, blue: 0.39, alpha: 1)
        : UIColor(red: 0.45, green: 0.30, blue: 0.04, alpha: 1) })
    static let canvas = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let quiet = Color(uiColor: .tertiarySystemFill)
}

@main
struct DowseCompanionApp: App {
    @State private var model = CompanionModel()
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--standard-type") {
                CompanionRoot(model: model).tint(Ore.ink).dynamicTypeSize(.large)
            } else {
                CompanionRoot(model: model).tint(Ore.ink)
            }
            #else
            CompanionRoot(model: model).tint(Ore.ink)
            #endif
        }
    }
}

struct CompanionRoot: View {
    @Bindable var model: CompanionModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        Group {
            if model.demo {
                TabView(selection: $model.tab) {
                    Tab("Search", systemImage: "magnifyingglass", value: CompanionTab.search) {
                        NavigationStack { SearchScreen(model: model) }
                    }
                    Tab("Ask", systemImage: "text.bubble", value: CompanionTab.ask) {
                        NavigationStack { AskScreen(model: model) }
                    }
                    Tab("Inbox", systemImage: "tray", value: CompanionTab.inbox) {
                        NavigationStack { IntakeScreen(model: model) }
                    }
                    Tab("Settings", systemImage: "gearshape", value: CompanionTab.settings) {
                        NavigationStack { ConnectionSettings(model: model) }
                    }
                }
            } else {
                PairingScreen(model: model)
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { model.importShareIntake() }
        }
        .fullScreenCover(item: $model.preview) { file in
            FileViewer(file: file, model: model).dynamicTypeSize(typeSize)
        }
        .alert("Dowse", isPresented: Binding(
            get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }
        )) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
    }
}

struct ConnectionIndicator: View {
    let offline: Bool
    var body: some View {
        HStack(spacing: 7) {
            if offline {
                Image(systemName: "wifi.slash").accessibilityHidden(true)
            } else {
                Circle().frame(width: 6, height: 6).accessibilityHidden(true)
            }
            Text(offline ? "Offline · check Wi-Fi or Tailscale" : "Sample library · MacBook Pro")
        }
            .font(.caption.weight(.semibold))
            .foregroundStyle(offline ? Ore.ink : Color.secondary)
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(offline ? Ore.fill.opacity(0.14) : Ore.quiet, in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("connectionStatus")
    }
}

struct PairingScreen: View {
    var model: CompanionModel
    @State private var sheet: String?
    @State private var code = ""
    @State private var address = ""
    @State private var error: String?
    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                HStack(spacing: 9) {
                    Image("DowseMark").resizable().scaledToFit().frame(width: 32, height: 32)
                        .accessibilityHidden(true)
                    Text("Dowse").font(.headline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                pairingMark.padding(.top, 38)
                VStack(spacing: 10) {
                    Text("Connect to your Mac").font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Open Dowse on your Mac and choose Settings → Phone. Keep both devices on the same Wi-Fi or Tailscale network.")
                        .foregroundStyle(.secondary).font(.body)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                }
                VStack(spacing: 12) {
                    Button {
                        sheet = "Scan QR Code"
                    } label: {
                        Label("Scan QR Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Ore.ink).controlSize(.large)
                    Button {
                        error = nil
                        sheet = "Enter 6-digit code"
                    } label: {
                        Text("Enter 6-digit code").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    Button("Explore sample library") { model.enterDemo() }.padding(.vertical, 7)
                }
                Divider()
                Label {
                    Text("Local HTTPS. No cloud account. Paired sessions expire after 30 days.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lock.shield")
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24).padding(.vertical, 24)
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .background(Ore.canvas.ignoresSafeArea())
        .sheet(isPresented: Binding(get: { sheet != nil }, set: { if !$0 { sheet = nil } })) {
            NavigationStack {
                Group {
                if sheet == "Scan QR Code" {
                    if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                        QRScanner { _ in
                            sheet = nil
                            model.notice = "Pairing was not completed. This build can open the sample library."
                        }
                    } else {
                        ContentUnavailableView("Camera unavailable", systemImage: "qrcode.viewfinder",
                                               description: Text("On a device with camera access, use this screen to scan a Mac’s code."))
                    }
                } else {
                    Form {
                        Section("Mac pairing details") {
                            TextField("6-digit code", text: $code)
                                .keyboardType(.numberPad).textContentType(.oneTimeCode)
                                .onChange(of: code) { _, value in code = String(value.filter(\.isASCII).filter(\.isNumber).prefix(6)) }
                            TextField("Local address", text: $address)
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        Button("Connect") {
                            guard let url = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
                                  url.scheme?.lowercased() == "https", url.host != nil else {
                                error = "Enter the HTTPS address shown on your Mac."
                                return
                            }
                            error = "A pairing service is unavailable in this build. You can explore the sample library."
                        }.disabled(code.count != 6 || address.isEmpty)
                        if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
                    }
                }
                }
                .navigationTitle(sheet ?? "Pairing")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil } } }
            }
        }
    }

    private var pairingMark: some View {
        HStack(spacing: 15) {
            Image(systemName: "laptopcomputer").font(.system(size: 63, weight: .thin))
            VStack(spacing: 5) {
                Image(systemName: "lock.fill").font(.caption)
                HStack(spacing: 5) {
                    ForEach(0..<5) { _ in Circle().fill(Ore.fill.opacity(0.62)).frame(width: 4, height: 4) }
                }
            }
            .foregroundStyle(Ore.ink)
            Image(systemName: "iphone").font(.system(size: 52, weight: .thin))
        }
        .padding(.horizontal, 25).frame(height: 124)
        .background(Ore.surface, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.primary.opacity(0.065)))
        .accessibilityHidden(true)
    }
}

struct SearchScreen: View {
    @Bindable var model: CompanionModel
    @State private var filter = "All"
    @FocusState private var focus: Bool
    let filters = ["All", "PDFs", "Screenshots", "Docs", "Audio/Video"]
    var matches: [IndexedFile] {
        model.files.filter { (filter == "All" || filter == $0.kind) && $0.matches(model.query) }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ConnectionIndicator(offline: model.offline)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search files or text", text: $model.query)
                        .focused($focus).submitLabel(.search).autocorrectionDisabled()
                        .onSubmit { focus = false }
                        .accessibilityIdentifier("fileSearch")
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: {
                            Image(systemName: "xmark.circle.fill").frame(minWidth: 36, minHeight: 44)
                        }.accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 13).frame(minHeight: 50)
                .background(Ore.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(focus ? Ore.fill : .primary.opacity(0.08)))
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(filters, id: \.self) { option in
                            Button { filter = option } label: {
                                Text(option).font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 13).frame(minHeight: 34)
                                    .background(filter == option ? Ore.fill.opacity(0.19) : Ore.surface, in: Capsule())
                                    .foregroundStyle(filter == option ? Ore.ink : Color.primary)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(filter == option ? .isSelected : [])
                        }
                    }
                }.scrollIndicators(.hidden)
                if model.query.isEmpty && filter == "All" {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Try a search").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                suggestion("Lease renewal", query: "lease")
                                suggestion("Invoices", query: "invoice")
                            }.fixedSize(horizontal: true, vertical: false)
                        }.scrollIndicators(.hidden)
                    }
                }
                HStack {
                    Text(model.query.isEmpty ? "Recent files" : "Results").font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(matches.count, format: .number).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if matches.isEmpty {
                    ContentUnavailableView("No matching files", systemImage: "doc.text.magnifyingglass",
                                           description: Text("Try fewer words or change the file type."))
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { file in
                            Button { focus = false; model.open(file) } label: {
                                FileRow(file: file, query: model.query)
                            }.buttonStyle(.plain)
                            if file.id != matches.last?.id { Divider().padding(.leading, 57) }
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(Ore.surface, in: RoundedRectangle(cornerRadius: 15))
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Ore.canvas)
        .navigationTitle("Search")
    }

    private func suggestion(_ label: String, query: String) -> some View {
        Button {
            filter = "All"
            model.query = query
        } label: {
            Label(label, systemImage: "arrow.up.left").font(.subheadline)
                .frame(minHeight: 44)
        }.buttonStyle(.bordered)
    }
}

struct FileRow: View {
    let file: IndexedFile
    var query = ""
    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: file.symbol)
                .font(.body.weight(.medium)).foregroundStyle(Ore.ink)
                .frame(width: 35, height: 41)
                .background(Ore.quiet, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    highlighted(file.title).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    LocationChip(text: file.locator)
                }
                highlighted(file.snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text("~/" + file.folder).font(.caption2.monospaced())
                        Text("· " + file.modified).font(.caption2)
                    }
                    Text("~/" + file.folder).font(.caption2.monospaced())
                }.foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 12)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
    private func highlighted(_ value: String) -> Text {
        var styled = AttributedString(value)
        for word in query.split(whereSeparator: \.isWhitespace) {
            if let range = styled.range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive]) {
                styled[range].foregroundColor = Ore.ink
                styled[range].backgroundColor = Ore.fill.opacity(0.17)
            }
        }
        return Text(styled)
    }
}

struct LocationChip: View {
    let text: String
    var body: some View {
        Text(text).font(.caption2.monospaced().weight(.medium))
            .foregroundStyle(Ore.ink)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(Ore.fill.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
    }
}

struct AskScreen: View {
    @Bindable var model: CompanionModel
    @FocusState private var editing: Bool
    let suggestions = ["When is my lease renewal deadline?", "Find the warranty on my monitor", "What is due on the Studio North invoice?"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                ConnectionIndicator(offline: model.offline)
                if model.submitted.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        Image(systemName: "text.bubble").font(.title2).foregroundStyle(Ore.ink)
                        Text("Ask your files").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text("Get a short answer linked to the exact page, line, or moment that supports it.")
                            .foregroundStyle(.secondary)
                    }.padding(.vertical, 12)
                    ForEach(suggestions, id: \.self) { question in
                        Button { model.ask(question) } label: {
                            HStack {
                                Text(question).multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "arrow.up.left").imageScale(.small).accessibilityHidden(true)
                            }.padding(13).frame(minHeight: 47)
                                .background(Ore.surface, in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain)
                    }
                } else {
                    Text(model.submitted)
                        .font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if model.asking {
                        HStack(spacing: 10) { ProgressView(); Text("Checking the sample library…") }
                            .foregroundStyle(.secondary)
                    } else if let file = model.answer {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("From the sample library", systemImage: "text.quote")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text("\(file.snippet) ")
                            + Text("[[1]](dowse-source://citation)")
                        }
                        .font(.title3)
                        .environment(\.openURL, OpenURLAction { _ in model.open(file); return .handled })
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Ore.surface, in: RoundedRectangle(cornerRadius: 14))
                        Text("Sources").font(.headline)
                        source(file)
                    } else {
                        Label("Not found in the sample library", systemImage: "doc.text.magnifyingglass")
                            .font(.headline)
                        Text("There isn’t enough evidence for an answer. These files are the closest matches.")
                            .foregroundStyle(.secondary)
                        ForEach(model.closest) { source($0) }
                    }
                }
            }.padding(20).frame(maxWidth: 650).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(alignment: .bottom, spacing: 9) {
                TextField(model.submitted.isEmpty ? "Ask a question" : "Ask a follow-up", text: $model.question, axis: .vertical)
                    .lineLimit(1...4).focused($editing)
                    .padding(.leading, 13).padding(.vertical, 12)
                    .accessibilityIdentifier("askQuestion")
                Button {
                    editing = false
                    model.ask(model.question)
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 29))
                        .frame(width: 44, height: 44)
                }.accessibilityLabel("Send question")
                    .disabled(model.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .background(Ore.surface, in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.primary.opacity(0.08)))
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(Ore.canvas)
        }
        .background(Ore.canvas)
        .navigationTitle("Ask")
    }
    private func source(_ file: IndexedFile) -> some View {
        Button { model.open(file) } label: {
            FileRow(file: file).padding(.horizontal, 12)
                .background(Ore.surface, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }
}
