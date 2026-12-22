import SwiftUI
import VisionKit
import PDFKit
import AVKit
import PhotosUI
import UniformTypeIdentifiers

struct IntakeScreen: View {
    var model: CompanionModel
    @State private var photo: PhotosPickerItem?
    @State private var capture: Capture?
    @State private var importing = false
    enum Capture: String, Identifiable {
        case scan, note, voice
        var id: String { rawValue }
    }

    var body: some View {
        List {
            Section {
                Label("Items are saved on this device until a Mac is paired.", systemImage: "tray")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("Add to Inbox") {
                Button {
                    if VNDocumentCameraViewController.isSupported { capture = .scan }
                    else { model.notice = "Document scanning requires a supported camera. You can choose a PDF from Files." }
                } label: { Label("Scan Document / Receipt", systemImage: "document.viewfinder") }
                PhotosPicker(selection: $photo, matching: .images) { Label("Send Photo", systemImage: "photo") }
                Button { capture = .note } label: { Label("Paste Link / Note", systemImage: "link") }
                Button { capture = .voice } label: { Label("Voice Memo", systemImage: "waveform") }
                Button { importing = true } label: { Label("Choose from Files", systemImage: "folder") }
            }
            Section {
                if model.queue.isEmpty {
                    Label("Nothing waiting to send", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.queue) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: entry.symbol).foregroundStyle(Ore.ink)
                            .frame(width: 24, height: 25)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.name).lineLimit(2)
                            Text("Queued until connected").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(entry.date, style: .date).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Sync queue")
            }
        }
        .navigationTitle("Inbox")
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                defer { photo = nil }
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "img"
                    model.queueData(data, name: "Photo", symbol: "photo", extension: ext)
                } else { model.notice = "This photo couldn’t be loaded." }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image, .audio, .plainText]) { result in
            do {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                model.queueData(try Data(contentsOf: url), name: url.lastPathComponent,
                                symbol: "doc", extension: url.pathExtension)
            } catch { model.notice = "This file couldn’t be read." }
        }
        .sheet(item: $capture) { item in
            switch item {
            case .scan:
                DocumentCapture { result in
                    capture = nil
                    switch result {
                    case .success(let data):
                        if let data { model.queueData(data, name: "Scanned document", symbol: "doc.richtext", extension: "pdf") }
                    case .failure:
                        model.notice = "The camera couldn’t finish the scan."
                    }
                }.ignoresSafeArea()
            case .note:
                NoteSheet(model: model)
            case .voice:
                VoiceSheet(model: model)
            }
        }
    }
}

private struct NoteSheet: View {
    var model: CompanionModel
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("Content") {
                    TextField("Paste a link or write a note", text: $note, axis: .vertical)
                        .lineLimit(4...10)
                }
            }
            .navigationTitle("Link or note").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add to Queue") {
                        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        let title = String(text.split(separator: "\n").first?.prefix(65) ?? "Note")
                        model.queueData(Data(text.utf8), name: title, symbol: "link", extension: "txt")
                        dismiss()
                    }.disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct VoiceSheet: View {
    var model: CompanionModel
    @Environment(\.dismiss) private var dismiss
    @State private var recorder: AVAudioRecorder?
    @State private var file: URL?
    @State private var error: String?
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: recorder == nil ? "waveform" : "waveform.circle.fill")
                    .font(.system(size: 54)).foregroundStyle(recorder == nil ? Ore.ink : .red)
                Text(recorder == nil ? "Record a memo" : "Recording…").font(.title2.bold())
                if let error { Text(error).foregroundStyle(.secondary) }
                Text("Your recording is saved locally in the Inbox queue.").foregroundStyle(.secondary)
                Button(recorder == nil ? "Start recording" : "Stop and queue") {
                    if let recorder {
                        recorder.stop()
                        if let file, let bytes = try? Data(contentsOf: file) {
                            model.queueData(bytes, name: "Voice memo", symbol: "waveform", extension: "m4a")
                        } else { model.notice = "The recording couldn’t be saved." }
                        dismiss()
                    } else {
                        Task { await start() }
                    }
                }.buttonStyle(.borderedProminent).controlSize(.large)
            }.padding(24).multilineTextAlignment(.center)
                .navigationTitle("Voice Memo").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onDisappear {
            recorder?.stop()
            if let file { try? FileManager.default.removeItem(at: file) }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
    private func start() async {
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Enable microphone access in Settings to record a memo."
            return
        }
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
        file = url
        do {
            try AVAudioSession.sharedInstance().setCategory(.record)
            try AVAudioSession.sharedInstance().setActive(true)
            let newRecorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1
            ])
            if newRecorder.record() { recorder = newRecorder }
            else { error = "Recording couldn’t start." }
        } catch { self.error = "Recording isn’t available on this device." }
    }
}

struct ConnectionSettings: View {
    @Bindable var model: CompanionModel
    @AppStorage("keepSamplePreviews") private var cache = false
    @State private var confirming = false
    var body: some View {
        List {
            Section("Connection") {
                HStack(spacing: 12) {
                    Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(Ore.ink).frame(width: 38)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("MacBook Pro").font(.headline)
                        Text(model.offline ? "Offline preview" : "Sample library").font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 5)
                LabeledContent("Connection type", value: "Demo")
                LabeledContent("Certificate fingerprint", value: "Unavailable")
                Toggle("Preview offline state", isOn: $model.offline)
            }
            Section {
                Label("No network requests", systemImage: "lock.shield")
                Text("This sample library is included with the app. A paired Mac’s Network off setting will appear here when connected.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Privacy & Trust") }
            Section {
                Toggle("Keep recent previews offline", isOn: $cache)
            } header: { Text("Storage") } footer: {
                Text("Preference preview. Sample files are already on this device.")
            }
            Section {
                Button("Leave sample library", role: .destructive) { confirming = true }
            }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Leave the sample library?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { model.leaveDemo() }
        } message: { Text("Your queued items stay on this device.") }
    }
}

