import Foundation

struct ThumbnailScrollSamplePlan: Sendable {
  typealias Asset = ProfileAsset

  struct Assignment: Sendable {
    let assets: ArraySlice<Asset>
    let columnCount: Int
    let visibleRowCount: Int
    let aheadRowCount: Int
    let behindRowCount: Int
    let flingTransitionCount: Int
    let identifierDigest: String
    let imageCount: Int
    let videoCount: Int

    var currentVisibleAssets: [Asset] {
      visibleAssets(at: 0)
    }

    var nextVisibleAssets: [Asset] {
      visibleAssets(at: flingTransitionCount)
    }

    func visibleAssets(at transition: Int) -> [Asset] {
      let firstRow = behindRowCount + transition * visibleRowCount
      return Array(assets(inRows: firstRow..<(firstRow + visibleRowCount)))
    }

    func candidateAssets(
      for arm: ThumbnailScrollBenchmarkArm,
      at transition: Int
    ) -> [Asset] {
      guard arm != .control else { return [] }
      let first = behindRowCount + transition * visibleRowCount
      let end = first + visibleRowCount
      let ahead = assets(inRows: end..<(end + aheadRowCount))
      if arm == .futureOnly { return Array(ahead) }

      var result: [Asset] = []
      result.reserveCapacity((visibleRowCount + aheadRowCount + behindRowCount) * columnCount)
      let visible = assets(inRows: first..<end)
      if arm == .currentVisibleFirst { result.append(contentsOf: visible) }
      result.append(contentsOf: ahead)
      for row in ((first - behindRowCount)..<first).reversed() {
        result.append(contentsOf: assets(inRows: row..<(row + 1)))
      }
      if arm == .aheadBehindFirst { result.append(contentsOf: visible) }
      return result
    }

    private func assets(inRows rows: Range<Int>) -> ArraySlice<Asset> {
      let start = assets.startIndex
      return assets[(start + rows.lowerBound * columnCount)..<(start + rows.upperBound * columnCount)]
    }
  }

  struct Run: Sendable {
    let arm: ThumbnailScrollBenchmarkArm
    let iteration: Int
    let recencySlot: Int
    let executionPosition: Int
    let assignment: Assignment
  }

  let runs: [Run]
  let sampledIdentifierCount: Int
  let sampledIdentifierDigest: String
  let sampledImageCount: Int
  let sampledVideoCount: Int
  let assetsPerAssignment: Int

  init(
    assets: [Asset],
    columnCount: Int,
    visibleRowCount: Int,
    aheadRowCount: Int,
    behindRowCount: Int,
    flingTransitionCount: Int,
    iterations: Int
  ) throws {
    let required = try Self.requiredIdentifierCount(
      columnCount: columnCount,
      visibleRowCount: visibleRowCount,
      aheadRowCount: aheadRowCount,
      behindRowCount: behindRowCount,
      flingTransitionCount: flingTransitionCount,
      iterations: iterations
    )
    guard assets.count >= required else {
      throw ThumbnailScrollBenchmarkError.insufficientAssets(
        required: required,
        available: assets.count
      )
    }

    let sampledAssets = assets.prefix(required)
    guard Set(sampledAssets.lazy.map(\.identifier)).count == required else {
      throw ThumbnailScrollBenchmarkError.duplicateAssetIdentifier
    }
    let summary = Asset.summarize(sampledAssets)
    sampledIdentifierCount = required
    sampledIdentifierDigest = summary.digest
    sampledImageCount = summary.images
    sampledVideoCount = summary.videos
    assetsPerAssignment = required / iterations / ThumbnailScrollBenchmarkArm.allCases.count

    let recencyOrders: [[ThumbnailScrollBenchmarkArm]] = [
      [.control, .currentVisibleFirst, .aheadBehindFirst, .futureOnly],
      [.futureOnly, .control, .currentVisibleFirst, .aheadBehindFirst],
      [.aheadBehindFirst, .futureOnly, .control, .currentVisibleFirst],
      [.currentVisibleFirst, .aheadBehindFirst, .futureOnly, .control],
    ]
    let executionOrders: [[ThumbnailScrollBenchmarkArm]] = [
      [.control, .currentVisibleFirst, .aheadBehindFirst, .futureOnly],
      [.currentVisibleFirst, .futureOnly, .control, .aheadBehindFirst],
      [.aheadBehindFirst, .control, .futureOnly, .currentVisibleFirst],
      [.futureOnly, .aheadBehindFirst, .currentVisibleFirst, .control],
    ]

    var runs: [Run] = []
    runs.reserveCapacity(iterations * ThumbnailScrollBenchmarkArm.allCases.count)
    for index in 0..<iterations {
      let recency = recencyOrders[index % recencyOrders.count]
      let execution = executionOrders[index % executionOrders.count]
      for (position, arm) in execution.enumerated() {
        guard let slot = recency.firstIndex(of: arm) else {
          preconditionFailure("Every benchmark arm must have one recency assignment")
        }
        let start = (index * recency.count + slot) * assetsPerAssignment
        let sample = sampledAssets[start..<(start + assetsPerAssignment)]
        let summary = Asset.summarize(sample)
        let assignment = Assignment(
          assets: sample, columnCount: columnCount, visibleRowCount: visibleRowCount,
          aheadRowCount: aheadRowCount, behindRowCount: behindRowCount,
          flingTransitionCount: flingTransitionCount, identifierDigest: summary.digest,
          imageCount: summary.images, videoCount: summary.videos)
        runs.append(Run(
          arm: arm, iteration: index + 1, recencySlot: slot, executionPosition: position,
          assignment: assignment))
      }
    }
    self.runs = runs
  }

  static func requiredIdentifierCount(
    columnCount: Int,
    visibleRowCount: Int,
    aheadRowCount: Int,
    behindRowCount: Int,
    flingTransitionCount: Int,
    iterations: Int
  ) throws -> Int {
    guard columnCount > 0, visibleRowCount > 0, aheadRowCount > 0, behindRowCount > 0,
      flingTransitionCount > 0
    else {
      throw ThumbnailScrollBenchmarkError.invalidGrid
    }
    guard iterations > 0, iterations.isMultiple(of: ThumbnailScrollBenchmarkArm.allCases.count)
    else {
      throw ThumbnailScrollBenchmarkError.iterationsMustBeMultipleOfFour
    }

    let windows = try added(flingTransitionCount, 1)
    let visibleRows = try multiplied(visibleRowCount, windows)
    let rows = try added(try added(behindRowCount, visibleRows), aheadRowCount)
    let perArm = try multiplied(rows, columnCount)
    return try multiplied(try multiplied(perArm, ThumbnailScrollBenchmarkArm.allCases.count), iterations)
  }

  private static func added(_ left: Int, _ right: Int) throws -> Int {
    let result = left.addingReportingOverflow(right)
    guard !result.overflow else {
      throw ThumbnailScrollBenchmarkError.sampleSizeOverflow
    }
    return result.partialValue
  }

  private static func multiplied(_ left: Int, _ right: Int) throws -> Int {
    let result = left.multipliedReportingOverflow(by: right)
    guard !result.overflow else {
      throw ThumbnailScrollBenchmarkError.sampleSizeOverflow
    }
    return result.partialValue
  }
}
