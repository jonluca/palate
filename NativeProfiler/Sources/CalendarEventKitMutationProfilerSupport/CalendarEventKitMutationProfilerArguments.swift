import ProfilerCore

public struct CalendarEventKitMutationProfilerArguments: Equatable, Sendable {
  public static let defaultMaximumEventCount = 100
  public static let defaultIterations = 3
  public static let defaultWarmupIterations = 1
  public static let minimumMaximumEventCount = 100
  public static let maximumEventCountLimit = 500
  public static let maximumIterations = 10
  public static let maximumWarmupIterations = 5

  public let maximumEventCount: Int
  public let iterations: Int
  public let warmupIterations: Int
  public let requestAccess: Bool
  public let showHelp: Bool

  public var eventCounts: [Int] {
    [1, 25, maximumEventCount]
  }

  public init(
    maximumEventCount: Int = Self.defaultMaximumEventCount,
    iterations: Int = Self.defaultIterations,
    warmupIterations: Int = Self.defaultWarmupIterations,
    requestAccess: Bool = false,
    showHelp: Bool = false
  ) throws {
    typealias ArgumentError = CalendarEventKitMutationProfilerArgumentsError
    guard maximumEventCount >= Self.minimumMaximumEventCount else {
      throw ArgumentError.optionBelowMinimum(option: "--items", minimum: Self.minimumMaximumEventCount)
    }
    guard maximumEventCount <= Self.maximumEventCountLimit else {
      throw ArgumentError.optionAboveMaximum(option: "--items", maximum: Self.maximumEventCountLimit)
    }
    guard iterations > 0 else {
      throw ArgumentError.nonPositiveValue(option: "--iterations")
    }
    guard iterations <= Self.maximumIterations else {
      throw ArgumentError.optionAboveMaximum(option: "--iterations", maximum: Self.maximumIterations)
    }
    guard warmupIterations >= 0 else {
      throw ArgumentError.optionBelowMinimum(option: "--warmup", minimum: 0)
    }
    guard warmupIterations <= Self.maximumWarmupIterations else {
      throw ArgumentError.optionAboveMaximum(option: "--warmup", maximum: Self.maximumWarmupIterations)
    }

    self.maximumEventCount = maximumEventCount
    self.iterations = iterations
    self.warmupIterations = warmupIterations
    self.requestAccess = requestAccess
    self.showHelp = showHelp
  }

  public init(commandLineArguments: [String]) throws {
    let options = try ProfilerOptions<CalendarEventKitMutationProfilerArgumentsError>(
      commandLineArguments, integers: ["--items", "--iterations", "--warmup"],
      flags: ["--request-access"], duplicate: CalendarEventKitMutationProfilerArgumentsError.duplicateOption)
    try self.init(
      maximumEventCount: options.integers["--items"] ?? Self.defaultMaximumEventCount,
      iterations: options.integers["--iterations"] ?? Self.defaultIterations,
      warmupIterations: options.integers["--warmup"] ?? Self.defaultWarmupIterations,
      requestAccess: options.flags.contains("--request-access"),
      showHelp: options.showHelp)
  }

  public static let usage = """
    Usage: PalateCalendarEventKitMutationProfiler [options]

      --items N          Largest deterministic dataset (default: \(defaultMaximumEventCount); range: \(minimumMaximumEventCount)...\(maximumEventCountLimit))
      --iterations N     Measured alternating A/B iterations (default: \(defaultIterations); maximum: \(maximumIterations))
      --warmup N         Unmeasured alternating A/B iterations (default: \(defaultWarmupIterations); maximum: \(maximumWarmupIterations))
      --request-access   Explicitly request full Calendar access when status is notDetermined
      --help, -h         Print this help

    Every run measures deterministic datasets of 1, 25, and N events in a uniquely named
    temporary calendar. By default the profiler only checks Calendar authorization and never
    displays a permission prompt.
    """
}
