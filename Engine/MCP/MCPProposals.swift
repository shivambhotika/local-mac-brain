import Foundation

/// Pending write proposals submitted by AI coding agents via `dowse-mcp`.
/// Agents can NEVER move or trash files directly — they only create proposals
/// that the user explicitly approves or dismisses inside Dowse.
public struct MCPProposal: Codable, Identifiable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case move
        case trash
    }

    public var id: String
    public var timestamp: TimeInterval
    public var action: Action
    public var sourcePath: String
    public var destinationPath: String?
    public var reason: String

    public init(
        id: String = UUID().uuidString,
        timestamp: TimeInterval = Date().timeIntervalSince1970,
        action: Action,
        sourcePath: String,
        destinationPath: String? = nil,
        reason: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.action = action
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.reason = reason
    }
}

public enum MCPProposalStore {
    private static let key = "mcpProposalsJSON"
    private static let maxEntries = 50

    public static func all(database: BrainDatabase) -> [MCPProposal] {
        guard let json = try? database.setting(forKey: key),
              let data = json.data(using: .utf8),
              let list = try? JSONDecoder().decode([MCPProposal].self, from: data) else {
            return []
        }
        return list
    }

    public static func add(database: BrainDatabase, proposal: MCPProposal) {
        var list = all(database: database)
        list.insert(proposal, at: 0)
        if list.count > maxEntries {
            list = Array(list.prefix(maxEntries))
        }
        save(database: database, list: list)
    }

    public static func remove(database: BrainDatabase, id: String) {
        let updated = all(database: database).filter { $0.id != id }
        save(database: database, list: updated)
    }

    private static func save(database: BrainDatabase, list: [MCPProposal]) {
        if let data = try? JSONEncoder().encode(list),
           let json = String(data: data, encoding: .utf8) {
            try? database.setSetting(json, forKey: key)
        }
    }
}
