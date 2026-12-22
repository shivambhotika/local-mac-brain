import Foundation
import Network
import CryptoKit
import GRDB
import Engine

/// Dowse Companion Server (`dowse-server`).
/// Serves the responsive Phone Web App and JSON REST API for the native iOS &
/// Android companion apps over **home Wi-Fi** or **Tailscale**.
struct PairedSession: Codable {
    var token: String
    var deviceName: String
    var createdAt: TimeInterval
    var expiresAt: TimeInterval
}

final class CompanionServer: @unchecked Sendable {
    private let database: BrainDatabase
    private let searchEngine: SearchEngine
    private let hybrid: HybridSearch
    private let askEngine: AskEngine
    private let port: UInt16
    private let pairingCode: String
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.dowsemac.dowse.server", attributes: .concurrent)

    private static let sessionsURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Dowse", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sessions.json")
    }()
    private let sessionsLock = NSLock()

    init(database: BrainDatabase, port: UInt16, pairingCode: String) {
        self.database = database
        self.searchEngine = SearchEngine(database: database)
        self.hybrid = HybridSearch(database: database, embeddings: AppleNaturalLanguageEmbeddingProvider())
        self.askEngine = AskEngine(answerer: NativeAnswerGenerator())
        self.port = port
        self.pairingCode = pairingCode
    }

    func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort = NWEndpoint.Port(rawValue: port)!
        let listener = try NWListener(using: params, on: nwPort)
        self.listener = listener

        listener.stateUpdateHandler = { [port] state in
            switch state {
            case .ready:
                let tailscaleIP = Self.detectTailscaleIP()
                let info: [String: Any] = [
                    "status": "ready",
                    "port": port,
                    "tailscaleIP": tailscaleIP ?? "",
                    "url": tailscaleIP.map { "http://\($0):\(port)" } ?? "http://127.0.0.1:\(port)"
                ]
                if let data = try? JSONSerialization.data(withJSONObject: info),
                   let line = String(data: data, encoding: .utf8) {
                    print(line)
                    fflush(stdout)
                }
            case .failed(let error):
                fputs("dowse-server failed: \(error)\n", stderr)
                exit(1)
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }
        listener.start(queue: queue)
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data, !data.isEmpty else {
                connection.cancel()
                return
            }
            Task {
                await self.processHTTP(data: data, connection: connection)
            }
        }
    }

    private func processHTTP(data: Data, connection: NWConnection) async {
        guard let raw = String(data: data, encoding: .utf8) else {
            send(connection, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad request".utf8))
            return
        }
        let headerBodySplit = raw.components(separatedBy: "\r\n\r\n")
        let headerLines = (headerBodySplit.first ?? "").components(separatedBy: "\r\n")
        guard let requestLine = headerLines.first else {
            connection.cancel()
            return
        }
        let parts = requestLine.components(separatedBy: " ")
        guard parts.count >= 2 else {
            connection.cancel()
            return
        }
        let method = parts[0]
        let target = parts[1]
        let bodyString = headerBodySplit.count > 1 ? headerBodySplit.dropFirst().joined(separator: "\r\n\r\n") : ""

        var headers: [String: String] = [:]
        for line in headerLines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let urlComps = URLComponents(string: "http://localhost" + target)
        let path = urlComps?.path ?? target
        let queryItems = urlComps?.queryItems ?? []

        if method == "OPTIONS" {
            send(connection, status: "204 No Content", contentType: "text/plain", body: Data())
            return
        }

        if method == "GET" && path == "/" {
            send(connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(Self.phoneWebAppHTML.utf8))
            return
        }
        if method == "GET" && path == "/api/health" {
            let fileCount = (try? await database.queue.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM files WHERE is_deleted = 0") ?? 0
            }) ?? 0
            sendJSON(connection, object: [
                "ok": true,
                "service": "dowse-server",
                "version": "1.1.0",
                "host": Host.current().localizedName ?? "Mac",
                "files": fileCount,
                "tailscaleIP": Self.detectTailscaleIP() ?? NSNull()
            ])
            return
        }

        // Localhost Quick Capture endpoint for the Browser Extension (no cloud).
        if method == "POST" && path == "/api/capture" {
            let isLocalhost: Bool = {
                if case .hostPort(let host, _) = connection.endpoint {
                    let s = "\(host)"
                    return s.contains("127.0.0.1") || s.contains("::1") || s.contains("localhost")
                }
                return false
            }()
            let token = headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "")
            guard isLocalhost || (token.map { isTokenValid($0) } ?? false) else {
                sendJSON(connection, status: "401 Unauthorized", object: ["error": "Localhost or pairing required"])
                return
            }
            guard let jsonData = bodyString.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "Invalid JSON"])
                return
            }
            let rawTitle = ((obj["title"] as? String) ?? "Web Clip").trimmingCharacters(in: .whitespacesAndNewlines)
            let urlStr = (obj["url"] as? String) ?? ""
            let noteText = (obj["text"] as? String) ?? ""
            let safeStem = rawTitle
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .prefix(60)
            let stamp = Int(Date().timeIntervalSince1970)
            let fileName = "\(safeStem.isEmpty ? "Clip" : String(safeStem))-\(stamp).md"
            let inboxDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents/Dowse Inbox", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
                let fileURL = inboxDir.appendingPathComponent(fileName)
                let markdown = """
                # \(rawTitle)

                \(urlStr.isEmpty ? "" : "Source: \(urlStr)\n")Captured: \(ISO8601DateFormatter().string(from: Date()))

                \(noteText)
                """
                try Data(markdown.utf8).write(to: fileURL, options: .atomic)
                let idStore = FileIdentityStore(database: database)
                let record = try idStore.registerFile(at: fileURL)
                let now = Date().timeIntervalSince1970
                try database.write { db in
                    try db.execute(sql: """
                        INSERT INTO chunks (id, file_id, chunk_index, text_content, token_count, created_at)
                        VALUES (?, ?, 0, ?, ?, ?)
                        """, arguments: [UUID().uuidString, record.id, markdown, max(1, markdown.split(separator: " ").count), now])
                }
                sendJSON(connection, object: ["ok": true, "fileName": fileName, "path": fileURL.path])
            } catch {
                sendJSON(connection, status: "500 Internal Server Error", object: ["error": error.localizedDescription])
            }
            return
        }

        if method == "POST" && path == "/api/pair" {
            guard let jsonData = bodyString.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let code = obj["code"] as? String,
                  code.trimmingCharacters(in: .whitespaces) == pairingCode else {
                sendJSON(connection, status: "401 Unauthorized", object: ["error": "Invalid pairing code"])
                return
            }
            let deviceName = (obj["deviceName"] as? String) ?? "Mobile Device"
            let token = Self.generateToken()
            let now = Date().timeIntervalSince1970
            let session = PairedSession(token: token, deviceName: deviceName, createdAt: now, expiresAt: now + 30 * 86_400)
            saveSession(session)
            sendJSON(connection, object: [
                "token": token,
                "deviceName": deviceName,
                "expiresAt": session.expiresAt,
                "host": Host.current().localizedName ?? "Mac"
            ])
            return
        }

        let bearer = headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "")
            ?? queryItems.first(where: { $0.name == "token" })?.value
        guard let bearer, isTokenValid(bearer) else {
            sendJSON(connection, status: "401 Unauthorized", object: ["error": "Pairing required"])
            return
        }

        switch (method, path) {
        case ("GET", "/api/search"):
            let q = (queryItems.first(where: { $0.name == "q" })?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let kindFilter = (queryItems.first(where: { $0.name == "kind" })?.value ?? "all").lowercased()
            let limit = min(max(Int(queryItems.first(where: { $0.name == "limit" })?.value ?? "25") ?? 25, 1), 60)
            let start = Date()

            struct UnifiedHit: Sendable {
                let fileID: String
                let chunkID: String
                let fileName: String
                let path: String
                let ext: String
                let byteSize: Int64
                let modifiedAt: Double
                let snippet: String
                let pageNumber: Int?
                let lineStart: Int?
                let mediaTimestampMs: Int?
                let matchKind: String
            }

            // 1. Exact filename/path search FIRST (instant, zero false positives).
            var seenFileIDs = Set<String>()
            var combined: [UnifiedHit] = []

            let nameHits = (try? searchEngine.search(query: q, limit: limit * 2)) ?? []
            if !nameHits.isEmpty {
                let ids = nameHits.map(\.id)
                let metaMap: [String: (Int64, Double)] = (try? await database.queue.read { db in
                    var map: [String: (Int64, Double)] = [:]
                    for id in ids {
                        if let row = try Row.fetchOne(db, sql: "SELECT byte_size, modified_at FROM files WHERE id = ?", arguments: [id]) {
                            map[id] = ((row["byte_size"] as Int64?) ?? 0, (row["modified_at"] as Double?) ?? 0)
                        }
                    }
                    return map
                }) ?? [:]

                for hit in nameHits where seenFileIDs.insert(hit.id).inserted {
                    let ext = ((hit.fileName as NSString).pathExtension).lowercased()
                    guard Self.matchesKind(ext: ext, fileName: hit.fileName, filter: kindFilter) else { continue }
                    let meta = metaMap[hit.id] ?? (hit.byteSize, 0)
                    combined.append(UnifiedHit(
                        fileID: hit.id,
                        chunkID: hit.id,
                        fileName: hit.fileName,
                        path: hit.path,
                        ext: ext,
                        byteSize: meta.0,
                        modifiedAt: meta.1,
                        snippet: "",
                        pageNumber: nil,
                        lineStart: nil,
                        mediaTimestampMs: nil,
                        matchKind: "name"
                    ))
                }
            }

            // 2. Lexical chunk content search ONLY (no unfiltered vector junk when term is missing!).
            let contentHits = (try? await hybrid.search(query: q, limit: limit * 2, includeVectorLeg: false).results) ?? []
            if !contentHits.isEmpty {
                let ids = contentHits.map(\.fileID).filter { !seenFileIDs.contains($0) }
                let metaMap: [String: (Int64, Double)] = (try? await database.queue.read { db in
                    var map: [String: (Int64, Double)] = [:]
                    for id in ids {
                        if let row = try Row.fetchOne(db, sql: "SELECT byte_size, modified_at FROM files WHERE id = ?", arguments: [id]) {
                            map[id] = ((row["byte_size"] as Int64?) ?? 0, (row["modified_at"] as Double?) ?? 0)
                        }
                    }
                    return map
                }) ?? [:]

                for hit in contentHits where seenFileIDs.insert(hit.fileID).inserted {
                    let ext = ((hit.fileName as NSString).pathExtension).lowercased()
                    guard Self.matchesKind(ext: ext, fileName: hit.fileName, filter: kindFilter) else { continue }
                    let meta = metaMap[hit.fileID] ?? (0, 0)
                    let cleanSnippet = hit.snippet.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    combined.append(UnifiedHit(
                        fileID: hit.fileID,
                        chunkID: hit.chunkID,
                        fileName: hit.fileName,
                        path: hit.path,
                        ext: ext,
                        byteSize: meta.0,
                        modifiedAt: meta.1,
                        snippet: cleanSnippet.count >= 12 ? String(cleanSnippet.prefix(180)) : "",
                        pageNumber: hit.pageNumber,
                        lineStart: hit.lineStart,
                        mediaTimestampMs: hit.mediaTimestampMs,
                        matchKind: "content"
                    ))
                }
            }

            let latencyMs = Date().timeIntervalSince(start) * 1000
            let qLower = q.lowercased()
            let scored = combined.sorted { a, b in
                let sa = Self.relevanceScore(fileName: a.fileName, path: a.path, ext: a.ext, matchKind: a.matchKind, query: qLower)
                let sb = Self.relevanceScore(fileName: b.fileName, path: b.path, ext: b.ext, matchKind: b.matchKind, query: qLower)
                if sa != sb { return sa > sb }
                return a.modifiedAt > b.modifiedAt
            }
            let items: [[String: Any]] = scored.prefix(limit).map { hit in
                let offloaded = Self.isICloudOffloaded(path: hit.path)
                return [
                    "fileID": hit.fileID,
                    "chunkID": hit.chunkID,
                    "fileName": hit.fileName,
                    "path": hit.path,
                    "ext": hit.ext,
                    "byteSize": hit.byteSize,
                    "modifiedAt": hit.modifiedAt,
                    "snippet": hit.snippet,
                    "pageNumber": hit.pageNumber as Any,
                    "lineStart": hit.lineStart as Any,
                    "mediaTimestampMs": hit.mediaTimestampMs as Any,
                    "matchKind": hit.matchKind,
                    "isICloudOffloaded": offloaded
                ]
            }
            sendJSON(connection, object: ["query": q, "latencyMs": (latencyMs * 10).rounded() / 10, "results": items])

        case ("GET", "/api/recent"):
            struct RecentRow: Sendable {
                let fileID: String; let fileName: String; let path: String; let ext: String; let byteSize: Int64; let modifiedAt: Double
            }
            let kindFilter = (queryItems.first(where: { $0.name == "kind" })?.value ?? "all").lowercased()
            let limit = min(max(Int(queryItems.first(where: { $0.name == "limit" })?.value ?? "30") ?? 30, 1), 60)
            let fetchedRows: [RecentRow] = (try? await database.queue.read { db in
                let fetched = try Row.fetchAll(db, sql: """
                    SELECT id, file_name, current_path, file_extension, byte_size, modified_at
                    FROM files WHERE is_deleted = 0
                    ORDER BY modified_at DESC LIMIT 120
                    """)
                return fetched.map { row in
                    RecentRow(
                        fileID: (row["id"] as String?) ?? "",
                        fileName: (row["file_name"] as String?) ?? "",
                        path: (row["current_path"] as String?) ?? "",
                        ext: ((row["file_extension"] as String?) ?? "").lowercased(),
                        byteSize: (row["byte_size"] as Int64?) ?? 0,
                        modifiedAt: (row["modified_at"] as Double?) ?? 0
                    )
                }
            }) ?? []
            let filtered = fetchedRows
                .filter { Self.matchesKind(ext: $0.ext, fileName: $0.fileName, filter: kindFilter) }
                .sorted { a, b in
                    let ta = IndexingPriority.tier(forPath: a.path)
                    let tb = IndexingPriority.tier(forPath: b.path)
                    if ta != tb { return ta > tb }
                    return a.modifiedAt > b.modifiedAt
                }
                .prefix(limit)
            let rows: [[String: Any]] = filtered.map { r in
                ["fileID": r.fileID, "fileName": r.fileName, "path": r.path, "ext": r.ext, "byteSize": r.byteSize, "modifiedAt": r.modifiedAt]
            }
            sendJSON(connection, object: ["files": rows])

        case ("POST", "/api/ask"):
            guard let jsonData = bodyString.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let question = obj["question"] as? String, !question.isEmpty else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "question is required"])
                return
            }
            let start = Date()
            let response = try? await askEngine.ask(question: question) { q in
                var chunks: [RetrievedChunk] = []
                var seen = Set<String>()
                // 1. Filename matches first (catches iCloud dataless & PDF titles immediately).
                let nameHits = (try? self.searchEngine.search(query: q, limit: 4)) ?? []
                for hit in nameHits where seen.insert(hit.id).inserted {
                    chunks.append(RetrievedChunk(chunkID: hit.id, fileID: hit.id, fileName: hit.fileName, path: hit.path, text: "Matched filename: \(hit.fileName)"))
                }
                // 2. Lexical chunk content hits (no dist-site / dist noise unless explicitly requested).
                let hits = (try? await self.hybrid.search(query: q, limit: 12, includeVectorLeg: false).results) ?? []
                for hit in hits where seen.insert(hit.chunkID).inserted {
                    let lowerPath = hit.path.lowercased()
                    if lowerPath.contains("/dist-site/") || lowerPath.contains("/dist/") || lowerPath.contains("/public/llms") {
                        continue
                    }
                    chunks.append(RetrievedChunk(chunkID: hit.chunkID, fileID: hit.fileID, fileName: hit.fileName, path: hit.path, text: hit.snippet, pageNumber: hit.pageNumber, mediaTimestampMs: hit.mediaTimestampMs, lineStart: hit.lineStart, lineEnd: hit.lineEnd))
                }
                return Array(chunks.prefix(8))
            }
            let latencyMs = Date().timeIntervalSince(start) * 1000
            guard let response else {
                sendJSON(connection, status: "500 Internal Server Error", object: ["error": "Ask failed"])
                return
            }
            switch response.outcome {
            case .answered(let answer):
                sendJSON(connection, object: [
                    "outcome": "answered",
                    "latencyMs": (latencyMs * 10).rounded() / 10,
                    "sentences": answer.sentences.map { ["text": $0.text, "citations": $0.citations] },
                    "sources": answer.sources.map { ["index": $0.index, "fileName": $0.fileName, "path": $0.path, "pageNumber": $0.pageNumber as Any, "lineStart": $0.lineStart as Any] }
                ])
            case .abstained(let closest):
                sendJSON(connection, object: ["outcome": "abstained", "latencyMs": (latencyMs * 10).rounded() / 10, "closestFiles": closest])
            case .unanswerable:
                sendJSON(connection, object: ["outcome": "unanswerable", "latencyMs": (latencyMs * 10).rounded() / 10])
            }

        case ("GET", "/api/file"):
            guard let fileID = queryItems.first(where: { $0.name == "id" })?.value else {
                sendJSON(connection, status: "400 Bad Request", object: ["error": "id is required"])
                return
            }
            let inline = queryItems.first(where: { $0.name == "inline" })?.value == "1"
            let record: (name: String, path: String)? = try? await database.queue.read { db in
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT file_name, current_path FROM files WHERE id = ? AND is_deleted = 0
                    """, arguments: [fileID]) else { return nil }
                return (row["file_name"], row["current_path"])
            }
            guard let record else {
                sendJSON(connection, status: "404 Not Found", object: ["error": "File not found in index"])
                return
            }
            let fileURL = URL(fileURLWithPath: record.path)
            if Self.isICloudOffloaded(path: record.path) {
                try? FileManager.default.startDownloadingUbiquitousItem(at: fileURL)
                sendJSON(connection, status: "202 Accepted", object: [
                    "status": "downloading_from_icloud",
                    "fileName": record.name,
                    "message": "This file is offloaded to iCloud Drive on your Mac. Download started — try again in a few seconds (or choose Keep Downloaded in Finder)."
                ])
                return
            }
            guard let fileData = FileManager.default.contents(atPath: record.path) else {
                sendJSON(connection, status: "404 Not Found", object: ["error": "File unavailable or drive unplugged"])
                return
            }
            let mime = inline ? Self.mimeType(for: record.name) : "application/octet-stream"
            let disposition = inline ? "inline; filename=\"\(record.name)\"" : "attachment; filename=\"\(record.name)\""
            send(connection, status: "200 OK", contentType: mime, extraHeaders: ["Content-Disposition": disposition], body: fileData)

        default:
            sendJSON(connection, status: "404 Not Found", object: ["error": "Not found"])
        }
    }

    private static func matchesKind(ext: String, fileName: String, filter: String) -> Bool {
        let lower = fileName.lowercased()
        switch filter {
        case "pdf": return ext == "pdf"
        case "img", "images": return ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"].contains(ext)
        case "screenshots": return lower.hasPrefix("screenshot") || lower.hasPrefix("screen shot") || lower.hasPrefix("cleanshot")
        case "doc", "docs": return ["md", "txt", "rtf", "doc", "docx", "pages", "csv", "xlsx", "xls", "key"].contains(ext)
        case "code": return ["swift", "py", "js", "ts", "tsx", "rs", "go", "c", "cpp", "h", "json", "sql", "sh", "kt"].contains(ext)
        default: return true
        }
    }

    private static func mimeType(for fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "heic": return "image/heic"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "txt", "md", "swift", "py", "js", "ts", "json", "csv": return "text/plain; charset=utf-8"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        default: return "application/octet-stream"
        }
    }

    private static func isICloudOffloaded(path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
              let status = values.ubiquitousItemDownloadingStatus else {
            return false
        }
        return status == .notDownloaded
    }

    /// Relevance score prioritizing real user documents in ~/Documents & ~/Downloads
    /// over code, repo fixtures, and UI mockup screenshots.
    private static func relevanceScore(fileName: String, path: String, ext: String, matchKind: String, query: String) -> Int {
        var score = 0
        let lowerName = fileName.lowercased()
        let lowerPath = path.lowercased()

        // Match quality
        if matchKind == "name" { score += 25 }
        if !query.isEmpty && lowerName.contains(query) { score += 45 }

        // File type priority (human documents > code > misc)
        let humanDocs: Set<String> = ["pdf", "docx", "doc", "xlsx", "xls", "pptx", "ppt", "pages", "numbers", "key", "rtf", "csv"]
        let codeFiles: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "py", "cpp", "c", "h", "xml", "json", "jar", "kt", "rs", "go", "css", "html"]
        if humanDocs.contains(ext) { score += 50 }
        else if codeFiles.contains(ext) { score -= 30 }

        // Folder priority (user folders > dev repos / mockup assets)
        if lowerPath.contains("/documents/") || lowerPath.contains("/downloads/") { score += 25 }
        if lowerPath.contains("/local-mac-brain/") || lowerPath.contains("/antigravity projects/") || lowerPath.contains("/docs/design/") || lowerPath.contains("sahayak-android") {
            score -= 45
        }
        if lowerName.contains(".test.") || lowerName.contains("mock") { score -= 25 }
        return score
    }

    private func loadSessions() -> [PairedSession] {
        sessionsLock.lock()
        defer { sessionsLock.unlock() }
        guard let data = FileManager.default.contents(atPath: Self.sessionsURL.path),
              let sessions = try? JSONDecoder().decode([PairedSession].self, from: data) else {
            return []
        }
        return sessions
    }

    private func saveSession(_ session: PairedSession) {
        sessionsLock.lock()
        defer { sessionsLock.unlock() }
        let now = Date().timeIntervalSince1970
        var active: [PairedSession] = []
        if let data = FileManager.default.contents(atPath: Self.sessionsURL.path),
           let existing = try? JSONDecoder().decode([PairedSession].self, from: data) {
            active = existing.filter { $0.expiresAt > now }
        }
        active.append(session)
        if let encoded = try? JSONEncoder().encode(active) {
            try? encoded.write(to: Self.sessionsURL, options: .atomic)
        }
    }

    private func isTokenValid(_ token: String) -> Bool {
        let now = Date().timeIntervalSince1970
        return loadSessions().contains { $0.token == token && $0.expiresAt > now }
    }

    private static func generateToken() -> String {
        let bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        return Data(bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func detectTailscaleIP() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                let octets = ip.split(separator: ".").compactMap { Int($0) }
                if octets.count == 4 && octets[0] == 100 && (64...127).contains(octets[1]) {
                    return ip
                }
            }
        }
        return nil
    }

    private func sendJSON(_ connection: NWConnection, status: String = "200 OK", object: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        send(connection, status: status, contentType: "application/json", body: data)
    }

    private func send(_ connection: NWConnection, status: String, contentType: String, extraHeaders: [String: String] = [:], body: Data) {
        var header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: Content-Type, Authorization\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nConnection: close\r\n"
        for (k, v) in extraHeaders { header += "\(k): \(v)\r\n" }
        header += "\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Upgraded Responsive Phone Web App (Live Search-as-you-type, Filters, Rich Cards)

    private static let phoneWebAppHTML = """
    <!doctype html>
    <html lang="en"><head>
    <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <title>Dowse</title>
    <style>
      :root{--bg:#0b0b0d;--card:#151518;--line:rgba(255,255,255,.08);--text:#f2f2f3;--muted:#9a9aa2;--dim:#6e6e76;--ore:#f5b84a;--chip:#1e1e22;}
      @media(prefers-color-scheme:light){:root{--bg:#f5f5f7;--card:#fff;--line:rgba(0,0,0,.08);--text:#1d1d1f;--muted:#6e6e73;--dim:#8e8e93;--ore:#9a5b0b;--chip:#e9e9ee;}}
      *{box-sizing:border-box}
      body{margin:0;background:var(--bg);color:var(--text);font:15px -apple-system,system-ui,sans-serif;padding:16px 14px 40px;max-width:640px;margin-inline:auto;overflow-x:hidden}
      header{display:flex;align-items:center;justify-content:space-between;margin-bottom:14px}
      h1{font-size:24px;letter-spacing:-.5px;margin:0}
      .dot{width:8px;height:8px;border-radius:99px;background:#34c759;display:inline-block;margin-right:6px}
      .status-pill{font-size:12px;color:var(--muted);display:flex;align-items:center}
      .search-wrap{position:relative;margin-bottom:10px}
      input#q,input#code{width:100%;font:16px -apple-system,system-ui,sans-serif;border-radius:12px;border:1px solid var(--line);padding:12px 38px 12px 14px;background:var(--card);color:var(--text);outline:none;-webkit-appearance:none}
      input#q:focus{border-color:var(--ore)}
      .clear-btn{position:absolute;right:8px;top:50%;transform:translateY(-50%);background:var(--chip);color:var(--muted);border:none;border-radius:99px;width:24px;height:24px;font-size:14px;cursor:pointer;display:none}
      .chips{display:flex;gap:7px;overflow-x:auto;padding-bottom:6px;margin-bottom:8px;-webkit-overflow-scrolling:touch}
      .chips::-webkit-scrollbar{display:none}
      .chip{flex:0 0 auto;border:1px solid var(--line);background:var(--card);color:var(--muted);padding:6px 12px;border-radius:99px;font-size:13px;font-weight:500;cursor:pointer}
      .chip.active{background:rgba(245,184,74,.16);color:var(--ore);border-color:rgba(245,184,74,.4)}
      .meta-bar{font-size:12px;color:var(--dim);font-family:ui-monospace,monospace;margin-bottom:10px;display:flex;justify-content:space-between}
      .card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:12px;margin-bottom:10px;overflow:hidden}
      .card-top{display:flex;gap:10px;align-items:flex-start}
      .badge{flex:0 0 38px;height:38px;border-radius:9px;display:flex;align-items:center;justify-content:center;font-size:10px;font-weight:800;letter-spacing:.3px;background:var(--chip);color:var(--muted)}
      .b-pdf{background:rgba(255,69,58,.18);color:#ff453a}
      .b-img{background:rgba(94,92,230,.18);color:#7d7aff}
      .b-doc{background:rgba(10,132,255,.18);color:#3a9dff}
      .b-code{background:rgba(48,209,88,.18);color:#30d158}
      .card-body{min-width:0;flex:1}
      .fname{font-size:15px;font-weight:600;word-break:break-word;line-height:1.25}
      .sub{font-size:12px;color:var(--muted);margin-top:3px;font-family:ui-monospace,monospace;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
      .snip{font-size:13px;color:var(--muted);margin-top:7px;line-height:1.35;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden}
      .actions{display:flex;gap:8px;margin-top:10px;padding-top:9px;border-top:1px solid var(--line)}
      .btn{font-size:13px;font-weight:600;text-decoration:none;padding:6px 12px;border-radius:8px;background:var(--chip);color:var(--text)}
      .btn-ore{background:rgba(245,184,74,.16);color:var(--ore)}
      .pair-btn{width:100%;margin-top:10px;font:600 15px -apple-system,system-ui,sans-serif;border-radius:12px;padding:12px;border:none;background:var(--ore);color:#1a1408;cursor:pointer}
      .empty{text-align:center;color:var(--muted);padding:36px 16px;font-size:14px}
      .tip{font-size:12px;color:var(--dim);margin-top:18px;line-height:1.45;padding:12px;border-radius:12px;border:1px solid var(--line);background:var(--card)}
      .hidden{display:none}
    </style></head><body>
    <header>
      <h1>Dowse</h1>
      <div class="status-pill"><span class="dot"></span><span id="hostLbl">Local Mac</span></div>
    </header>

    <div id="pair" class="card">
      <div style="font-weight:600;margin-bottom:6px">Pair with your Mac</div>
      <div style="font-size:13px;color:var(--muted);margin-bottom:12px">Enter the 6-digit code shown on your Mac. Stays paired for 30 days.</div>
      <input id="code" inputmode="numeric" maxlength="6" placeholder="6-digit pairing code">
      <button class="pair-btn" onclick="doPair()">Pair Mac</button>
      <div id="pairErr" style="color:#ff453a;font-size:12px;margin-top:8px"></div>
    </div>

    <div id="app" class="hidden">
      <div class="search-wrap">
        <input id="q" type="search" autocomplete="off" autocorrect="off" placeholder="Search files, or start with ? to ask…">
        <button id="clr" class="clear-btn" onclick="clearSearch()">×</button>
      </div>
      <div class="chips" id="chips">
        <button class="chip active" data-k="all">All</button>
        <button class="chip" data-k="pdf">PDFs</button>
        <button class="chip" data-k="doc">Docs</button>
        <button class="chip" data-k="img">Images</button>
        <button class="chip" data-k="code">Code</button>
      </div>
      <div class="meta-bar"><span id="status">Loading…</span><span id="lat"></span></div>
      <div id="out"></div>
      <div class="tip"><b>On the go:</b> Install <b>Tailscale</b> (free) on your Mac and iPhone, leave your Mac awake, and open your Mac's <code>100.x.y.z:7842</code> URL from anywhere. Tip: tap Share → <b>Add to Home Screen</b> in Safari for an app-like experience.</div>
    </div>

    <script>
      let tok = localStorage.getItem('dowse_tok') || '';
      let kind = 'all';
      let timer = null;
      const $ = id => document.getElementById(id);

      function fmtBytes(b){
        if(!b || b<=0) return '—';
        if(b<1024) return b+' B';
        if(b<1048576) return (b/1024).toFixed(0)+' KB';
        if(b<1073741824) return (b/1048576).toFixed(1)+' MB';
        return (b/1073741824).toFixed(2)+' GB';
      }
      function fmtDate(ts){
        if(!ts) return '';
        const d = new Date(ts*1000);
        return d.toLocaleDateString(undefined,{month:'short',day:'numeric'});
      }
      function shortPath(p){
        return (p||'').replace(/^\\/Users\\/[^\\/]+/, '~').replace(/\\/[^\\/]+$/, '');
      }
      function badgeInfo(name, ext){
        const e = (ext || (name.split('.').pop()||'')).toLowerCase();
        if(e==='pdf') return ['PDF','b-pdf'];
        if(['png','jpg','jpeg','heic','webp','gif'].includes(e)) return [e.toUpperCase().slice(0,4),'b-img'];
        if(['md','txt','doc','docx','rtf','csv','xlsx','xls','pages','key'].includes(e)) return [e.toUpperCase().slice(0,4),'b-doc'];
        if(['swift','py','js','ts','tsx','rs','go','c','cpp','h','json','kt','sql','sh'].includes(e)) return [e.toUpperCase().slice(0,4),'b-code'];
        return [e ? e.toUpperCase().slice(0,4) : 'FILE',''];
      }
      function esc(s){return String(s||'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));}

      function renderFiles(files, emptyMsg){
        if(!files || !files.length){
          $('out').innerHTML = `<div class="empty">${emptyMsg}</div>`;
          return;
        }
        $('out').innerHTML = files.map(f=>{
          const [lbl, cls] = badgeInfo(f.fileName, f.ext);
          const meta = [fmtBytes(f.byteSize), fmtDate(f.modifiedAt), f.isICloudOffloaded ? '☁ iCloud' : '', shortPath(f.path)].filter(Boolean).join(' · ');
          const loc = f.pageNumber ? `p. ${f.pageNumber} · ` : '';
          const dl = `/api/file?id=${encodeURIComponent(f.fileID)}&token=${encodeURIComponent(tok)}`;
          const pv = dl + '&inline=1';
          return `<div class="card">
            <div class="card-top">
              <div class="badge ${cls}">${lbl}</div>
              <div class="card-body">
                <div class="fname">${esc(f.fileName)}</div>
                <div class="sub">${esc(loc + meta)}</div>
              </div>
            </div>
            ${f.snippet ? `<div class="snip">${esc(f.snippet)}</div>` : ''}
            <div class="actions">
              <a class="btn btn-ore" href="${pv}" target="_blank">Preview</a>
              <a class="btn" href="${dl}">Download</a>
            </div>
          </div>`;
        }).join('');
      }

      async function doPair(){
        const r = await fetch('/api/pair',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({code:$('code').value,deviceName:'iPhone Web'})});
        const j = await r.json();
        if(!r.ok){$('pairErr').textContent=j.error||'Invalid code';return;}
        tok=j.token; localStorage.setItem('dowse_tok',tok);
        $('pair').classList.add('hidden'); $('app').classList.remove('hidden');
        loadHealth(); loadRecent();
      }
      async function loadHealth(){
        try{const r=await fetch('/api/health');const j=await r.json();if(j.host)$('hostLbl').textContent=j.host+' · '+(j.files||0)+' files';}catch{}
      }
      async function loadRecent(){
        $('status').textContent='Recent files'; $('lat').textContent='';
        const r = await fetch('/api/recent?kind='+encodeURIComponent(kind)+'&limit=30',{headers:{Authorization:'Bearer '+tok}});
        if(r.status===401){localStorage.removeItem('dowse_tok');location.reload();return;}
        const j = await r.json();
        renderFiles(j.files, 'No files indexed in this category yet.');
      }
      async function runQuery(){
        const v = $('q').value.trim();
        $('clr').style.display = v ? 'block' : 'none';
        if(!v) return loadRecent();
        if(v.startsWith('?')){
          const q = v.slice(1).trim();
          if(q.length<3){$('status').textContent='Keep typing your question…';return;}
          $('status').textContent='Asking your Mac…';
          const r = await fetch('/api/ask',{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+tok},body:JSON.stringify({question:q})});
          const j = await r.json();
          $('status').textContent='Ask'; $('lat').textContent=(j.latencyMs||0)+' ms';
          if(j.outcome==='answered'){
            $('out').innerHTML = `<div class="card"><div style="font-size:16px;font-weight:600;line-height:1.4">${j.sentences.map(s=>esc(s.text)+' <span style="color:var(--ore)">['+s.citations.join(',')+']</span>').join(' ')}</div></div>`
              + (j.sources||[]).map(s=>`<div class="card"><div class="fname">[${s.index}] ${esc(s.fileName)}</div><div class="sub">${esc(shortPath(s.path))}</div></div>`).join('');
          } else {
            $('out').innerHTML = `<div class="card"><div class="fname">I couldn't find that.</div><div class="snip">Closest: ${esc((j.closestFiles||[]).join(', ')||'none')}</div></div>`;
          }
          return;
        }
        const r = await fetch('/api/search?q='+encodeURIComponent(v)+'&kind='+encodeURIComponent(kind)+'&limit=30',{headers:{Authorization:'Bearer '+tok}});
        if(r.status===401){localStorage.removeItem('dowse_tok');location.reload();return;}
        const j = await r.json();
        $('status').textContent = `${(j.results||[]).length} result${(j.results||[]).length===1?'':'s'}`;
        $('lat').textContent = (j.latencyMs||0)+' ms';
        renderFiles(j.results, `No matches for “${esc(v)}”.`);
      }
      function clearSearch(){ $('q').value=''; runQuery(); $('q').focus(); }

      $('q').addEventListener('input', ()=>{ clearTimeout(timer); timer = setTimeout(runQuery, 140); });
      document.querySelectorAll('.chip').forEach(btn=>{
        btn.addEventListener('click', ()=>{
          document.querySelectorAll('.chip').forEach(c=>c.classList.remove('active'));
          btn.classList.add('active'); kind = btn.dataset.k; runQuery();
        });
      });

      if(tok){ $('pair').classList.add('hidden'); $('app').classList.remove('hidden'); loadHealth(); loadRecent(); }
    </script></body></html>
    """
}

@main
struct DowseServerMain {
    static func main() throws {
        let args = CommandLine.arguments
        let dbPath: String
        if let idx = args.firstIndex(of: "--db"), idx + 1 < args.count {
            dbPath = args[idx + 1]
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            dbPath = support.appendingPathComponent("Dowse/dowse.sqlite").path
        }
        let port: UInt16
        if let idx = args.firstIndex(of: "--port"), idx + 1 < args.count, let parsed = UInt16(args[idx + 1]) {
            port = parsed
        } else {
            port = 7842
        }
        let code: String
        if let idx = args.firstIndex(of: "--code"), idx + 1 < args.count {
            code = args[idx + 1]
        } else {
            code = String(format: "%06d", Int.random(in: 100_000...999_999))
        }

        let database = try BrainDatabase(path: dbPath)
        let server = CompanionServer(database: database, port: port, pairingCode: code)
        try server.start()
        dispatchMain()
    }
}
