import ProfilerCore

public struct CalendarLibraryBenchmarkSummary: Encodable, Equatable, Sendable {
  public let minimumMilliseconds: Double
  public let medianMilliseconds: Double
  public let p95Milliseconds: Double
  public let maximumMilliseconds: Double
  public let medianUniqueEventsPerSecond: Double

  public static func calculate(
    milliseconds: [Double],
    uniqueEventCount: Int
  ) -> CalendarLibraryBenchmarkSummary {
    let stats = SampleStatistics(milliseconds)
    return Self(
      minimumMilliseconds: stats.minimum,
      medianMilliseconds: stats.median,
      p95Milliseconds: stats.p95,
      maximumMilliseconds: stats.maximum,
      medianUniqueEventsPerSecond: stats.perSecond(uniqueEventCount)
    )
  }
}
