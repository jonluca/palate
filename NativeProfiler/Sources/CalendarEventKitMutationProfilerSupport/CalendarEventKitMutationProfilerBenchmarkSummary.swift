import ProfilerCore

public struct CalendarEventKitMutationProfilerBenchmarkSummary: Codable, Equatable, Sendable {
  public let samplesMilliseconds: [Double]
  public let minimumMilliseconds: Double
  public let medianMilliseconds: Double
  public let p95Milliseconds: Double
  public let maximumMilliseconds: Double
  public let medianEventsPerSecond: Double

  public static func calculate(
    milliseconds: [Double],
    eventCount: Int
  ) -> CalendarEventKitMutationProfilerBenchmarkSummary {
    precondition(eventCount > 0)
    let stats = SampleStatistics(milliseconds)
    return Self(
      samplesMilliseconds: milliseconds,
      minimumMilliseconds: stats.minimum,
      medianMilliseconds: stats.median,
      p95Milliseconds: stats.p95,
      maximumMilliseconds: stats.maximum,
      medianEventsPerSecond: stats.perSecond(eventCount)
    )
  }
}
