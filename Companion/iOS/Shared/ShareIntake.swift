import Foundation

struct ShareIntake: Codable, Sendable {
    struct Item: Sendable {
        let id: UUID
        let url: URL
        let details: ShareIntake
    }
    let title: String
    let fileExtension: String
    let symbol: String

    static let maximumSize = 24 * 1024 * 1024
    private static let group = "group.com.dowsemac.companion"

    static var inbox: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appending(path: "Share Intake", directoryHint: .isDirectory)
    }

    func stage(_ bytes: Data) throws {
        guard bytes.count <= Self.maximumSize else { throw CocoaError(.fileReadTooLarge) }
        guard let inbox = Self.inbox else { throw CocoaError(.fileWriteNoPermission) }
        let fileManager = FileManager.default
        let id = UUID().uuidString
        let staging = inbox.appending(path: "." + id, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try bytes.write(to: staging.appending(path: "payload"), options: .atomic)
            try JSONEncoder().encode(self).write(to: staging.appending(path: "metadata.json"), options: .atomic)
            try fileManager.moveItem(at: staging, to: inbox.appending(path: id))
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    static func stagedItems() -> [Item] {
        guard let inbox, let items = try? FileManager.default.contentsOfDirectory(
            at: inbox, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else { return [] }
        return items.compactMap { url in
            guard let id = UUID(uuidString: url.lastPathComponent),
                  let data = try? Data(contentsOf: url.appending(path: "metadata.json")),
                  let details = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
            return Item(id: id, url: url, details: details)
        }
    }
}
