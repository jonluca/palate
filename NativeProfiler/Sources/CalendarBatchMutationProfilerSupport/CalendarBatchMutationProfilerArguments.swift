import ProfilerCore

public struct CalendarBatchMutationProfilerArguments: Equatable, Sendable {
  public static let defaultItemCount = 4_000
  public static let defaultIterations = 7
  public static let defaultWarmupIterations = 2
  public static let maximumItemCount = 100_000
  public static let maximumIterations = 25
  public static let maximumWarmupIterations = 10

  public let itemCount: Int
  public let iterations: Int
  public let warmupIterations: Int
  public let showHelp: Bool

  public init(
    itemCount: Int = Self.defaultItemCount,
    iterations: Int = Self.defaultIterations,
    warmupIterations: Int = Self.defaultWarmupIterations,
    showHelp: Bool = false
  ) throws {
    typealias ArgumentError = CalendarBatchMutationProfilerArgumentsError
    guard itemCount > 0 else {
      throw ArgumentError.nonPositiveValue(option: "--items")
    }
    guard itemCount <= Self.maximumItemCount else {
      throw ArgumentError.optionAboveMaximum(option: "--items", maximum: Self.maximumItemCount)
    }
    guard iterations > 0 else {
      throw ArgumentError.nonPositiveValue(option: "--iterations")
    }
    guard iterations <= Self.maximumIterations else {
      throw ArgumentError.optionAboveMaximum(option: "--iterations", maximum: Self.maximumIterations)
    }
    guard warmupIterations >= 0 else {
      throw ArgumentError.negativeValue(option: "--warmup")
    }
    guard warmupIterations <= Self.maximumWarmupIterations else {
      throw ArgumentError.optionAboveMaximum(option: "--warmup", maximum: Self.maximumWarmupIterations)
    }

    self.itemCount = itemCount
    self.iterations = iterations
    self.warmupIterations = warmupIterations
    self.showHelp = showHelp
  }

  public init(commandLineArguments: [String]) throws {
    let options = try ProfilerOptions<CalendarBatchMutationProfilerArgumentsError>(
      commandLineArguments, integers: ["--items", "--iterations", "--warmup"],
      inline: true, duplicate: CalendarBatchMutationProfilerArgumentsError.duplicateOption)
    try self.init(
      itemCount: options.integers["--items"] ?? Self.defaultItemCount,
      iterations: options.integers["--iterations"] ?? Self.defaultIterations,
      warmupIterations: options.integers["--warmup"] ?? Self.defaultWarmupIterations,
      showHelp: options.showHelp)
  }

  public static let usage = """
    Usage: PalateCalendarBatchMutationProfiler [options]

      --items N       Synthetic create items and delete items (default: \(defaultItemCount); maximum: \(maximumItemCount))
      --iterations N  Measured A/B samples per strategy (default: \(defaultIterations); maximum: \(maximumIterations))
      --warmup N      Unmeasured A/B samples per strategy (default: \(defaultWarmupIterations); maximum: \(maximumWarmupIterations))
      --help, -h      Print this help

    This profiler is synthetic and permission-free. It never imports EventKit or reads Calendar data.
    """
}