struct FileViewer: View {
    let file: IndexedFile
    var model: CompanionModel
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var didCopy = false
    @State private var exporting = false
    @State private var payload: PreviewCopy?
    @State private var confirmOnMac = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let url = file.access {
                    switch file.kind {
                    case "PDFs":
                        NativePDF(url: url, page: file.page).background(Ore.canvas)
                    case "Screenshots":
                        if let picture = UIImage(contentsOfFile: url.path) {
                            Image(uiImage: picture).resizable().scaledToFit().padding(14).frame(maxHeight: .infinity)
                                .accessibilityLabel(file.snippet)
                        }
                    case "Docs":
                        ScrollView {
                            if let content = try? String(contentsOf: url, encoding: .utf8) {
                                Text(content).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(22).textSelection(.enabled)
                            }
                        }
                    default:
                        if let player {
                            VideoPlayer(player: player)
                                .frame(height: 154).clipShape(RoundedRectangle(cornerRadius: 12))
                                .padding(18).frame(maxHeight: .infinity)
                        }
                    }
                } else {
                    ContentUnavailableView("Preview unavailable", systemImage: "doc.badge.ellipsis")
                        .frame(maxHeight: .infinity)
                }
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Label("Matched text", systemImage: "text.quote")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        LocationChip(text: file.locator)
                    }
                    Text(file.snippet).font(.subheadline).textSelection(.enabled)
                    if didCopy { Label("Copied", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Ore.surface)
                .overlay(alignment: .top) { Divider() }
            }
            .background(Ore.canvas).navigationTitle(file.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Copy Snippet", systemImage: "doc.on.doc") { copy(file.snippet) }
                        Button("Copy Extracted Text", systemImage: "text.alignleft") {
                            if let url = file.access, let doc = PDFDocument(url: url) { copy(doc.string ?? file.snippet) }
                            else if file.kind == "Docs", let url = file.access,
                                    let content = try? String(contentsOf: url, encoding: .utf8) { copy(content) }
                            else { copy(file.snippet) }
                        }
                        if let url = file.access {
                            Button("Save Copy to Files", systemImage: "folder") {
                                if let data = try? Data(contentsOf: url) {
                                    payload = PreviewCopy(data: data)
                                    exporting = true
                                } else { model.notice = "The file copy is unavailable." }
                            }
                            ShareLink(item: url)
                        }
                        Button("Move or Trash", systemImage: "desktopcomputer") { confirmOnMac = true }
                    } label: { Label("File actions", systemImage: "ellipsis.circle") }
                }
            }
            .fileExporter(isPresented: $exporting, document: payload,
                          contentType: UTType(filenameExtension: file.title.split(separator: ".").last.map(String.init) ?? "") ?? .data,
                          defaultFilename: file.title) { result in
                if case .failure = result { model.notice = "Couldn’t save a copy." }
            }
            .alert("Confirm on your Mac", isPresented: $confirmOnMac) {
                Button("OK", role: .cancel) {}
            } message: { Text("To move or Trash a file, open Dowse on your Mac.") }
            .task {
                if file.kind == "Audio/Video", let url = file.access {
                    let media = AVPlayer(url: url)
                    player = media
                    await media.seek(to: CMTime(seconds: 3, preferredTimescale: 600))
                }
            }
            .onDisappear { player?.pause() }
        }
    }
    private func copy(_ text: String) {
        model.copy(text)
        didCopy = true
    }
}

private struct PreviewCopy: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct NativePDF: UIViewRepresentable {
    let url: URL
    let page: Int
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = .secondarySystemGroupedBackground
        view.autoScales = true
        view.displayDirection = .vertical
        view.displayMode = .singlePage
        view.usePageViewController(true)
        view.document = PDFDocument(url: url)
        if let target = view.document?.page(at: max(0, page - 1)) { view.go(to: target) }
        return view
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}

struct QRScanner: UIViewControllerRepresentable {
    let onRead: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onRead: onRead) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }
    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ uiViewController: DataScannerViewController, coordinator: Coordinator) {
        uiViewController.stopScanning()
    }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onRead: (String) -> Void
        init(onRead: @escaping (String) -> Void) { self.onRead = onRead }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            if case .barcode(let barcode) = addedItems.first, let payload = barcode.payloadStringValue {
                dataScanner.stopScanning()
                onRead(payload)
            }
        }
    }
}

private struct DocumentCapture: UIViewControllerRepresentable {
    let onFinish: (Result<Data?, Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }
    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: (Result<Data?, Error>) -> Void
        init(onFinish: @escaping (Result<Data?, Error>) -> Void) { self.onFinish = onFinish }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onFinish(.success(nil)) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            onFinish(.failure(error))
        }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let document = PDFDocument()
            for index in 0..<scan.pageCount {
                if let page = PDFPage(image: scan.imageOfPage(at: index)) { document.insert(page, at: document.pageCount) }
            }
            onFinish(.success(document.dataRepresentation()))
        }
    }
}
