import ProfilerCore

public struct BenchmarkSummary: Encodable, Equatable, Sendable {
  public let minimumMilliseconds: Double
  public let medianMilliseconds: Double
  public let p95Milliseconds: Double
  public let maximumMilliseconds: Double
  public let medianAssetsPerSecond: Double

  public static func calculate(milliseconds: [Double], assetCount: Int) -> BenchmarkSummary {
    let stats = SampleStatistics(milliseconds)
    return Self(
      minimumMilliseconds: stats.minimum,
      medianMilliseconds: stats.median,
      p95Milliseconds: stats.p95,
      maximumMilliseconds: stats.maximum,
      medianAssetsPerSecond: stats.perSecond(assetCount)
    )
  }
}
