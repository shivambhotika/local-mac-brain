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
    let sourceDirectories = ["App", "Engine", "Models", "Actions", "Evals"]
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
    let sourceDirectories = ["App", "Engine", "Models", "Actions", "Evals"]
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
            if fileURL.lastPathComponent == "ActionLedger.swift" {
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
