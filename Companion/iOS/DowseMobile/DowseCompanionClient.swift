import Foundation

struct SearchHit: Codable, Identifiable {
    var id: String { chunkID }
    let fileID: String
    let chunkID: String
    let fileName: String
    let path: String
    let ext: String?
    let byteSize: Int64?
    let modifiedAt: Double?
    let snippet: String?
    let pageNumber: Int?
    let lineStart: Int?
    let mediaTimestampMs: Int?
}

struct RecentFile: Codable, Identifiable {
    var id: String { fileID }
    let fileID: String
    let fileName: String
    let path: String
    let ext: String
    let byteSize: Int64
    let modifiedAt: Double
}

struct SearchResponse: Codable {
    let query: String
    let latencyMs: Double
    let results: [SearchHit]
}

struct RecentResponse: Codable {
    let files: [RecentFile]
}

struct AskSentence: Codable {
    let text: String
    let citations: [Int]
}

struct AskSource: Codable, Identifiable {
    var id: Int { index }
    let index: Int
    let fileName: String
    let path: String
    let pageNumber: Int?
    let lineStart: Int?
}

struct AskAPIResponse: Codable {
    let outcome: String
    let latencyMs: Double?
    let sentences: [AskSentence]?
    let sources: [AskSource]?
    let closestFiles: [String]?
}

struct PairResponse: Codable {
    let token: String
    let deviceName: String
    let expiresAt: Double
    let host: String
}

/// Client for Dowse's local companion server (`dowse-server`) over Tailscale or Wi-Fi.
@MainActor
final class DowseCompanionClient: ObservableObject {
    @Published var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: "dowse.serverURL") }
    }
    @Published var token: String? {
        didSet { UserDefaults.standard.set(token, forKey: "dowse.token") }
    }
    @Published var macHostName: String {
        didSet { UserDefaults.standard.set(macHostName, forKey: "dowse.macHost") }
    }
    @Published var isConnected = false
    @Published var lastLatencyMs: Double?

    var isPaired: Bool { !(token ?? "").isEmpty }

    init() {
        self.serverURL = UserDefaults.standard.string(forKey: "dowse.serverURL") ?? "http://192.168.1.4:7842"
        self.token = UserDefaults.standard.string(forKey: "dowse.token")
        self.macHostName = UserDefaults.standard.string(forKey: "dowse.macHost") ?? "Mac"
    }

    private func normalizedBaseURL() -> String {
        serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func pair(code: String) async throws {
        guard let url = URL(string: "\(normalizedBaseURL())/api/pair") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code.trimmingCharacters(in: .whitespaces),
            "deviceName": "Dowse iOS"
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.userAuthenticationRequired)
        }
        let paired = try JSONDecoder().decode(PairResponse.self, from: data)
        self.token = paired.token
        self.macHostName = paired.host
        self.isConnected = true
    }

    func disconnect() {
        self.token = nil
        self.isConnected = false
    }

    func search(query: String, kind: String = "all") async throws -> SearchResponse {
        var comps = URLComponents(string: "\(normalizedBaseURL())/api/search")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "kind", value: kind),
            URLQueryItem(name: "limit", value: "30")
        ]
        var request = URLRequest(url: comps.url!)
        request.setValue("Bearer \(token ?? "")", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        self.lastLatencyMs = decoded.latencyMs
        self.isConnected = true
        return decoded
    }

    func recent(kind: String = "all") async throws -> [RecentFile] {
        var comps = URLComponents(string: "\(normalizedBaseURL())/api/recent")!
        comps.queryItems = [URLQueryItem(name: "kind", value: kind), URLQueryItem(name: "limit", value: "30")]
        var request = URLRequest(url: comps.url!)
        request.setValue("Bearer \(token ?? "")", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(RecentResponse.self, from: data)
        self.isConnected = true
        return decoded.files
    }

    func ask(question: String) async throws -> AskAPIResponse {
        guard let url = URL(string: "\(normalizedBaseURL())/api/ask") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token ?? "")", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["question": question])
        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(AskAPIResponse.self, from: data)
        self.lastLatencyMs = decoded.latencyMs
        self.isConnected = true
        return decoded
    }

    func fileDownloadURL(fileID: String) -> URL? {
        var comps = URLComponents(string: "\(normalizedBaseURL())/api/file")
        comps?.queryItems = [
            URLQueryItem(name: "id", value: fileID),
            URLQueryItem(name: "token", value: token ?? "")
        ]
        return comps?.url
    }

    func downloadFile(fileID: String, fileName: String) async throws -> URL {
        guard let url = fileDownloadURL(fileID: fileID) else { throw URLError(.badURL) }
        let (tempURL, _) = try await URLSession.shared.download(from: url)
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: tempURL, to: target)
        return target
    }
}
