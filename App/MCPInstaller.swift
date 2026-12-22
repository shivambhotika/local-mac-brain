import Foundation
import Engine

/// Safely installs Dowse's read-only `dowse-mcp` stdio server entry into
/// Claude Code (`~/.claude.json`) or Cursor (`~/.cursor/mcp.json`) without
/// overwriting any existing MCP servers configured by the user.
public enum MCPInstaller {
    public enum Client: String, CaseIterable, Identifiable {
        case claudeCode = "Claude Code"
        case cursor = "Cursor"

        public var id: String { rawValue }

        public var configURL: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .claudeCode:
                return home.appendingPathComponent(".claude.json")
            case .cursor:
                return home.appendingPathComponent(".cursor/mcp.json")
            }
        }
    }

    /// Resolves the shipped `dowse-mcp` binary sibling inside `Dowse.app/Contents/MacOS/`.
    public static func serverBinaryPath() -> String {
        if let execURL = Bundle.main.executableURL {
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent("dowse-mcp")
            if FileManager.default.fileExists(atPath: sibling.path) {
                return sibling.path
            }
        }
        return "/Applications/Dowse.app/Contents/MacOS/dowse-mcp"
    }

    public static func configSnippetJSON() -> String {
        let path = serverBinaryPath()
        return """
        {
          "mcpServers": {
            "dowse": {
              "command": "\(path)"
            }
          }
        }
        """
    }

    public static func install(for client: Client) throws -> URL {
        let url = client.configURL
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        var root: [String: Any] = [:]
        if let existing = fm.contents(atPath: url.path),
           let parsed = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] {
            root = parsed
        }
        var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
        servers["dowse"] = ["command": serverBinaryPath()]
        root["mcpServers"] = servers

        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: url, options: .atomic)
        return url
    }
}
