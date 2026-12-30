import ProfilerCore

public struct CalendarBatchMutationProfilerBenchmarkSummary: Encodable, Equatable, Sendable {
  public let sampleDurationsMilliseconds: [Double]
  public let minimumMilliseconds: Double
  public let medianMilliseconds: Double
  public let p95Milliseconds: Double
  public let maximumMilliseconds: Double
  public let medianMutationItemsPerSecond: Double

  public static func calculate(
    samples: [Double],
    mutationItemCount: Int
  ) -> CalendarBatchMutationProfilerBenchmarkSummary {
    precondition(mutationItemCount >= 0)
    let stats = SampleStatistics(samples)
    return Self(
      sampleDurationsMilliseconds: samples,
      minimumMilliseconds: stats.minimum,
      medianMilliseconds: stats.median,
      p95Milliseconds: stats.p95,
      maximumMilliseconds: stats.maximum,
      medianMutationItemsPerSecond: stats.perSecond(mutationItemCount)
    )
  }
}
