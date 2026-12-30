import BatchAssetInfoCore

struct ImageMeasurementAccumulator: Sendable {
  private struct Entry: Sendable {
    var degraded = false
    var renderable = false
    var terminal = false
  }

  private let displayDegradedImages: Bool
  private var entries: [String: Entry] = [:]
  private var cardCount = 0
  private var requestedTargetPixelCount: Int64 = 0
  private var requestedDigest = StableIdentifierDigest()
  private var finalDigest = StableIdentifierDigest()
  private var finalLatencies: [Double] = []
  private var dimensions: InitialImageBenchmarkReport.DimensionSummary?
  private var failureCodeCounts: [String: Int] = [:]
  private var unexpectedEventCount = 0
  private var staleEventCount = 0
  private var invalidDimensionCount = 0
  private var degradedAssetCount = 0
  private var degradedEventCount = 0
  private var failureCount = 0
  private var timedOutCount = 0
  private var firstRenderableMilliseconds: Double?
  private var firstDegradedMilliseconds: Double?
  private var firstFinalMilliseconds: Double?
  private(set) var renderableCount = 0
  private(set) var allStripRenderableMilliseconds: Double?
  private(set) var allFinalMilliseconds: Double?

  init(requestedIdentifiers: some Collection<String>, displayDegradedImages: Bool) {
    self.displayDegradedImages = displayDegradedImages
    entries.reserveCapacity(requestedIdentifiers.count)
    finalLatencies.reserveCapacity(requestedIdentifiers.count)
    for identifier in requestedIdentifiers {
      entries[identifier] = Entry()
      requestedDigest.add(identifier)
    }
  }

  init(requests: [PhotoAssetThumbnailRequestKey], cardCount: Int, displayDegradedImages: Bool) {
    self.init(
      requestedIdentifiers: requests.lazy.map(\.assetIdentifier), displayDegradedImages: displayDegradedImages)
    self.cardCount = cardCount
    for request in requests {
      requestedTargetPixelCount += Int64(request.target.pixelWidth * request.target.pixelHeight)
    }
  }

  var isTerminal: Bool { finalDigest.count + failureCount == entries.count }

  mutating func record(_ event: InitialImageLoadEvent, elapsedMilliseconds elapsed: Double) {
    let identifier = event.identifier
    guard var entry = entries[identifier] else {
      unexpectedEventCount += 1
      return
    }
    guard !entry.terminal else {
      staleEventCount += 1
      return
    }

    switch event {
    case .failure(_, let code):
      entry.terminal = true
      failureCount += 1
      failureCodeCounts[code, default: 0] += 1
    case .image(_, let width, let height, let degraded):
      let previousPixels = dimensions?.totalDecodedPixels ?? 0
      guard width > 0, height > 0, Int64(width) <= (Int64.max - previousPixels) / Int64(height) else {
        invalidDimensionCount += 1
        return
      }
      if !entry.renderable, !degraded || displayDegradedImages {
        entry.renderable = true
        renderableCount += 1
        firstRenderableMilliseconds = min(firstRenderableMilliseconds ?? elapsed, elapsed)
        if renderableCount == entries.count { allStripRenderableMilliseconds = elapsed }
      }
      if degraded {
        degradedEventCount += 1
        if !entry.degraded { degradedAssetCount += 1 }
        entry.degraded = true
        firstDegradedMilliseconds = min(firstDegradedMilliseconds ?? elapsed, elapsed)
      } else {
        entry.terminal = true
        finalDigest.add(identifier)
        finalLatencies.append(elapsed)
        firstFinalMilliseconds = min(firstFinalMilliseconds ?? elapsed, elapsed)
        if finalDigest.count == entries.count { allFinalMilliseconds = elapsed }
        dimensions = .init(
          minimumPixelWidth: min(dimensions?.minimumPixelWidth ?? width, width),
          maximumPixelWidth: max(dimensions?.maximumPixelWidth ?? width, width),
          minimumPixelHeight: min(dimensions?.minimumPixelHeight ?? height, height),
          maximumPixelHeight: max(dimensions?.maximumPixelHeight ?? height, height),
          totalDecodedPixels: previousPixels + Int64(width) * Int64(height))
      }
    }
    entries[identifier] = entry
  }

  mutating func finishOutstanding(cancelled: Bool) {
    let outstanding = entries.count - finalDigest.count - failureCount
    guard outstanding > 0 else { return }
    for index in entries.indices { entries.values[index].terminal = true }
    failureCount += outstanding
    if !cancelled { timedOutCount += outstanding }
    failureCodeCounts[cancelled ? "CANCELLED" : "TIMEOUT", default: 0] += outstanding
  }

  func makeMeasurement(
    strategy: InitialImageStrategy,
    imageCount: Int,
    iteration: Int,
    samplePosition: InitialImageSamplePosition,
    allTerminalMilliseconds: Double
  ) -> InitialImageBenchmarkReport.Measurement {
    return InitialImageBenchmarkReport.Measurement(
      strategy: strategy,
      imageCount: imageCount,
      iteration: iteration,
      samplePosition: samplePosition,
      requestedIdentifierDigest: requestedDigest.signature,
      finalIdentifierDigest: finalDigest.signature,
      requestedCount: entries.count,
      renderableCount: renderableCount,
      degradedAssetCount: degradedAssetCount,
      degradedEventCount: degradedEventCount,
      finalCount: finalDigest.count,
      failureCount: failureCount,
      timedOutCount: timedOutCount,
      unexpectedEventCount: unexpectedEventCount,
      duplicateTerminalEventCount: staleEventCount,
      invalidDimensionCount: invalidDimensionCount,
      failureCodeCounts: failureCodeCounts,
      firstRenderableMilliseconds: firstRenderableMilliseconds,
      firstDegradedMilliseconds: firstDegradedMilliseconds,
      firstFinalMilliseconds: firstFinalMilliseconds,
      allVisibleFinalMilliseconds: allFinalMilliseconds,
      allTerminalMilliseconds: allTerminalMilliseconds,
      finalLatency: InitialImageBenchmarkReport.LatencySummary.calculate(finalLatencies),
      finalDimensions: dimensions
    )
  }

  func makeMeasurement(allTerminalMilliseconds: Double)
    -> PreviewCardsBenchmarkReport.LoadMeasurement
  {
    return PreviewCardsBenchmarkReport.LoadMeasurement(
      requestedCount: entries.count,
      cardCount: cardCount,
      requestedIdentifierDigest: requestedDigest.signature,
      finalIdentifierDigest: finalDigest.signature,
      requestedTargetPixelCount: requestedTargetPixelCount,
      renderableCount: renderableCount,
      degradedAssetCount: degradedAssetCount,
      degradedEventCount: degradedEventCount,
      finalCount: finalDigest.count,
      failureCount: failureCount,
      timedOutCount: timedOutCount,
      unexpectedEventCount: unexpectedEventCount,
      staleEventCount: staleEventCount,
      invalidDimensionCount: invalidDimensionCount,
      failureCodeCounts: failureCodeCounts,
      firstRenderableMilliseconds: firstRenderableMilliseconds,
      firstDegradedMilliseconds: firstDegradedMilliseconds,
      firstFinalMilliseconds: firstFinalMilliseconds,
      allStripRenderableMilliseconds: allStripRenderableMilliseconds,
      allFinalMilliseconds: allFinalMilliseconds,
      allTerminalMilliseconds: allTerminalMilliseconds,
      finalLatency: InitialImageBenchmarkReport.LatencySummary.calculate(finalLatencies),
      finalDimensions: dimensions
    )
  }
}
