import Foundation
import CoreServices

/// FSEvents watcher over the folders the user granted. On launch it replays history
/// from the last stored event id, so anything changed while the app was closed is
/// caught and flagged `needs_reindex` (SPEC M2). Events map to job-queue entries;
/// the watcher itself never indexes.
///
/// All file access stays inside granted roots — tests only ever point it at temp dirs.
public final class FolderWatcher: @unchecked Sendable {
    public struct WatchRoot: Sendable {
        public let id: String
        public let path: String
        public init(id: String, path: String) {
            self.id = id
            self.path = path
        }
    }

    private let exclusions: ExclusionRules
    private let onEvents: @Sendable ([String]) -> Void
    private var stream: FSEventStreamRef?
    private var roots: [WatchRoot] = []
    private let settingsStore: SettingsStore

    public init(exclusions: ExclusionRules, database: BrainDatabase, onEvents: @escaping @Sendable ([String]) -> Void) {
        self.exclusions = exclusions
        self.settingsStore = SettingsStore(database: database)
        self.onEvents = onEvents
    }

    /// The newest event id we have consumed, persisted so a restart replays the gap.
    public var lastEventID: FSEventStreamEventId {
        get { settingsStore.lastEventID }
        set { settingsStore.lastEventID = newValue }
    }

    /// Starts watching. `sinceWhen` replays events after the stored id (or `.now` for a
    /// fresh start with no history — first indexing is the job queue's scan, not events).
    public func start(roots: [WatchRoot], replaySinceStart: Bool) throws {
        stop()
        self.roots = roots
        guard !roots.isEmpty else {
            return
        }
        let since: FSEventStreamEventId = replaySinceStart && lastEventID != 0 ? lastEventID : FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else {
                return
            }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let pathArray = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            var accepted: [String] = []
            var newest: FSEventStreamEventId = 0
            for index in 0..<count {
                let path = pathArray[index]
                if !watcher.exclusions.isExcluded(path: path) {
                    accepted.append(path)
                }
                newest = max(newest, ids[index])
            }
            if newest != 0 {
                watcher.lastEventID = newest
            }
            if !accepted.isEmpty {
                watcher.onEvents(accepted)
            }
        }
        let paths = roots.map(\.path) as CFArray
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, paths, since, 1.0,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        ) else {
            throw WatcherError.streamCreationFailed
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.global(qos: .utility))
        FSEventStreamStart(stream)
    }

    public func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
    }

    deinit {
        stop()
    }

    public enum WatcherError: Error {
        case streamCreationFailed
    }
}

/// Thin typed wrapper over the settings table for watcher state.
struct SettingsStore {
    let database: BrainDatabase

    var lastEventID: FSEventStreamEventId {
        get {
            guard let text = try? database.setting(forKey: "fsEventsLastEventId"), let value = UInt64(text) else {
                return 0
            }
            return FSEventStreamEventId(value)
        }
        nonmutating set {
            try? database.setSetting(String(newValue), forKey: "fsEventsLastEventId")
        }
    }
}
