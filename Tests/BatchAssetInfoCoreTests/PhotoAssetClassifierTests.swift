import Testing
import Vision

@testable import BatchAssetInfoCore

@Suite("Photo classifier")
struct PhotoAssetClassifierTests {
  @Test("Filtering keeps Vision's order, includes exact threshold matches and limits qualifying labels")
  func labels() throws {
    let scores: [Float] = [0.2, 0.3, 0.1, 0.9, 0.8]
    let observations = scores.map { score in
      let observation = Observation()
      observation.score = score
      return observation
    }

    for limit in [0, 1, 2, 50] {
      let options = try PhotoAssetClassificationOptions(confidenceThreshold: 0.3, maximumLabelCount: limit)
      let result = PhotoAssetClassifier.labels(from: observations, options: options)
      let expected = Array(scores.filter { $0 >= 0.3 }.prefix(limit))
      #expect(result.map(\.confidence) == expected)
      #expect(result.map(\.identifier) == expected.map { String($0) })
    }
  }

  private final class Observation: VNClassificationObservation {
    var score: Float = 0
    override var confidence: VNConfidence { score }
    override var identifier: String { String(score) }
  }
}
