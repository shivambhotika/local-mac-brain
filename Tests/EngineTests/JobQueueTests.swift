import Foundation
import Testing
@testable import Engine

@Suite("Job queue")
struct JobQueueTests {
    private func makeDatabase() throws -> BrainDatabase {
        try BrainDatabase.inMemory()
    }

    @Test("Recency-first ordering: files under 30 days old claim before older files")
    func recencyFirstOrdering() throws {
        let database = try makeDatabase()
        let queue = JobQueue(database: database)
        let now = Date().timeIntervalSince1970
        let oldPriority = JobQueue.priority(forModifiedAt: now - 60 * 24 * 3600, now: now)
        let recentPriority = JobQueue.priority(forModifiedAt: now - 2 * 24 * 3600, now: now)
        #expect(oldPriority > recentPriority)

        _ = try queue.enqueue(type: .indexFile, payload: ["path": "/tmp/old"], priority: oldPriority)
        _ = try queue.enqueue(type: .indexFile, payload: ["path": "/tmp/recent"], priority: recentPriority)
        let first = try queue.claim()
        #expect(first?.payload["path"] == "/tmp/recent")
    }

    @Test("Killing the app mid-index loses nothing: processing jobs requeue on recovery")
    func crashRecoveryRequeuesProcessing() throws {
        let database = try makeDatabase()
        let queue = JobQueue(database: database)
        _ = try queue.enqueue(type: .indexFile, payload: ["path": "/tmp/a"], priority: 0)
        _ = try queue.enqueue(type: .indexFile, payload: ["path": "/tmp/b"], priority: 0)
        let claimed = try queue.claim()
        #expect(claimed != nil)
        // Simulated crash: the claimed job never completes.
        let requeued = try queue.requeueInterruptedJobs()
        #expect(requeued == 1)
        let again = try queue.claim()
        #expect(again?.id == claimed?.id)
    }

    @Test("enqueueUnique does not duplicate a live job")
    func uniqueEnqueue() throws {
        let database = try makeDatabase()
        let queue = JobQueue(database: database)
        let first = try queue.enqueueUnique(type: .indexFile, payload: ["path": "/tmp/x"], priority: 0)
        let second = try queue.enqueueUnique(type: .indexFile, payload: ["path": "/tmp/x"], priority: 0)
        #expect(first == second)
        let counts = try queue.counts()
        #expect(counts.queued == 1)
    }

    @Test("Failing jobs retry then go dead instead of looping forever")
    func retryThenDead() throws {
        let database = try makeDatabase()
        let queue = JobQueue(database: database)
        let id = try queue.enqueue(type: .indexFile, payload: ["path": "/tmp/bad"], priority: 0)
        for _ in 0..<JobQueue.maxRetries {
            let job = try queue.claim()
            #expect(job != nil)
            try queue.fail(id)
        }
        let counts = try queue.counts()
        #expect(counts.dead == 1)
        #expect(counts.queued == 0)
    }
}

@Suite("Throttle evaluation")
struct ThrottleTests {
    private func probe(battery: Int? = nil, onBattery: Bool = false, lowPower: Bool = false, thermal: ProcessInfo.ThermalState = .nominal, lid: Bool = false, costly: Bool = false) -> ThrottleProbe {
        ThrottleProbe(
            readBatteryLevel: { battery },
            readOnBattery: { onBattery },
            readLowPowerMode: { lowPower },
            readThermalState: { thermal },
            readLidClosed: { lid },
            readNetworkCostly: { costly }
        )
    }

    @Test("Battery below 20 percent pauses indexing")
    func batteryLow() {
        #expect(probe(battery: 15, onBattery: true).evaluate().shouldPauseIndexing)
        #expect(!probe(battery: 50, onBattery: true).evaluate().shouldPauseIndexing)
        #expect(!probe(battery: 15, onBattery: false).evaluate().shouldPauseIndexing)
    }

    @Test("Low Power Mode, thermal pressure and lid-close each pause indexing")
    func pauseConditions() {
        #expect(probe(lowPower: true).evaluate().shouldPauseIndexing)
        #expect(probe(thermal: .serious).evaluate().shouldPauseIndexing)
        #expect(probe(thermal: .critical).evaluate().shouldPauseIndexing)
        #expect(!probe(thermal: .fair).evaluate().shouldPauseIndexing)
        #expect(probe(lid: true).evaluate().shouldPauseIndexing)
        #expect(!probe().evaluate().shouldPauseIndexing)
    }

    @Test("Costly network only pauses model work, never plain indexing")
    func costlyNetwork() {
        let state = probe(costly: true).evaluate()
        #expect(!state.shouldPauseIndexing)
        #expect(state.shouldPauseModelWork)
    }
}

