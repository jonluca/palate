import BatchAssetInfoCore

enum VisionOutcomeParityValidator {
  struct Accumulator {
    private(set) var mismatchCount = 0
    private(set) var comparedAssetCount = 0
    private(set) var comparisonRuns = 0

    mutating func compare(
      baseline: [PhotoAssetClassificationOutcome],
      pipeline: [PhotoAssetClassificationOutcome]
    ) {
      comparedAssetCount += min(baseline.count, pipeline.count)
      mismatchCount += abs(baseline.count - pipeline.count)
      for (first, second) in zip(baseline, pipeline) where !exactlyEqual(first, second) {
        mismatchCount += 1
      }
      comparisonRuns += 1
    }

    var validation: ProfilerReport.Vision.Validation {
      ProfilerReport.Vision.Validation(
        exactOutcomeParity: mismatchCount == 0,
        mismatchCount: mismatchCount,
        comparedAssetCount: comparedAssetCount,
        comparisonRuns: comparisonRuns
      )
    }
  }

  static func validate(
    baseline: [PhotoAssetClassificationOutcome],
    pipeline: [PhotoAssetClassificationOutcome]
  ) -> ProfilerReport.Vision.Validation {
    var accumulator = Accumulator()
    accumulator.compare(baseline: baseline, pipeline: pipeline)
    return accumulator.validation
  }

  private static func exactlyEqual(
    _ baseline: PhotoAssetClassificationOutcome,
    _ pipeline: PhotoAssetClassificationOutcome
  ) -> Bool {
    guard baseline.assetId.utf8.elementsEqual(pipeline.assetId.utf8) else {
      return false
    }
    switch (baseline, pipeline) {
    case (.failure(_, let firstMessage), .failure(_, let secondMessage)):
      return firstMessage.utf8.elementsEqual(secondMessage.utf8)
    case (.success(let first), .success(let second)):
      guard first.labels.count == second.labels.count else {
        return false
      }
      return zip(first.labels, second.labels).allSatisfy { firstLabel, secondLabel in
        firstLabel.identifier.utf8.elementsEqual(secondLabel.identifier.utf8)
          && firstLabel.confidence.bitPattern == secondLabel.confidence.bitPattern
      }
    default:
      return false
    }
  }
}
