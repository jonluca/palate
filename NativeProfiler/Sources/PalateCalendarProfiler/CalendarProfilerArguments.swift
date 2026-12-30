import CalendarMatchingCore
import ProfilerCore

struct CalendarProfilerArguments: Equatable, Sendable {
  static let defaultVisitCount = 1_000
  static let defaultEventCount = 10_000
  static let defaultIterations = 5
  static let defaultWarmupIterations = 1

  let visitCount: Int
  let eventCount: Int
  let iterations: Int
  let warmupIterations: Int
  let showHelp: Bool

  init(commandLineArguments: [String]) throws {
    let options = try ProfilerOptions<CalendarProfilerArgumentsError>(
      commandLineArguments, integers: ["--visits", "--events", "--iterations", "--warmup"], inline: true)
    func count(_ option: String, default fallback: Int, maximum: Int) throws -> Int {
      let value = options.integers[option] ?? fallback
      guard value >= (option == "--warmup" ? 0 : 1), value <= maximum else {
        throw CalendarProfilerArgumentsError.invalidInteger(option: option, value: String(value))
      }
      return value
    }

    // The generator represents the timeline in integer milliseconds. Array storage
    // and the visit/event comparison count must also fit before generating anything.
    visitCount = try count("--visits", default: Self.defaultVisitCount,
      maximum: (Int.max - 12 * 3_600_000) / CalendarProfilerDataset.visitSpacingMilliseconds)
    eventCount = try count("--events", default: Self.defaultEventCount,
      maximum: Int.max / max(visitCount, MemoryLayout<CalendarMatchingEvent>.stride))
    iterations = try count("--iterations", default: Self.defaultIterations,
      maximum: Int.max / MemoryLayout<Double>.stride)
    warmupIterations = try count("--warmup", default: Self.defaultWarmupIterations,
      maximum: Int.max - iterations)
    showHelp = options.showHelp
  }

  static let usage = """
    Usage: PalateCalendarProfiler [options]

      --visits N       Synthetic visit count (default: \(defaultVisitCount))
      --events N       Synthetic event count (default: \(defaultEventCount))
      --iterations N   Measured iterations per strategy (default: \(defaultIterations))
      --warmup N       Unmeasured warmup iterations per strategy (default: \(defaultWarmupIterations))
      --help, -h       Print this help
    """
}
