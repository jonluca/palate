package struct SampleStatistics {
  package let minimum: Double
  package let median: Double
  package let p95: Double
  package let maximum: Double

  package init(_ milliseconds: [Double]) {
    precondition(!milliseconds.isEmpty)
    let sorted = milliseconds.sorted()
    let middle = sorted.count / 2
    minimum = sorted[0]
    maximum = sorted[sorted.count - 1]
    median = sorted.count.isMultiple(of: 2)
      ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    // Nearest rank, using integer arithmetic even when 95% falls on a sample.
    p95 = sorted[sorted.count - 1 - sorted.count / 20]
  }

  package func perSecond(_ count: Int) -> Double {
    median > 0 ? Double(count) / (median / 1_000) : 0
  }

  package static func median(_ values: [Double]) -> Double? {
    values.isEmpty ? nil : Self(values).median
  }

  package static func medianWhenComplete(_ values: [Double?]) -> Double? {
    let samples = values.compactMap { $0 }
    return samples.count == values.count ? median(samples) : nil
  }

  package static func speedup(_ baseline: Double?, _ candidate: Double?) -> Double? {
    guard let baseline, let candidate, candidate > 0 else { return nil }
    let ratio = baseline / candidate
    return ratio.isFinite && candidate.isFinite ? ratio : nil
  }

  /// Compare the same measurement in both arms of a benchmark.
  package static func speedups<T>(from baseline: T, to candidate: T) -> (KeyPath<T, Double?>) -> Double? {
    { key in speedup(baseline[keyPath: key], candidate[keyPath: key]) }
  }
}
