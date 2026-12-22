import Foundation
import Network
import CryptoKit
import GRDB
import Engine

/// Dowse Companion Server (`dowse-server`).
/// Serves the responsive Phone Web App and JSON REST API for the native iOS &
/// Android companion apps over **home Wi-Fi** or **Tailscale**.
///
/// Security model:
/// - Lives in its own executable outside `App/` and `Engine/` so `NetworkGate`'s
///   zero-direct-networking invariant remains 100% intact.
/// - Off by default; launched only when the user enables Phone Access in Settings.
/// - Requires a 6-digit pairing code (exchanged for a 30-day revocable Bearer token).
/// - Strictly read-only: serves only indexed, non-deleted files (zero path traversal).

struct PairedSession: Codable {
    var token: String
    var deviceName: String
    var createdAt: TimeInterval
    var expiresAt: TimeInterval
}

final class CompanionServer: @unchecked Sendable {
    private let database: BrainDatabase
    private let hybrid: HybridSearch
    private let askEngine: AskEngine
    private let port: UInt16
    private let pairingCode: String
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.dowsemac.dowse.server", attributes: .concurrent)

    private static let sessionsKey = "companionSessionsJSON"

    init(database: BrainDatabase, port: UInt16, pairingCode: String) {
        self.database = database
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

        // Public CORS preflight
        if method == "OPTIONS" {
            send(connection, status: "204 No Content", contentType: "text/plain", body: Data())
            return
        }

        // Public Phone Web App & Health check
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
                "version": "1.0.0",
                "host": Host.current().localizedName ?? "Mac",
                "files": fileCount,
                "tailscaleIP": Self.detectTailscaleIP() ?? NSNull()
            ])
            return
        }

        // Pairing endpoint: 6-digit code -> 30-day Bearer token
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

        // All remaining endpoints require a valid paired Bearer token (or ?token= for direct file links).
        let bearer = headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "")
            ?? queryItems.first(where: { $0.name == "token" })?.value
        guard let bearer, isTokenValid(bearer) else {
            sendJSON(connection, status: "401 Unauthorized", object: ["error": "Pairing required"])
            return
        }

        switch (method, path) {
        case ("GET", "/api/search"):
            let q = queryItems.first(where: { $0.name == "q" })?.value ?? ""
            let limit = min(max(Int(queryItems.first(where: { $0.name == "limit" })?.value ?? "20") ?? 20, 1), 50)
            let start = Date()
            let hits = (try? await hybrid.search(query: q, limit: limit).results) ?? []
            let latencyMs = Date().timeIntervalSince(start) * 1000
            let items: [[String: Any]] = hits.map { hit in
                [
                    "fileID": hit.fileID,
                    "chunkID": hit.chunkID,
                    "fileName": hit.fileName,
                    "path": hit.path,
                    "snippet": hit.snippet,
                    "pageNumber": hit.pageNumber as Any,
                    "lineStart": hit.lineStart as Any,
                    "mediaTimestampMs": hit.mediaTimestampMs as Any
                ]
            }
            sendJSON(connection, object: ["query": q, "latencyMs": (latencyMs * 10).rounded() / 10, "results": items])

        case ("GET", "/api/recent"):
            struct RecentRow: Sendable {
                let fileID: String; let fileName: String; let path: String; let ext: String; let byteSize: Int64; let modifiedAt: Double
            }
            let limit = min(max(Int(queryItems.first(where: { $0.name == "limit" })?.value ?? "25") ?? 25, 1), 50)
            let fetchedRows: [RecentRow] = (try? await database.queue.read { db in
                let fetched = try Row.fetchAll(db, sql: """
                    SELECT id, file_name, current_path, file_extension, byte_size, modified_at
                    FROM files WHERE is_deleted = 0
                    ORDER BY modified_at DESC LIMIT ?
                    """, arguments: [limit])
                return fetched.map { row in
                    RecentRow(
                        fileID: (row["id"] as String?) ?? "",
                        fileName: (row["file_name"] as String?) ?? "",
                        path: (row["current_path"] as String?) ?? "",
                        ext: (row["file_extension"] as String?) ?? "",
                        byteSize: (row["byte_size"] as Int64?) ?? 0,
                        modifiedAt: (row["modified_at"] as Double?) ?? 0
                    )
                }
            }) ?? []
            let rows: [[String: Any]] = fetchedRows.map { r in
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
                let hits = (try? await self.hybrid.search(query: q, limit: 8).results) ?? []
                return hits.map {
                    RetrievedChunk(chunkID: $0.chunkID, fileID: $0.fileID, fileName: $0.fileName, path: $0.path, text: $0.snippet, pageNumber: $0.pageNumber, mediaTimestampMs: $0.mediaTimestampMs, lineStart: $0.lineStart, lineEnd: $0.lineEnd)
                }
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
            let record: (name: String, path: String)? = try? await database.queue.read { db in
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT file_name, current_path FROM files WHERE id = ? AND is_deleted = 0
                    """, arguments: [fileID]) else { return nil }
                return (row["file_name"], row["current_path"])
            }
            guard let record, let fileData = FileManager.default.contents(atPath: record.path) else {
                sendJSON(connection, status: "404 Not Found", object: ["error": "File unavailable or drive unplugged"])
                return
            }
            send(
                connection,
                status: "200 OK",
                contentType: "application/octet-stream",
                extraHeaders: ["Content-Disposition": "attachment; filename=\"\(record.name)\""],
                body: fileData
            )

        default:
            sendJSON(connection, status: "404 Not Found", object: ["error": "Not found"])
        }
    }

    // MARK: - Sessions & Tailscale

    private func loadSessions() -> [PairedSession] {
        guard let json = try? database.setting(forKey: Self.sessionsKey),
              let data = json.data(using: .utf8),
              let sessions = try? JSONDecoder().decode([PairedSession].self, from: data) else {
            return []
        }
        return sessions
    }

    private func saveSession(_ session: PairedSession) {
        let now = Date().timeIntervalSince1970
        var active = loadSessions().filter { $0.expiresAt > now }
        active.append(session)
        if let data = try? JSONEncoder().encode(active),
           let json = String(data: data, encoding: .utf8) {
            try? database.setSetting(json, forKey: Self.sessionsKey)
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

    /// Detects the active Tailscale CGNAT IPv4 address (`100.64.0.0/10`) using `getifaddrs`.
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

    // MARK: - HTTP Helpers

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

    // MARK: - Embedded Responsive Phone Web App

    private static let phoneWebAppHTML = """
    <!doctype html>
    <html lang="en"><head>
    <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Dowse — Mobile</title>
    <style>
      :root{--bg:#0b0b0d;--card:#18181b;--line:rgba(255,255,255,.09);--text:#f2f2f3;--muted:#9a9aa2;--ore:#f5b84a;}
      @media(prefers-color-scheme:light){:root{--bg:#f5f5f7;--card:#fff;--line:rgba(0,0,0,.09);--text:#1d1d1f;--muted:#6e6e73;--ore:#9a5b0b;}}
      *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:15px -apple-system,system-ui,sans-serif;padding:18px;max-width:680px;margin-inline:auto}
      h1{font-size:22px;margin:0 0 4px}p.sub{color:var(--muted);margin:0 0 18px;font-size:13px}
      input,button{font:inherit;border-radius:10px;border:1px solid var(--line);padding:11px 14px;background:var(--card);color:var(--text)}
      input{width:100%}button{cursor:pointer;font-weight:600;background:var(--ore);color:#1a1408;border:none}
      .row{display:flex;gap:8px;margin-bottom:14px}.card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:12px;margin-bottom:10px}
      .meta{color:var(--muted);font-size:12px;font-family:ui-monospace,monospace}.hidden{display:none}
      a.dl{color:var(--ore);text-decoration:none;font-size:13px;font-weight:600}
    </style></head><body>
    <h1>Dowse</h1><p class="sub">Local Mac search &amp; files over Tailscale or Wi-Fi · Zero cloud</p>
    <div id="pair" class="card">
      <div style="margin-bottom:8px;font-weight:600">Enter 6-digit pairing code from your Mac</div>
      <div class="row"><input id="code" inputmode="numeric" placeholder="123456"><button onclick="doPair()">Pair</button></div>
      <div id="pairErr" class="meta"></div>
    </div>
    <div id="app" class="hidden">
      <div class="row"><input id="q" placeholder="Search files or start with ? to ask…"><button onclick="run()">Go</button></div>
      <div id="status" class="meta" style="margin-bottom:10px"></div>
      <div id="out"></div>
    </div>
    <script>
      let tok = localStorage.getItem('dowse_tok') || '';
      if(tok){pair.classList.add('hidden');app.classList.remove('hidden');loadRecent();}
      async function doPair(){
        const r = await fetch('/api/pair',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({code:code.value,deviceName:navigator.userAgent.slice(0,40)})});
        const j = await r.json();
        if(!r.ok){pairErr.textContent=j.error||'Failed';return;}
        tok=j.token;localStorage.setItem('dowse_tok',tok);pair.classList.add('hidden');app.classList.remove('hidden');loadRecent();
      }
      async function loadRecent(){
        const r = await fetch('/api/recent',{headers:{Authorization:'Bearer '+tok}});
        if(!r.ok)return; const j=await r.json();
        status.textContent='Recent files on your Mac';
        out.innerHTML=(j.files||[]).map(f=>`<div class="card"><div><b>${f.fileName}</b></div><div class="meta">${f.path}</div><a class="dl" href="/api/file?id=${encodeURIComponent(f.fileID)}&token=${encodeURIComponent(tok)}">Download</a></div>`).join('');
      }
      async function run(){
        const v=q.value.trim(); if(!v)return loadRecent();
        if(v.startsWith('?')){
          const r=await fetch('/api/ask',{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+tok},body:JSON.stringify({question:v.slice(1).trim()})});
          const j=await r.json(); status.textContent=`Answered in ${j.latencyMs} ms`;
          if(j.outcome==='answered'){out.innerHTML=`<div class="card">${j.sentences.map(s=>s.text+' ['+s.citations.join(',')+']').join(' ')}</div>`+j.sources.map(s=>`<div class="card"><b>[${s.index}] ${s.fileName}</b><div class="meta">${s.path}</div></div>`).join('');}
          else{out.innerHTML=`<div class="card">I couldn't find that. Closest: ${(j.closestFiles||[]).join(', ')}</div>`;}
          return;
        }
        const r=await fetch('/api/search?q='+encodeURIComponent(v),{headers:{Authorization:'Bearer '+tok}});
        const j=await r.json(); status.textContent=`${j.results.length} results · ${j.latencyMs} ms`;
        out.innerHTML=(j.results||[]).map(f=>`<div class="card"><div><b>${f.fileName}</b></div><div style="font-size:13px;margin:4px 0">${f.snippet||''}</div><div class="meta">${f.path}</div><a class="dl" href="/api/file?id=${encodeURIComponent(f.fileID)}&token=${encodeURIComponent(tok)}">Download</a></div>`).join('');
      }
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
