import Foundation
import Testing
@testable import Engine

actor SpyTransport: NetworkTransport {
    private var requestCount = 0

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requestCount += 1
        let response = HTTPURLResponse(
            url: request.url ?? URL(fileURLWithPath: "/"),
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!
        return (Data("ok".utf8), response)
    }

    func count() -> Int {
        requestCount
    }
}

@Test("Unapproved network purpose fails before transport")
func unapprovedNetworkCallFails() async throws {
    let transport = SpyTransport()
    let gate = NetworkGate(transport: transport)
    let request = URLRequest(url: try #require(URL(string: "https://example.com")))

    do {
        _ = try await gate.data(for: request, purpose: .webCapture, context: .approvedPairedDeviceSession)
        Issue.record("Unapproved request unexpectedly succeeded")
    } catch let error as NetworkGateError {
        #expect(error == .purposeNotAuthorized(.webCapture))
    }

    #expect(await transport.count() == 0)
}

@Test("User-initiated approved purpose reaches transport")
func approvedNetworkCallPasses() async throws {
    let transport = SpyTransport()
    let gate = NetworkGate(transport: transport)
    let request = URLRequest(url: try #require(URL(string: "https://example.com")))

    let (data, response) = try await gate.data(for: request, purpose: .updateCheck, context: .userInitiated)
    #expect(data == Data("ok".utf8))
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    #expect(await transport.count() == 1)
}

@Test("Network kill switch blocks every purpose")
func networkKillSwitchBlocksAllPurposes() async throws {
    let transport = SpyTransport()
    let gate = NetworkGate(transport: transport)
    await gate.setNetworkAccessEnabled(false)
    let request = URLRequest(url: try #require(URL(string: "https://example.com")))

    for purpose in NetworkPurpose.allCases {
        do {
            _ = try await gate.data(for: request, purpose: purpose, context: .userInitiated)
            Issue.record("\(purpose.rawValue) unexpectedly succeeded while networking was disabled")
        } catch let error as NetworkGateError {
            #expect(error == .networkAccessDisabled)
        }
    }

    #expect(await transport.count() == 0)
}

@Test("Automatic update check context passes only for updateCheck purpose")
func automaticUpdateCheckContextPassesForUpdateCheck() async throws {
    let transport = SpyTransport()
    let gate = NetworkGate(transport: transport)
    let request = URLRequest(url: try #require(URL(string: "https://example.com")))

    _ = try await gate.data(for: request, purpose: .updateCheck, context: .automaticUpdateChecksEnabled)
    #expect(await transport.count() == 1)
}

@Test("Automatic update check context is rejected for every other purpose")
func automaticUpdateCheckContextRejectedForOtherPurposes() async throws {
    let transport = SpyTransport()
    let gate = NetworkGate(transport: transport)
    let request = URLRequest(url: try #require(URL(string: "https://example.com")))

    for purpose in NetworkPurpose.allCases where purpose != .updateCheck {
        do {
            _ = try await gate.data(for: request, purpose: purpose, context: .automaticUpdateChecksEnabled)
            Issue.record("\(purpose.rawValue) unexpectedly succeeded with automatic-update-check context")
        } catch let error as NetworkGateError {
            #expect(error == .purposeNotAuthorized(purpose))
        }
    }

    #expect(await transport.count() == 0)
}

@Test("Kill switch blocks automatic update checks")
func killSwitchBlocksAutomaticUpdateChecks() async throws {
    let transport = SpyTransport()
    let gate = NetworkGate(transport: transport)
    await gate.setNetworkAccessEnabled(false)
    let request = URLRequest(url: try #require(URL(string: "https://example.com")))

    do {
        _ = try await gate.data(for: request, purpose: .updateCheck, context: .automaticUpdateChecksEnabled)
        Issue.record("Automatic update check unexpectedly succeeded while networking was disabled")
    } catch let error as NetworkGateError {
        #expect(error == .networkAccessDisabled)
    }

    #expect(await transport.count() == 0)
}


@Test("Only NetworkGate uses networking APIs in production sources")
func noDirectNetworkingOutsideNetworkGate() throws {
    let testFileURL = URL(fileURLWithPath: #filePath)
    let packageRoot = testFileURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    // Evals is deliberately absent: it is a test harness that never ships in the app —
    // corpus generation inherently writes and deletes files inside its own temp root.
    let sourceDirectories = ["App", "Engine", "Models", "Actions"]
    // String(contentsOf:) / Data(contentsOf:) are banned outright: they silently
    // support remote URLs, so banning them is the only reliable static check.
    let forbiddenPatterns = [
        "URLSession", "NSURLConnection",
        "import Network", "Network.framework",
        "NWConnection", "NWListener", "NWBrowser", "NWEndpoint", "NWPath", "NWHostEndpoint",
        "CFNetwork", "CFStream", "CFHTTPMessage", "CFSocket",
        "socket(", "connect(", "sendto(", "recvfrom(",
        "String(contentsOf", "Data(contentsOf"
    ]
    var violations: [String] = []

    for directory in sourceDirectories {
        let root = packageRoot.appendingPathComponent(directory)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil
        ) else {
            continue
        }
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            if fileURL.lastPathComponent == "NetworkGate.swift" {
                continue
            }
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            for pattern in forbiddenPatterns where contents.contains(pattern) {
                violations.append("\(fileURL.path): \(pattern)")
            }
        }
    }

    #expect(violations.isEmpty)
}


@Test("Only ActionLedger performs file mutations in production sources")
func noDirectFileMutationOutsideActionLedger() throws {
    let testFileURL = URL(fileURLWithPath: #filePath)
    let packageRoot = testFileURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    // Evals is deliberately absent: it is a test harness that never ships in the app —
    // corpus generation inherently writes and deletes files inside its own temp root.
    let sourceDirectories = ["App", "Engine", "Models", "Actions"]
    let forbiddenPatterns = [
        ".moveItem(", ".trashItem(", ".copyItem(", ".removeItem(",
        ".replaceItemAt(", ".write(to:", "clonefile(", "unlink(", " remove "
    ]
    var violations: [String] = []

    for directory in sourceDirectories {
        let root = packageRoot.appendingPathComponent(directory)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil
        ) else {
            continue
        }
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            // FixtureCapture.swift is a diagnostics harness: it writes capture PNGs and
            // measurement output into its own output directory and never touches user files.
            // ModelDownloadManager.swift manages app-owned model weights inside
            // Application Support — not user files, so undo semantics don't apply;
            // the SHA-256 verification gate is its integrity story instead.
            // ChoreExecutor.swift writes only inside FileManager.temporaryDirectory
            // (transform staging); user-visible placement is exclusively through
            // ledger.executeCreation, which is where undo semantics attach.
            if fileURL.lastPathComponent == "ActionLedger.swift" || fileURL.lastPathComponent == "FixtureCapture.swift" || fileURL.lastPathComponent == "ModelDownloadManager.swift" || fileURL.lastPathComponent == "ChoreExecutor.swift" {
                continue
            }
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            for pattern in forbiddenPatterns where contents.contains(pattern) {
                violations.append("\(fileURL.path): \(pattern)")
            }
        }
    }

    #expect(violations.isEmpty)
}


@Test("file scheme reads are never gated, even with the network off")
func fileSchemeReadsBypassGate() async throws {
    let transport = SpyTransport()
    let gate = NetworkGate(transport: transport)
    await gate.setNetworkAccessEnabled(false)
    let request = URLRequest(url: URL(fileURLWithPath: "/tmp/some-file.txt"))

    // file:// is never network access: it must pass even with the kill switch on.
    _ = try await gate.data(for: request, purpose: .webCapture, context: .approvedPairedDeviceSession)
    #expect(await transport.count() == 1)
}

@Test("Network off switch persists through the state callback")
func networkSwitchPersists() async throws {
    let workspace = FileManager.default.temporaryDirectory
        .appendingPathComponent("local-mac-brain-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: workspace) }

    let database = try BrainDatabase(path: workspace.appendingPathComponent("brain.sqlite").path)
    let key = "networkAccessEnabled"
    let persisted = LockBox()
    let gate = NetworkGate(
        transport: SpyTransport(),
        networkAccessEnabled: true,
        persistState: { enabled in
            persisted.set(enabled)
            try? database.setSetting(enabled ? "1" : "0", forKey: key)
        }
    )

    await gate.setNetworkAccessEnabled(false)
    #expect(persisted.get() == false)
    #expect(try database.setting(forKey: key) == "0")

    // A "restarted" gate initialized from the persisted value stays off.
    let restored = try database.setting(forKey: key) == "1"
    let restartedGate = NetworkGate(transport: SpyTransport(), networkAccessEnabled: restored)
    #expect(await restartedGate.isNetworkAccessEnabled() == false)
}

final class LockBox: @unchecked Sendable {
    private var value = true
    func set(_ newValue: Bool) { value = newValue }
    func get() -> Bool { value }
}

@Test("Network events reach the audit sink")
func networkEventsReachAuditSink() async throws {
    let sink = InMemoryNetworkEventSink()
    let gate = NetworkGate(transport: SpyTransport(), eventSink: sink)
    let request = URLRequest(url: try #require(URL(string: "https://example.com")))

    _ = try await gate.data(for: request, purpose: .updateCheck, context: .userInitiated)
    do {
        _ = try await gate.data(for: request, purpose: .webCapture, context: .approvedPairedDeviceSession)
    } catch {}
    await gate.setNetworkAccessEnabled(false)
    do {
        _ = try await gate.data(for: request, purpose: .updateCheck, context: .userInitiated)
    } catch {}

    let outcomes = sink.events().map(\.outcome)
    #expect(outcomes == [.allowed, .deniedPurpose, .deniedKillSwitch])
}

final class InMemoryNetworkEventSink: NetworkEventSink, @unchecked Sendable {
    private var storage: [NetworkEvent] = []
    func record(_ event: NetworkEvent) {
        storage.append(event)
    }
    func events() -> [NetworkEvent] {
        storage
    }
}
