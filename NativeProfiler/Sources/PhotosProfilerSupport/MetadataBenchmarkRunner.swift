import BatchAssetInfoCore
import Foundation
@preconcurrency import Photos

public final class MetadataBenchmarkRunner {
  private let session: PhotoAssetScanSession
  private let sessionSetupMilliseconds: Double

  public init() throws {
    let start = DispatchTime.now().uptimeNanoseconds
    session = try PhotoAssetScanSession()
    sessionSetupMilliseconds = Self.elapsedMilliseconds(since: start)
  }

  public func run(arguments: ProfilerArguments) throws
    -> (report: MetadataBenchmarkReport, assetIdentifiers: [String])
  {
    let count = min(arguments.maximumAssetCount ?? session.totalCount, session.totalCount)
    let firstBatch = arguments.batchSizes[0]
    let cold = try measureRetained(batchSize: firstBatch, assetLimit: count, iteration: 0, capture: true)
    var strategies: [MetadataBenchmarkReport.Strategy] = []
    var validations: [MetadataBenchmarkReport.Validation] = []

    for size in arguments.batchSizes {
      var retained: [MetadataBenchmarkReport.Measurement] = []
      var refetched: [MetadataBenchmarkReport.Measurement] = []
      for index in 0..<(arguments.warmupIterations + arguments.iterations) {
        try Task.checkCancellation()
        let iteration = index + 1 - arguments.warmupIterations
        func snapshot() throws -> MetadataBenchmarkReport.Measurement {
          try measureRetained(batchSize: size, assetLimit: count, iteration: iteration).measurement
        }
        func refetch() throws -> MetadataBenchmarkReport.Measurement {
          try measureRefetch(identifiers: cold.identifiers, batchSize: size, iteration: iteration)
        }

        // Alternate the first arm, including warmups, to reduce PhotoKit cache bias.
        let first = try index.isMultiple(of: 2) ? snapshot() : refetch()
        let second = try index.isMultiple(of: 2) ? refetch() : snapshot()
        let (snapshotResult, refetchResult) = index.isMultiple(of: 2) ? (first, second) : (second, first)
        try validate(snapshotResult, against: cold.measurement, batchSize: size, strategy: "retainedFetchResult")
        try validate(refetchResult, against: cold.measurement, batchSize: size, strategy: "repeatedIdentifierRefetch")
        if iteration > 0 {
          retained.append(snapshotResult)
          refetched.append(refetchResult)
        }
      }

      let snapshot = Self.strategy(name: "retainedFetchResult", batchSize: size, measurements: retained)
      let refetch = Self.strategy(name: "repeatedIdentifierRefetch", batchSize: size, measurements: refetched)
      strategies.append(contentsOf: [snapshot, refetch])
      let baseline = refetch.summary.medianMilliseconds
      let candidate = snapshot.summary.medianMilliseconds
      validations.append(.init(
        batchSize: size,
        retainedAssetCount: retained[0].assetCount,
        refetchedAssetCount: refetched[0].assetCount,
        retainedIdentifierDigest: retained[0].identifierDigest,
        refetchedIdentifierDigest: refetched[0].identifierDigest,
        countsMatch: retained[0].assetCount == refetched[0].assetCount,
        identifierDigestsMatch: retained[0].identifierDigest == refetched[0].identifierDigest,
        retainedMedianMilliseconds: candidate,
        refetchedMedianMilliseconds: baseline,
        retainedSpeedupVersusRefetch: candidate > 0 ? baseline / candidate : 0))
    }

    let report = MetadataBenchmarkReport(
      sessionSetupMilliseconds: sessionSetupMilliseconds,
      snapshotAssetCount: session.totalCount,
      profiledAssetCount: count,
      canonicalIdentifierDigest: cold.measurement.identifierDigest,
      coldRetainedPass: Self.strategy(
        name: "coldRetainedFetchResult", batchSize: firstBatch, measurements: [cold.measurement]),
      strategies: strategies,
      validations: validations)
    return (report, cold.identifiers)
  }

