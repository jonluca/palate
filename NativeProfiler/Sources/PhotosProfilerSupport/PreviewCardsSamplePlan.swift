import Foundation

struct PreviewCardsSamplePlan: Sendable {
  typealias Asset = ProfileAsset

  struct Card: Sendable {
    let assets: ArraySlice<Asset>
    var arity: Int { assets.count }
  }

  struct Assignment: Sendable {
    let assets: ArraySlice<Asset>
    let cards: [Card]
    let identifierDigest: String
    let orderedIdentifierDigest: String
    let imageCount: Int
    let videoCount: Int

    var arities: [Int] { cards.map(\.arity) }

    init(assets: ArraySlice<Asset>, arities: [Int]) {
      self.assets = assets
      var remaining = assets
      cards = arities.map { arity in
        defer { remaining.removeFirst(arity) }
        return Card(assets: remaining.prefix(arity))
      }
      let summary = Asset.summarize(assets)
      identifierDigest = summary.digest
      imageCount = summary.images
      videoCount = summary.videos
      var ordered = ThumbnailScrollOrderedIdentifierDigest()
      for asset in assets { ordered.add(asset.identifier) }
      orderedIdentifierDigest = ordered.signature
    }
  }

  struct Run: Sendable {
    let strategy: PreviewCardsBenchmarkStrategy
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

  var hasGloballyDisjointAssignments: Bool {
    var seen = Set<String>(minimumCapacity: sampledIdentifierCount)
    for run in runs {
      for asset in run.assignment.assets where !seen.insert(asset.identifier).inserted {
        return false
      }
    }
    return seen.count == sampledIdentifierCount
  }

  var isFullyCounterbalanced: Bool {
    struct Cell: Hashable {
      let arities: [Int]
      let recency: Int
      let execution: Int
    }
    return PreviewCardsBenchmarkStrategy.allCases.allSatisfy { strategy in
      var counts: [Cell: Int] = [:]
      for run in runs where run.strategy == strategy {
        let cell = Cell(arities: run.assignment.arities, recency: run.recencySlot, execution: run.executionPosition)
        counts[cell, default: 0] += 1
      }
      return counts.count == 12 && counts.values.allSatisfy { $0 == runs.count / 24 }
    }
  }

  init(assets: [Asset], visibleCardCount: Int, iterations: Int) throws {
    let required = try Self.requiredIdentifierCount(
      visibleCardCount: visibleCardCount,
      iterations: iterations
    )
    guard assets.count >= required else {
      throw PreviewCardsBenchmarkError.insufficientAssets(
        required: required,
        available: assets.count
      )
    }
    var remaining = assets.prefix(required)
    guard Set(remaining.lazy.map(\.identifier)).count == required else {
      throw PreviewCardsBenchmarkError.duplicateAssetIdentifier
    }

    let summary = Asset.summarize(remaining)
    sampledIdentifierCount = required
    sampledIdentifierDigest = summary.digest
    sampledImageCount = summary.images
    sampledVideoCount = summary.videos

    var runs: [Run] = []
    runs.reserveCapacity(iterations * 2)
    for index in 0..<iterations {
      let arities = Self.arities(visibleCardCount: visibleCardCount, rotation: index % 3)
      let count = arities.reduce(0, +)
      let first = Assignment(assets: remaining.prefix(count), arities: arities)
      remaining.removeFirst(count)
      let second = Assignment(assets: remaining.prefix(count), arities: arities)
      remaining.removeFirst(count)

      // Every four iterations, each strategy visits both recency slots in both positions.
      let baselineSlot = (index % 4) / 2
      for position in 0..<2 {
        let baseline = position == index % 2
        let slot = baseline ? baselineSlot : 1 - baselineSlot
        runs.append(Run(
          strategy: baseline ? .expoPhotoLibraryAssetLoaderPhotoKit : .photoAssetThumbnailStore,
          iteration: index + 1, recencySlot: slot, executionPosition: position,
          assignment: slot == 0 ? first : second))
      }
    }
    self.runs = runs
  }

  static func requiredIdentifierCount(visibleCardCount: Int, iterations: Int) throws -> Int {
    guard visibleCardCount > 0 else {
      throw PreviewCardsBenchmarkError.invalidVisibleCardCount
    }
    guard iterations > 0, iterations.isMultiple(of: 12) else {
      throw PreviewCardsBenchmarkError.iterationsMustBeMultipleOfTwelve
    }
    // Each card rotates through 1, 2 and 3 photos. Both strategies use each rotation.
    let assetsPerCard = 2 * PreviewCardsGeometry.supportedArities.reduce(0, +)
    let (cards, overflow) = visibleCardCount.multipliedReportingOverflow(by: iterations / 3)
    guard !overflow, cards <= Int.max / assetsPerCard else {
      throw PreviewCardsBenchmarkError.sampleSizeOverflow
    }
    return cards * assetsPerCard
  }

  static func arities(visibleCardCount: Int, rotation: Int) -> [Int] {
    (0..<visibleCardCount).map { index in
      PreviewCardsGeometry.supportedArities[
        (index + rotation) % PreviewCardsGeometry.supportedArities.count
      ]
    }
  }
}
