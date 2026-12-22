import Foundation

/// Coordinates the indexing pipeline: initial recency-first scan of granted roots,
/// watcher events, the durable job queue and the throttle. The worker loop is
/// deliberately simple — one job at a time, re-evaluating the environment every
/// cycle, so a pause condition takes effect within seconds (well under 10 s).
///
/// Job handlers are registered per type so later milestone phases plug extraction
/// and embedding in without touching the loop.
public final class IndexingCoordinator: @unchecked Sendable {
    public struct Progress: Sendable, Equatable {
        public var queued = 0
        public var processing = 0
        public var done = 0
        public var dead = 0
        public var pauseReason: String?
        public var isPaused: Bool {
            pauseReason != nil
        }
    }

    let database: BrainDatabase
    let identityStore: FileIdentityStore
    private let jobQueue: JobQueue
    private let throttleProbe: ThrottleProbe
    private let exclusions: ExclusionRules

    private var handlers: [JobType: @Sendable (Job) async throws -> Void] = [:]
    private var workerTask: Task<Void, Never>?
    private let progressLock = NSLock()
    private var progressHandlers: [@Sendable (Progress) -> Void] = []

    public init(database: BrainDatabase, identityStore: FileIdentityStore, throttleProbe: ThrottleProbe, exclusions: ExclusionRules) {
        self.database = database
        self.identityStore = identityStore
        self.jobQueue = JobQueue(database: database)
        self.throttleProbe = throttleProbe
        self.exclusions = exclusions
    }

    public var queue: JobQueue {
        jobQueue
    }

    public func registerHandler(_ type: JobType, handler: @escaping @Sendable (Job) async throws -> Void) {
        handlers[type] = handler
    }

    public func onProgress(_ handler: @escaping @Sendable (Progress) -> Void) {
        progressLock.lock()
        progressHandlers.append(handler)
        progressLock.unlock()
    }

    // MARK: - Scanning

