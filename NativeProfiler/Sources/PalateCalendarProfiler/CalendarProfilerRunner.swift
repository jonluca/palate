import CalendarMatchingCore
import Foundation
import ProfilerCore

struct CalendarProfilerRunner {
  func run(arguments: CalendarProfilerArguments) throws -> CalendarProfilerReport {
    let dataset = CalendarProfilerDataset.generate(
      visitCount: arguments.visitCount, eventCount: arguments.eventCount)
    let buffer = CalendarProfilerDataset.bufferMilliseconds
    func optimized() -> [CalendarVisitMatch] {
      CalendarMatcher.match(visits: dataset.visits, events: dataset.events, bufferMilliseconds: buffer)
    }
    func exhaustive() -> [CalendarVisitMatch] {
      ExhaustiveCalendarMatcher.match(
        visits: dataset.visits, events: dataset.events, bufferMilliseconds: buffer)
    }

    let expected = exhaustive()
    func validate(_ matches: [CalendarVisitMatch], strategy: String) throws {
      guard matches == expected else {
        let index = zip(matches, expected).prefix(while: ==).count
        throw CalendarProfilerError.parityMismatch(
          strategy: strategy, index: index,
          expected: CalendarMatchChecksum.signature(expected),
          actual: CalendarMatchChecksum.signature(matches))
      }
    }
    try validate(optimized(), strategy: "optimized")

    let clock = ContinuousClock()
    func measure(_ strategy: String, _ match: () -> [CalendarVisitMatch]) throws -> Double {
      let start = clock.now
      let matches = match()
      let elapsed = start.duration(to: clock.now).components
      try validate(matches, strategy: strategy)
      return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    var optimizedSamples: [Double] = []
    var exhaustiveSamples: [Double] = []
    for iteration in -arguments.warmupIterations..<arguments.iterations {
      let legacyFirst = iteration >= 0 && !iteration.isMultiple(of: 2)
      let first = try legacyFirst ? measure("exhaustive", exhaustive) : measure("optimized", optimized)
      let second = try legacyFirst ? measure("optimized", optimized) : measure("exhaustive", exhaustive)
      guard iteration >= 0 else { continue }
      optimizedSamples.append(legacyFirst ? second : first)
      exhaustiveSamples.append(legacyFirst ? first : second)
    }

    let optimizedSummary = CalendarProfilerBenchmarkSummary(samples: optimizedSamples)
    let exhaustiveSummary = CalendarProfilerBenchmarkSummary(samples: exhaustiveSamples)
    return CalendarProfilerReport(
      configuration: .init(
        iterations: arguments.iterations, warmupIterations: arguments.warmupIterations,
        bufferMilliseconds: buffer),
      dataset: .init(
        seed: String(format: "0x%016llx", CalendarProfilerDataset.seed),
        visits: dataset.visits.count, events: dataset.events.count,
        restaurants: dataset.restaurantCount, matches: expected.count, coverageCases: dataset.coverageCases),
      validation: .init(
        optimizedMatchesExhaustive: true, checksum: CalendarMatchChecksum.signature(expected)),
      optimized: optimizedSummary,
      exhaustive: exhaustiveSummary,
      speedup: SampleStatistics.speedup(
        exhaustiveSummary.medianMilliseconds, optimizedSummary.medianMilliseconds) ?? 0)
  }
}
