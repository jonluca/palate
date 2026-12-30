import CalendarMatchingCore
@preconcurrency import EventKit
import Foundation

@MainActor
public struct CalendarLibraryProfilerRunner {
  public init() {}

  public func run(
    arguments: CalendarLibraryProfilerArguments,
    anchorDate: Date = Date()
  ) async throws -> CalendarLibraryProfilerReport {
    let range = CalendarLibraryDateRange(
      anchorDate: anchorDate, pastDays: arguments.pastDays, futureDays: arguments.futureDays)
    guard CalendarMatchingTimestamp.isSupported(range.startDate.timeIntervalSince1970 * 1_000),
      CalendarMatchingTimestamp.isSupported(range.endDate.timeIntervalSince1970 * 1_000)
    else { throw CalendarLibraryProfilerError.invalidRange }

    let eventStore = EKEventStore()
    var authorizationStatus = CalendarLibraryAuthorization.currentStatus()
    if arguments.requestAccess {
      authorizationStatus = try await CalendarLibraryAuthorization.requestIfNeeded(
        eventStore: eventStore,
        currentStatus: authorizationStatus
      )
    }
    let authorizationName = CalendarLibraryAuthorization.name(for: authorizationStatus)
    guard CalendarLibraryAuthorization.permitsReading(authorizationStatus) else {
      throw CalendarLibraryProfilerError.calendarAccessUnavailable(
        status: authorizationName,
        requestAttempted: arguments.requestAccess
      )
    }

    let library = CalendarLibraryEventStore(eventStore: eventStore)
    return try benchmark(
      arguments: arguments, authorizationName: authorizationName, calendarCount: library.calendarCount
    ) { strategy in
      try library.fetch(range: range, strategy: strategy)
    }
  }

  func benchmark(
    arguments: CalendarLibraryProfilerArguments, authorizationName: String, calendarCount: Int,
    fetch: (CalendarLibraryFetchStrategy) throws -> CalendarLibraryFetchResult
  ) throws -> CalendarLibraryProfilerReport {
    func measure(_ strategy: CalendarLibraryFetchStrategy) throws -> (CalendarLibraryFetchResult, Double) {
      try Task.checkCancellation()
      let start = DispatchTime.now().uptimeNanoseconds
      let result = try fetch(strategy)
      return (result, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    let reference = CalendarLibraryFetchStrategy.reference(windowDays: arguments.referenceWindowDays)
    let (initialProduction, initialProductionMilliseconds) = try measure(.production)
    let (initialReference, initialReferenceMilliseconds) = try measure(reference)
    let expectedIdentities = initialProduction.uniqueEventIdentities
    let digest = CalendarLibraryStableDigest.signature(for: expectedIdentities)
    guard expectedIdentities == initialReference.uniqueEventIdentities else {
      throw CalendarLibraryProfilerError.referenceParityMismatch(
        productionCount: expectedIdentities.count, referenceCount: initialReference.uniqueEventIdentities.count,
        productionDigest: digest,
        referenceDigest: CalendarLibraryStableDigest.signature(for: initialReference.uniqueEventIdentities))
    }

    var productionSamples: [Double] = []
    var referenceSamples: [Double] = []
    for index in (-arguments.warmupIterations)..<arguments.iterations {
      let order = index.isMultiple(of: 2) ? [.production, reference] : [reference, .production]
      for strategy in order {
        let (result, elapsed) = try measure(strategy)
        guard result.uniqueEventIdentities == expectedIdentities else {
          throw CalendarLibraryProfilerError.eventSetChanged(
            strategy: strategy == .production ? "production" : "reference",
            expectedCount: expectedIdentities.count, actualCount: result.uniqueEventIdentities.count,
            expectedDigest: digest, actualDigest: CalendarLibraryStableDigest.signature(for: result.uniqueEventIdentities))
        }
        guard index >= 0 else { continue }
        if strategy == .production { productionSamples.append(elapsed) }
        else { referenceSamples.append(elapsed) }
      }
    }

    let uniqueEventCount = expectedIdentities.count
    let productionDuplicateCount = initialProduction.rawEventCount - uniqueEventCount
    let referenceDuplicateCount = initialReference.rawEventCount - uniqueEventCount
    let productionMaximumWindowDays = Int(
      CalendarEventQueryWindowPlanner.maximumWindowMilliseconds
        / 1_000 / CalendarLibraryDateRange.secondsPerDay
    )
    return CalendarLibraryProfilerReport(
      schemaVersion: 1,
      status: "ok",
      generatedAt: ISO8601DateFormatter().string(from: Date()),
      authorizationStatus: authorizationName,
      readableCalendarCount: calendarCount,
      configuration: CalendarLibraryProfilerReport.Configuration(
        pastDays: arguments.pastDays,
        futureDays: arguments.futureDays,
        totalRangeDays: arguments.pastDays + arguments.futureDays,
        referenceWindowDays: arguments.referenceWindowDays,
        productionMaximumWindowDays: productionMaximumWindowDays,
        iterations: arguments.iterations,
        warmupIterations: arguments.warmupIterations,
        requestAccess: arguments.requestAccess
      ),
      correctness: CalendarLibraryProfilerReport.Correctness(
        exactUniqueEventParity: true,
        stableDigest: digest,
        uniqueEventCount: uniqueEventCount,
        productionWindowCount: initialProduction.windowCount,
        productionRawEventCount: initialProduction.rawEventCount,
        productionDuplicateCount: productionDuplicateCount,
        referenceWindowCount: initialReference.windowCount,
        referenceRawEventCount: initialReference.rawEventCount,
        referenceDuplicateCount: referenceDuplicateCount
      ),
      timings: CalendarLibraryProfilerReport.Timings(
        initialProductionMilliseconds: initialProductionMilliseconds,
        initialReferenceMilliseconds: initialReferenceMilliseconds,
        productionSamplesMilliseconds: productionSamples,
        referenceSamplesMilliseconds: referenceSamples,
        production: CalendarLibraryBenchmarkSummary.calculate(
          milliseconds: productionSamples,
          uniqueEventCount: uniqueEventCount
        ),
        reference: CalendarLibraryBenchmarkSummary.calculate(
          milliseconds: referenceSamples,
          uniqueEventCount: uniqueEventCount
        )
      )
    )
  }
}