    /// Enqueue index jobs for every non-excluded file under the roots, recency-first.
    /// Files unseen for 30 days+ still index, just after the recent ones. Returns the
    /// number of jobs enqueued. Runs synchronously — call it off the main thread.
    @discardableResult
    public func scanRoots(_ roots: [FolderWatcher.WatchRoot]) throws -> Int {
        var enqueued = 0
        let now = Date().timeIntervalSince1970
        let fm = FileManager.default

        // Pass 1 (instant, shallow-first): register real top-level & depth-1 files
        // across EVERY root first — including iCloud dataless placeholders — so
        // urgent personal docs (1Password, GST returns, passports, receipts) become
        // searchable in < 1 second instead of waiting behind deep project folders.
        var pass1URLs: [URL] = []
        for root in roots {
            let rootURL = URL(fileURLWithPath: root.path, isDirectory: true)
            guard let topItems = try? fm.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for item in topItems {
                if exclusions.isExcluded(path: item.path) { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                if !isDir {
                    pass1URLs.append(item)
                } else {
                    // One level deep covers Documents/Taxes, Downloads/Receipts, etc.
                    if let children = try? fm.contentsOfDirectory(
                        at: item,
                        includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        for child in children where !exclusions.isExcluded(path: child.path) {
                            if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
                                pass1URLs.append(child)
                            }
                        }
                    }
                }
            }
        }
        if !pass1URLs.isEmpty {
            _ = try? identityStore.registerFiles(at: pass1URLs)
            enqueued += pass1URLs.count
        }

        // Pass 2 (full depth, priority-tiered): enqueue extraction jobs.
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: root.path),
                includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for case let url as URL in enumerator {
                let path = url.path
                if exclusions.isExcluded(path: path) {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    continue
                }
                // iCloud Drive dataless placeholders: register filename/path metadata
                // immediately so they stay searchable, without triggering any byte download.
                if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
                   status == .notDownloaded {
                    _ = try? identityStore.registerFile(at: url)
                    enqueued += 1
                    continue
                }
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? now
                _ = try jobQueue.enqueueUnique(
                    type: .indexFile,
                    payload: ["path": path, "rootID": root.id],
                    priority: IndexingPriority.jobPriority(forPath: path, modifiedAt: modified, now: now)
                )
                enqueued += 1
            }
        }
        return enqueued
    }

    /// Watcher events: paths that changed while the app was running or during the
    /// replay gap. Each existing record is flagged needs_reindex when its content
    /// actually changed, then re-queued recency-first.
    public func handleWatcherEvents(paths: [String]) throws {
        let now = Date().timeIntervalSince1970
        for path in paths {
            if exclusions.isExcluded(path: path) {
                continue
            }
            let url = URL(fileURLWithPath: path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                // Gone from disk: removal handling lands with extraction (chunks must go too).
                if let record = try identityStore.markMissing(at: url) {
                    _ = try jobQueue.enqueueUnique(type: .removeFile, payload: ["fileID": record.id, "path": path], priority: 0)
                }
                continue
            }
            if isDirectory.boolValue {
                continue
            }
            _ = try identityStore.flagNeedsReindexIfChanged(at: url)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? now
            _ = try jobQueue.enqueueUnique(
                type: .indexFile,
                payload: ["path": path],
                priority: JobQueue.priority(forModifiedAt: modified, now: now)
            )
        }
    }

    // MARK: - Worker loop

    /// Starts the background worker. Idempotent.
    public func start() {
        guard workerTask == nil else {
            return
        }
        workerTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else {
                return
            }
            // Crash recovery first: anything claimed-but-unfinished requeues.
            _ = try? self.jobQueue.requeueInterruptedJobs()
            while !Task.isCancelled {
                let throttle = self.throttleProbe.evaluate()
                if throttle.shouldPauseIndexing {
                    await self.emitProgress(pauseReason: throttle.pauseReason)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                do {
                    guard let job = try self.jobQueue.claim() else {
                        await self.emitProgress(pauseReason: nil)
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        continue
                    }
                    await self.emitProgress(pauseReason: nil)
                    do {
                        try await self.execute(job)
                        try self.jobQueue.complete(job.id)
                    } catch {
                        try self.jobQueue.fail(job.id)
                    }
                } catch {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }

    public func stop() {
        workerTask?.cancel()
        workerTask = nil
    }

    /// The built-in indexFile handler: register identity, then chain extraction.
    /// Later phases register handlers for extractAndChunk / embedChunks / removeFile;
    /// an unhandled type completes without error so the queue never stalls.
    private func execute(_ job: Job) async throws {
        if let handler = handlers[job.type] {
            try await handler(job)
            return
        }
        if job.type == .indexFile, let path = job.payload["path"] {
            // Default chain step: identify, then extraction picks it up. The payload
            // gains the stable fileID so later steps never re-stat identity.
            let record = try identityStore.registerFile(at: URL(fileURLWithPath: path))
            _ = try jobQueue.enqueueUnique(type: .extractAndChunk, payload: ["fileID": record.id, "path": path], priority: job.priority)
        }
        if job.type == .removeFile, let fileID = job.payload["fileID"] {
            // Chunk rows cascade through the foreign key, so content and name
            // disappear from search together.
            try database.write { db in
                try db.execute(literal: "DELETE FROM files WHERE id = \(fileID)")
            }
        }
    }

    private func emitProgress(pauseReason: String?) async {
        guard let counts = try? jobQueue.counts() else {
            return
        }
        let progress = Progress(queued: counts.queued, processing: counts.processing, done: counts.done, dead: counts.dead, pauseReason: pauseReason)
        for handler in snapshotProgressHandlers() {
            handler(progress)
        }
    }

    /// NSLock is unavailable directly in async contexts; the copy happens in a
    /// synchronous helper instead.
    private nonisolated func snapshotProgressHandlers() -> [@Sendable (Progress) -> Void] {
        progressLock.lock()
        defer { progressLock.unlock() }
        return progressHandlers
    }
}
