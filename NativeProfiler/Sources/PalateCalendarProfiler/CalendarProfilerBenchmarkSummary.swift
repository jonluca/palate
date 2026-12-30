import ProfilerCore

struct CalendarProfilerBenchmarkSummary: Encodable, Sendable {
  let sampleDurationsMilliseconds: [Double]
  let medianMilliseconds: Double
  let p95Milliseconds: Double

  init(samples: [Double]) {
    let stats = SampleStatistics(samples)
    sampleDurationsMilliseconds = samples
    medianMilliseconds = stats.median
    p95Milliseconds = stats.p95
  }
}
