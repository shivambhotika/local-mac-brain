import SwiftUI
import UniformTypeIdentifiers
import UIKit

final class ShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let provider = (extensionContext?.inputItems as? [NSExtensionItem])?
            .flatMap { $0.attachments ?? [] }.first
        let page = ShareIntakePage(
            label: provider?.suggestedName ?? "Shared item",
            available: provider != nil,
            send: { [weak self] completion in self?.stage(provider, completion: completion) },
            cancel: { [weak self] in self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled)) },
            done: { [weak self] in self?.extensionContext?.completeRequest(returningItems: []) }
        )
        let host = UIHostingController(rootView: page)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
    }

    private func stage(_ provider: NSItemProvider?, completion: @escaping @Sendable (Bool) -> Void) {
        guard let provider else { completion(false); return }
        let fileType = [UTType.pdf, .image, .audio].first { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        let name = provider.suggestedName
        if let type = fileType {
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url,
                      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size <= ShareIntake.maximumSize,
                      let data = try? Data(contentsOf: url) else { completion(false); return }
                let ext = url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "data") : url.pathExtension
                let title = name ?? "Shared " + ext.uppercased()
                let metadata = ShareIntake(title: title, fileExtension: ext, symbol: type == .image ? "photo" : "doc")
                completion((try? metadata.stage(data)) != nil)
            }
        } else {
            let kind: UTType = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) ? .url : .plainText
            provider.loadItem(forTypeIdentifier: kind.identifier) { item, _ in
                let text = (item as? NSURL)?.absoluteString ?? (item as? String)
                guard let text, !text.isEmpty else { completion(false); return }
                let title = name ?? String(text.split(whereSeparator: \.isNewline).first?.prefix(65) ?? "Shared note")
                let metadata = ShareIntake(title: title, fileExtension: "txt", symbol: "link")
                completion((try? metadata.stage(Data(text.utf8))) != nil)
            }
        }
    }
}

private struct ShareIntakePage: View {
    let label: String
    let available: Bool
    let send: (@escaping @Sendable (Bool) -> Void) -> Void
    let cancel: () -> Void
    let done: () -> Void

    @State private var sending = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label(label, systemImage: "doc").font(.headline)
                    Text("Save a local copy in the Dowse Inbox queue.")
                        .foregroundStyle(.secondary)
                    if failed || !available {
                        Label("This item couldn’t be queued. Check that the Dowse app group is available and the item is under 24 MB.",
                              systemImage: "exclamationmark.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if sending { ProgressView("Adding to queue…") }
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Send to Dowse Inbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel).disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        failed = false
                        sending = true
                        send { success in
                            Task { @MainActor in
                                sending = false
                                if success { done() } else { failed = true }
                            }
                        }
                    }.disabled(sending || !available)
                }
            }
        }
        .tint(Color(red: 0.49, green: 0.33, blue: 0.11))
    }
}
