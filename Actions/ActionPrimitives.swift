import Foundation
import Engine

public struct ChorePlanner: Sendable {
    public init() {}

    public func makeMovePlan(sources: [URL], destinationDirectory: URL) -> [MovePlan] {
        sources.map { source in
            MovePlan(
                source: source,
                destination: destinationDirectory.appendingPathComponent(source.lastPathComponent)
            )
        }
    }
}
