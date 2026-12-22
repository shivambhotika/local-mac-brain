import Foundation

/// Persists a bounded audit log of local MCP calls (tool name, timestamp, summary)
/// in SQLite `settings` so users can verify exactly what AI coding agents read.
public struct MCPAuditEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var timestamp: TimeInterval
    public var tool: String
    public var summary: String

    public init(id: String = UUID().uuidString, timestamp: TimeInterval = Date().timeIntervalSince1970, tool: String, summary: String) {
        self.id = id
        self.timestamp = timestamp
        self.tool = tool
        self.summary = summary
    }
}

public enum MCPAuditLog {
    private static let key = "mcpAuditLogJSON"
    private static let maxEntries = 100

    public static func record(database: BrainDatabase, tool: String, summary: String) {
        var entries = recent(database: database)
        entries.insert(MCPAuditEntry(tool: tool, summary: String(summary.prefix(160))), at: 0)
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        if let data = try? JSONEncoder().encode(entries),
           let json = String(data: data, encoding: .utf8) {
            try? database.setSetting(json, forKey: key)
        }
    }

    public static func recent(database: BrainDatabase) -> [MCPAuditEntry] {
        guard let json = try? database.setting(forKey: key),
              let data = json.data(using: .utf8),
              let entries = try? JSONDecoder().decode([MCPAuditEntry].self, from: data) else {
            return []
        }
        return entries
    }
}
