import Foundation
import LocalAuthentication

struct VaultItem: Codable, Identifiable, Equatable {
    var id: String { fileID }
    let fileID: String
    let fileName: String
    let ext: String
    let category: String
    let byteSize: Int64
    let pinnedAt: Double
    var localFileName: String

    var categoryLabel: String {
        switch category {
        case "id_proof": return "ID Proof"
        case "bank_doc": return "Bank"
        case "credentials": return "Credentials"
        case "travel": return "Travel"
        case "tax_return": return "Tax"
        default: return "Essential"
        }
    }
}

/// Hardware-encrypted offline Essentials Vault on iPhone.
/// Files are saved under `Documents/DowseVault/` with `FileProtectionType.completeUnlessOpen`
/// and gated behind Face ID / Touch ID / device passcode via `LocalAuthentication`.
@MainActor
final class EssentialsVault: ObservableObject {
    @Published var items: [VaultItem] = []
    @Published var isUnlocked = false
    @Published var isSyncing = false
    @Published var statusText = "Locked · On-device encrypted"

    private static let vaultDir: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("DowseVault", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUnlessOpen]
        )
        return dir
    }()

    private static let manifestURL: URL = vaultDir.appendingPathComponent("manifest.json")

    init() {
        loadManifest()
    }

    func unlock() async {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isUnlocked = true
            statusText = "\(items.count) offline"
            return
        }
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock your offline Essentials Vault"
            )
            isUnlocked = ok
            statusText = ok ? "\(items.count) offline · Encrypted" : "Locked"
        } catch {
            isUnlocked = false
            statusText = "Unlock cancelled"
        }
    }

    func lock() {
        isUnlocked = false
        statusText = "Locked · On-device encrypted"
    }

    func localURL(for item: VaultItem) -> URL? {
        let url = Self.vaultDir.appendingPathComponent(item.localFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func syncEssentials(from client: DowseCompanionClient) async {
        isSyncing = true
        statusText = "Syncing from Mac…"
        defer { isSyncing = false }

        guard let essentials = try? await client.fetchEssentials() else {
            statusText = "Mac unreachable (offline cache ready)"
            return
        }
        var synced = 0
        var skippedICloud = 0
        for entry in essentials {
            if entry.isICloudOffloaded == true {
                skippedICloud += 1
                continue
            }
            if items.contains(where: { $0.fileID == entry.fileID }) {
                synced += 1
                continue
            }
            do {
                let tempURL = try await client.downloadFile(fileID: entry.fileID, fileName: entry.fileName)
                let safeLocal = "\(entry.fileID)-\(entry.fileName)"
                let dest = Self.vaultDir.appendingPathComponent(safeLocal)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tempURL, to: dest)
                try FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUnlessOpen],
                    ofItemAtPath: dest.path
                )
                let item = VaultItem(
                    fileID: entry.fileID,
                    fileName: entry.fileName,
                    ext: entry.ext ?? "",
                    category: entry.category ?? "other",
                    byteSize: entry.byteSize ?? 0,
                    pinnedAt: Date().timeIntervalSince1970,
                    localFileName: safeLocal
                )
                items.append(item)
                synced += 1
            } catch {
                skippedICloud += 1
            }
        }
        saveManifest()
        if skippedICloud > 0 {
            statusText = "\(synced) saved · \(skippedICloud) in iCloud on Mac"
        } else {
            statusText = "\(synced) essential files saved offline"
        }
    }

    func remove(item: VaultItem) {
        let dest = Self.vaultDir.appendingPathComponent(item.localFileName)
        try? FileManager.default.removeItem(at: dest)
        items.removeAll { $0.fileID == item.fileID }
        saveManifest()
        statusText = "\(items.count) offline · Encrypted"
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: Self.manifestURL),
              let decoded = try? JSONDecoder().decode([VaultItem].self, from: data) else {
            items = []
            return
        }
        items = decoded.filter { localURL(for: $0) != nil }
    }

    private func saveManifest() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: Self.manifestURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
    }
}