@Suite("Exclusions")
struct ExclusionTests {
    @Test("Default rules exclude noisy directories at any depth")
    func defaults() {
        let rules = ExclusionRules.defaults
        #expect(rules.isExcluded(path: "/Users/x/repo/.git/config"))
        #expect(rules.isExcluded(path: "/Users/x/app/node_modules/left-pad/index.js"))
        #expect(rules.isExcluded(path: "/Users/x/proj/.build/debug/App"))
        #expect(rules.isExcluded(path: "/Users/x/Library/Caches/x"))
        #expect(!rules.isExcluded(path: "/Users/x/Documents/notes.txt"))
    }

    @Test("Bundle contents are never indexed")
    func bundles() {
        let rules = ExclusionRules.defaults
        #expect(rules.isExcluded(path: "/Applications/Safari.app/Contents/MacOS/Safari"))
    }

    @Test("User overrides round-trip through the settings table")
    func persistence() throws {
        let database = try BrainDatabase.inMemory()
        var rules = ExclusionRules.defaults
        rules.directoryNames.insert("big-data")
        try rules.save(to: database)
        let loaded = try ExclusionRules.load(from: database)
        #expect(loaded.isExcluded(path: "/x/big-data/file"))
        #expect(loaded.isExcluded(path: "/x/.git/y"))
    }
}

@Suite("Indexing coordinator")
struct IndexingCoordinatorTests {
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-m3-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Scan enqueues every file recency-first and skips excluded directories")
    func scanRoots() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        try "hello".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "ignored".write(to: root.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let database = try BrainDatabase.inMemory()
        let store = FileIdentityStore(database: database)
        let coordinator = IndexingCoordinator(database: database, identityStore: store, throttleProbe: .system(), exclusions: .defaults)
        let count = try coordinator.scanRoots([FolderWatcher.WatchRoot(id: "r", path: root.path)])
        #expect(count == 1)
    }

    @Test("Watcher events on changed files flag needs_reindex and enqueue jobs")
    func watcherEvents() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("doc.txt")
        try "one".write(to: file, atomically: true, encoding: .utf8)

        let database = try BrainDatabase.inMemory()
        let store = FileIdentityStore(database: database)
        _ = try store.registerFile(at: file)
        try "two".write(to: file, atomically: true, encoding: .utf8)

        let coordinator = IndexingCoordinator(database: database, identityStore: store, throttleProbe: .system(), exclusions: .defaults)
        try coordinator.handleWatcherEvents(paths: [file.path])
        let counts = try coordinator.queue.counts()
        #expect(counts.queued >= 1)
    }

    @Test("Deleted files enqueue removal jobs")
    func removalEvents() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("gone.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)

        let database = try BrainDatabase.inMemory()
        let store = FileIdentityStore(database: database)
        _ = try store.registerFile(at: file)
        try FileManager.default.removeItem(at: file)

        let coordinator = IndexingCoordinator(database: database, identityStore: store, throttleProbe: .system(), exclusions: .defaults)
        try coordinator.handleWatcherEvents(paths: [file.path])
        guard let job = try coordinator.queue.claim() else {
            Issue.record("expected a removal job")
            return
        }
        #expect(job.type == .removeFile)
    }
}

@Suite("Folder watcher")
struct FolderWatcherTests {
    @Test("Live FSEvents fire for a new file in a watched temp folder")
    func liveEvents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try BrainDatabase.inMemory()
        let events = LockedBox<[String]>([])
        let watcher = FolderWatcher(exclusions: .defaults, database: database) { paths in
            events.withLock { $0.append(contentsOf: paths) }
        }
        try watcher.start(roots: [FolderWatcher.WatchRoot(id: "r", path: root.path)], replaySinceStart: false)
        defer { watcher.stop() }

        // FSEvents needs a run-loop turn to arm before the write lands.
        Thread.sleep(forTimeInterval: 0.5)
        try "new".write(to: root.appendingPathComponent("created.txt"), atomically: true, encoding: .utf8)

        let deadline = Date().addingTimeInterval(8)
        var seen = false
        while Date() < deadline {
            if events.withLock({ $0.contains(where: { $0.contains("created.txt") }) }) {
                seen = true
                break
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        #expect(seen)
    }

    @Test("Events inside excluded directories never reach the handler")
    func excludedEvents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dowse-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try BrainDatabase.inMemory()
        let events = LockedBox<[String]>([])
        let watcher = FolderWatcher(exclusions: .defaults, database: database) { paths in
            events.withLock { $0.append(contentsOf: paths) }
        }
        try watcher.start(roots: [FolderWatcher.WatchRoot(id: "r", path: root.path)], replaySinceStart: false)
        defer { watcher.stop() }

        Thread.sleep(forTimeInterval: 0.5)
        try "x".write(to: root.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
        Thread.sleep(forTimeInterval: 3)
        let leaked = events.withLock { $0.filter { !$0.hasSuffix("/.git") } }
        #expect(leaked.isEmpty)
    }
}

/// Tiny shared lockbox for collecting callback results in tests.
final class LockedBox<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) {
        self.value = value
    }
    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
