import Foundation
import Testing
@testable import Engine

@Suite("Vector distance probe")
struct VectorDistanceProbeTests {
    @Test("Distance separation between token-sharing and disjoint texts in the fixture embedder")
    func distanceSeparation() async throws {
        let provider = DeterministicEmbeddingProvider()
        let vectors = try await provider.embed(texts: [
            "zebrafinch aviary nestling token42",
            "the zebrafinch aviary nestling token42 matters here. the report covers scheduling details.",
            "completely unrelated pottery kiln glaze stoneware content"
        ])
        func l2(_ a: [Int8], _ b: [Int8]) -> Double {
            var sum = 0.0
            for index in 0..<512 {
                let diff = Double(Int(a[index]) - Int(b[index]))
                sum += diff * diff
            }
            return sum.squareRoot()
        }
        let sharing = l2(vectors[0], vectors[1])
        let disjoint = l2(vectors[0], vectors[2])
        print("distance-probe sharing=\(sharing) disjoint=\(disjoint) ratio=\(sharing / disjoint)")
        #expect(sharing < disjoint * 0.8)
    }
}
