import Foundation

/// What the inference service can do right now. Tiers are additive: Tier 0 (Apple
/// Foundation Models) handles Ask/Do language tasks when the OS provides it, Tier 1
/// (EmbeddingGemma) handles embeddings, Tier 2 is the optional fallback LLM. Absence
/// of a tier never breaks anything — callers degrade to lexical search and the Ask
/// pane shows its install prompt.
public enum InferenceCapability: String, Sendable {
    case embeddings
    case answering
    case planParsing
}

public struct InferenceStatus: Sendable, Equatable {
    public var embeddingsAvailable: Bool
    public var answeringAvailable: Bool
    public var planParsingAvailable: Bool
    public var answeringTier: String?
    public var embeddingModelInstalled: Bool

    public static let lexicalOnly = InferenceStatus(
        embeddingsAvailable: false,
        answeringAvailable: false,
        planParsingAvailable: false,
        answeringTier: nil,
        embeddingModelInstalled: false
    )
}

/// Detects which tiers the current machine supports. Runtime-checked, never assumed:
/// Apple Intelligence can be off, the chip can be wrong, the model file can be missing.
public struct TierDetection: Sendable {
    public var isAppleIntelligenceAvailable: @Sendable () -> Bool
    public var isEmbeddingModelInstalled: @Sendable () -> Bool
    public var isFallbackLLMInstalled: @Sendable () -> Bool

    public init(
        isAppleIntelligenceAvailable: @escaping @Sendable () -> Bool,
        isEmbeddingModelInstalled: @escaping @Sendable () -> Bool,
        isFallbackLLMInstalled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.isAppleIntelligenceAvailable = isAppleIntelligenceAvailable
        self.isEmbeddingModelInstalled = isEmbeddingModelInstalled
        self.isFallbackLLMInstalled = isFallbackLLMInstalled
    }

    public func status() -> InferenceStatus {
        let tier0 = isAppleIntelligenceAvailable()
        let tier1 = isEmbeddingModelInstalled()
        let tier2 = isFallbackLLMInstalled()
        return InferenceStatus(
            embeddingsAvailable: tier1,
            answeringAvailable: tier0 || tier2,
            planParsingAvailable: tier0 || tier2,
            answeringTier: tier0 ? "apple-foundation-models" : (tier2 ? "fallback-gguf" : nil),
            embeddingModelInstalled: tier1
        )
    }
}

/// The lifecycle heart of the inference service: models load on first use, unload
/// after 120 s idle, and pre-warm when the Command Bar opens so the first embedding
/// doesn't pay model-load latency inside the 35 ms search budget. All model memory
/// lives behind this type so the unload guarantee is enforceable in one place.
///
/// The runtime is engine-agnostic: the heavy lifting (llama.cpp context, Metal
/// buffers) belongs to whichever provider is installed, and the runtime only owns
/// *when* providers exist. Provider factories are closures so tests substitute fakes.
public final class InferenceRuntime: @unchecked Sendable {
    public private(set) var isLoaded = false
    public private(set) var lastUsedAt: Date?
    /// Idle seconds before unload. Production default 120 per SPEC; tests shorten it.
    public var idleTimeout: TimeInterval
    private let loadEngine: @Sendable () -> Void
    private let unloadEngine: @Sendable () -> Void
    private var unloadTask: Task<Void, Never>?
    private let lock = NSLock()
    private let now: @Sendable () -> Date

    public init(
        idleTimeout: TimeInterval = 120,
        now: @escaping @Sendable () -> Date = { Date() },
        loadEngine: @escaping @Sendable () -> Void = {},
        unloadEngine: @escaping @Sendable () -> Void = {}
    ) {
        self.idleTimeout = idleTimeout
        self.now = now
        self.loadEngine = loadEngine
        self.unloadEngine = unloadEngine
    }

    /// Pre-warm on ⌥Space: loads the engine if cold and resets the idle clock.
    /// Cheap when warm — this is on the Command Bar's critical path.
    public func preWarm() {
        touch()
    }

    /// Every inference touch funnels here: load-if-needed plus idle-clock reset.
    public func touch() {
        lock.lock()
        let wasLoaded = isLoaded
        isLoaded = true
        lastUsedAt = now()
        lock.unlock()
        if !wasLoaded {
            loadEngine()
        }
        scheduleUnload()
    }

    /// Unloads immediately regardless of the idle clock (memory pressure, app quit).
    public func unloadNow() {
        unloadTask?.cancel()
        unloadTask = nil
        lock.lock()
        let wasLoaded = isLoaded
        isLoaded = false
        lock.unlock()
        if wasLoaded {
            unloadEngine()
        }
    }

    /// NSLock is unavailable directly in async contexts; the copy happens here.
    private nonisolated func idleSnapshot() -> (TimeInterval, Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (now().timeIntervalSince(lastUsedAt ?? .distantPast), isLoaded)
    }

    private func scheduleUnload() {
        unloadTask?.cancel()
        let timeout = idleTimeout
        unloadTask = Task.detached { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self else {
                return
            }
            let (idleFor, stillLoaded) = self.idleSnapshot()
            // A touch during the sleep rescheduled its own task; only unload when the
            // full idle window really elapsed.
            if stillLoaded && idleFor >= timeout {
                self.unloadNow()
            }
        }
    }
}
