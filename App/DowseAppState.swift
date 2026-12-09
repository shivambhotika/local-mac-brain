import SwiftUI
import Engine
import AppUI
import DesignSystem

/// Shared app state: owns the engine objects and bridges them to the UI.
/// Everything is local: the database lives in Application Support, the network
/// gate enforces the persisted kill switch from the settings table.
@MainActor
public final class DowseAppState: ObservableObject {
    @Published var query = ""
    @Published var selection = 0
    @Published var results: [FileSearchResult] = []
    @Published var statusText = "0 files"
    @Published var searchableCount = 0
    @Published var networkEnabled = true {
        didSet {
            Task {
                await networkGate?.setNetworkAccessEnabled(networkEnabled)
            }
        }
    }
    @Published var networkLog: [NetworkEvent] = []

    public let database: BrainDatabase
    public let ledger: ActionLedger
    let searchEngine: SearchEngine
    let hybridSearch: HybridSearch
    let coordinator: IndexingCoordinator
    let embeddings: any EmbeddingProvider
    var networkGate: NetworkGate?
    @Published var hybridResults: [HybridSearch.Result] = []

    /// - Parameter storageRoot: where the database and snapshots live. Pass a temporary
    ///   folder in fixture capture mode so real user data is never touched.
    public init(storageRoot: URL? = nil) throws {
        let folder: URL
        if let storageRoot {
            folder = storageRoot
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            folder = support.appendingPathComponent("Dowse", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = try BrainDatabase(path: folder.appendingPathComponent("dowse.sqlite").path)
        self.database = database
        self.ledger = ActionLedger(database: database, snapshotRoot: folder.appendingPathComponent("snapshots", isDirectory: true))
        self.searchEngine = SearchEngine(database: database)
        // The deterministic provider stands in until the XPC inference service ships
        // its EmbeddingGemma adapter — same protocol, honest degradation: with no
        // vectors embedded, hybrid search is lexical-only anyway.
        let embeddings = DeterministicEmbeddingProvider()
        self.embeddings = embeddings
        self.hybridSearch = HybridSearch(database: database, embeddings: embeddings)
        let identityStore = FileIdentityStore(database: database)
        let coordinator = IndexingCoordinator(database: database, identityStore: identityStore, throttleProbe: .system(), exclusions: .defaults)
        coordinator.installExtractionPipeline()
        coordinator.installEmbeddingPipeline(embeddings: embeddings)
        self.coordinator = coordinator

        let persistedEnabled = (try? database.setting(forKey: "networkAccessEnabled")).flatMap { $0 == "1" } ?? true
        let gate = NetworkGate(
            networkAccessEnabled: persistedEnabled,
            eventSink: DatabaseNetworkEventSink(database: database),
            persistState: { enabled in
                try? database.setSetting(enabled ? "1" : "0", forKey: "networkAccessEnabled")
            }
        )
        self.networkGate = gate
        self.networkEnabled = persistedEnabled
        coordinator.start()
        refreshStatus()
    }

    /// Scan or re-scan granted roots. No-ops cleanly when nothing is granted yet.
    public func scanRoots(_ roots: [FolderWatcher.WatchRoot]) {
        Task.detached(priority: .utility) { [coordinator] in
            _ = try? coordinator.scanRoots(roots)
        }
    }

    public func refreshStatus() {
        searchableCount = (try? searchEngine.searchableFileCount()) ?? 0
        statusText = "\(DesignSystem.countString(searchableCount, singular: "file")) · offline"
    }

    /// Per-keystroke search: hybrid over chunks when the index has content, lexical
    /// file-name search always (cold-start exact matches must appear even mid-indexing).
    /// Errors leave the previous results in place — rows never jump.
    public func search() {
        guard !query.isEmpty, !query.hasPrefix("?"), !query.hasPrefix(">") else {
            results = []
            hybridResults = []
            return
        }
        results = (try? searchEngine.search(query: query, limit: 24)) ?? results
        let currentQuery = query
        Task {
            if let hybrid = try? await hybridSearch.search(query: currentQuery, limit: 12).results, !hybrid.isEmpty, currentQuery == query {
                await MainActor.run {
                    if query == currentQuery {
                        hybridResults = hybrid
                    }
                }
            } else if currentQuery == query {
                await MainActor.run {
                    if query == currentQuery {
                        hybridResults = []
                    }
                }
            }
        }
    }

    /// What the `?` pane should show right now. The install prompt is a first-class
    /// state, not an error — SPEC: everything works lexically without models.
    public var askDegradedMessage: String? {
        "Install the search model to ask questions"
    }

    /// `>` plans need a language model for parsing; neither tier ships in this build.
    public var doDegradedMessage: String? {
        "Install the search model to run chores"
    }

    public func loadNetworkLog() {
        networkLog = ((try? database.recentNetworkEvents(limit: 100)) ?? []).reversed()
    }
}

/// Writes NetworkGate audit events into the settings-table-backed network_events log,
/// which Settings → Network reads back.
public final class DatabaseNetworkEventSink: NetworkEventSink, @unchecked Sendable {
    private let database: BrainDatabase

    public init(database: BrainDatabase) {
        self.database = database
    }

    public func record(_ event: NetworkEvent) {
        try? database.recordNetworkEvent(event)
    }
}
