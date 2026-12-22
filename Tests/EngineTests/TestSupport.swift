import Foundation
@testable import Engine

func withTemporaryWorkspace<T>(_ body: (URL) throws -> T) throws -> T {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("local-mac-brain-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: url)
    }
    return try body(url)
}

func writeTestFile(_ url: URL, contents: String = "test") throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data(contents.utf8).write(to: url)
}

extension Job {
    /// Test fixture constructor — jobs are normally produced by JobQueue.
    static func makeTestInstance(fileID: String, path: String) -> Job {
        Job.testMake(id: UUID().uuidString, type: .extractAndChunk, payload: ["fileID": fileID, "path": path])
    }
}
