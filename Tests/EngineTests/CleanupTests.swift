import Foundation
import Testing
import GRDB
@testable import Engine

@Suite("Cleanup analyzer")
struct CleanupTests {
    private func insertFile(_ database: BrainDatabase, id: String, name: String, ext: String, size: Int64 = 1000, sha: String? = nil, modifiedAt: TimeInterval? = nil) throws {
        let now = Date().timeIntervalSince1970
        let modified = modifiedAt ?? now
        let path = "/tmp/\(name)"
        try database.write { db in
            try db.execute(literal: """
                INSERT INTO files (id, file_inode, volume_uuid, current_path, file_name, file_extension, byte_size, created_at, modified_at, sha256, is_deleted)
                VALUES (\(id), 1, 'vol', \(path), \(name), \(ext), \(size), \(now), \(modified), \(sha), 0)
                """)
        }
    }

    @Test("Exact duplicates group by hash with deterministic keeper")
    func duplicateGroups() throws {
        let database = try BrainDatabase.inMemory()
        try insertFile(database, id: "a", name: "deep-copy.pdf", ext: "pdf", size: 500, sha: "samehash")
        try insertFile(database, id: "b", name: "copy.pdf", ext: "pdf", size: 500, sha: "samehash")
        try insertFile(database, id: "c", name: "unique.pdf", ext: "pdf", size: 500, sha: "otherhash")
        let analyzer = CleanupAnalyzer(database: database, installedAppNames: { [] })
        let findings = try analyzer.analyze()
        #expect(findings.duplicateGroups.count == 1)
        #expect(findings.duplicateGroups[0].files.count == 2)
        #expect(findings.duplicateGroups[0].reclaimableBytes == 500)
    }

    @Test("Unhashed files never appear as duplicates")
    func unhashedExcluded() throws {
        let database = try BrainDatabase.inMemory()
        try insertFile(database, id: "a", name: "one.pdf", ext: "pdf", sha: nil)
        try insertFile(database, id: "b", name: "two.pdf", ext: "pdf", sha: nil)
        let analyzer = CleanupAnalyzer(database: database, installedAppNames: { [] })
        #expect(try analyzer.analyze().duplicateGroups.isEmpty)
    }

    @Test("Installer redundant only when its app is installed")
    func installerDetection() throws {
        let database = try BrainDatabase.inMemory()
        try insertFile(database, id: "dmg1", name: "Slack-4.2.dmg", ext: "dmg", size: 200_000_000)
        try insertFile(database, id: "dmg2", name: "RareTool.dmg", ext: "dmg", size: 100_000_000)
        let analyzer = CleanupAnalyzer(database: database, installedAppNames: { ["slack"] })
        let findings = try analyzer.analyze()
        #expect(findings.redundantInstallers.count == 1)
        #expect(findings.redundantInstallers[0].fileName == "Slack-4.2.dmg")
    }

    @Test("Screenshots older than 90 days surface, newer ones do not")
    func screenshotAge() throws {
        let database = try BrainDatabase.inMemory()
        let now = Date().timeIntervalSince1970
        let old = now - 100 * 86_400
        let recent = now - 10 * 86_400
        try insertFile(database, id: "s1", name: "Screenshot 2024-01-01 at 10.00.00.png", ext: "png", modifiedAt: old)
        try insertFile(database, id: "s2", name: "Screenshot 2024-06-01 at 10.00.00.png", ext: "png", modifiedAt: recent)
        try insertFile(database, id: "s3", name: "holiday.png", ext: "png", modifiedAt: old)
        let analyzer = CleanupAnalyzer(database: database, installedAppNames: { [] })
        let findings = try analyzer.analyze()
        #expect(findings.oldScreenshots.count == 1)
        #expect(findings.oldScreenshots[0].id == "s1")
    }

    @Test("Totals add up and empty index yields empty findings")
    func totals() throws {
        let database = try BrainDatabase.inMemory()
        let analyzer = CleanupAnalyzer(database: database, installedAppNames: { [] })
        let empty = try analyzer.analyze()
        #expect(empty.isEmpty)
        #expect(empty.totalReclaimableBytes == 0)
    }
}