  private func measureRetained(
    batchSize: Int, assetLimit: Int, iteration: Int, capture: Bool = false
  ) throws -> (measurement: MetadataBenchmarkReport.Measurement, identifiers: [String]) {
    let start = DispatchTime.now().uptimeNanoseconds
    var identifiers: [String] = []
    if capture { identifiers.reserveCapacity(assetLimit) }
    var digest = StableIdentifierDigest()
    var offset = 0

    while digest.count < assetLimit {
      let page = try session.page(offset: offset, limit: min(batchSize, assetLimit - digest.count))
      guard !page.assets.isEmpty else {
        throw MetadataBenchmarkError.emptyPageBeforeEnd(offset: offset, totalCount: assetLimit)
      }
      for asset in page.assets {
        if capture { identifiers.append(asset.id) }
        digest.add(asset.id)
      }
      if digest.count < assetLimit {
        offset = try nextOffset(from: page.nextOffset, currentOffset: offset, totalCount: assetLimit)
      }
    }

    return (.init(
      iteration: iteration, elapsedMilliseconds: Self.elapsedMilliseconds(since: start),
      assetCount: digest.count, identifierDigest: digest.signature), identifiers)
  }

  private func measureRefetch(
    identifiers: [String],
    batchSize: Int,
    iteration: Int
  ) throws -> MetadataBenchmarkReport.Measurement {
    let start = DispatchTime.now().uptimeNanoseconds
    var digest = StableIdentifierDigest()

    for batchStart in stride(from: 0, to: identifiers.count, by: batchSize) {
      let batchEnd = min(batchStart + batchSize, identifiers.count)
      let batch = Array(identifiers[batchStart..<batchEnd])

      try autoreleasepool {
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: batch, options: nil)
        for index in 0..<fetched.count {
          try Task.checkCancellation()
          let record = try PhotoAssetScanRecord(asset: fetched.object(at: index))
          digest.add(record.id)
        }
      }
    }

    return MetadataBenchmarkReport.Measurement(
      iteration: iteration,
      elapsedMilliseconds: Self.elapsedMilliseconds(since: start),
      assetCount: digest.count,
      identifierDigest: digest.signature
    )
  }

  private func nextOffset(from nextOffset: Int?, currentOffset: Int, totalCount: Int) throws -> Int {
    guard let nextOffset else {
      throw MetadataBenchmarkError.missingNextOffset(offset: currentOffset, totalCount: totalCount)
    }
    guard nextOffset > currentOffset else {
      throw MetadataBenchmarkError.nonAdvancingPage(offset: currentOffset, nextOffset: nextOffset)
    }
    return nextOffset
  }

  private func validate(
    _ measurement: MetadataBenchmarkReport.Measurement,
    against expected: MetadataBenchmarkReport.Measurement,
    batchSize: Int,
    strategy: String
  ) throws {
    guard measurement.assetCount == expected.assetCount,
      measurement.identifierDigest == expected.identifierDigest else {
      throw MetadataBenchmarkError.validationFailed(
        batchSize: batchSize, strategy: strategy,
        expected: "\(expected.assetCount)/\(expected.identifierDigest)",
        actual: "\(measurement.assetCount)/\(measurement.identifierDigest)")
    }
  }

  private static func strategy(
    name: String,
    batchSize: Int,
    measurements: [MetadataBenchmarkReport.Measurement]
  ) -> MetadataBenchmarkReport.Strategy {
    MetadataBenchmarkReport.Strategy(
      name: name,
      batchSize: batchSize,
      measurements: measurements,
      summary: BenchmarkSummary.calculate(
        milliseconds: measurements.map(\.elapsedMilliseconds),
        assetCount: measurements.first?.assetCount ?? 0
      )
    )
  }

  private static func elapsedMilliseconds(since start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
  }
}
