import ProfilerCore

public struct CalendarLibraryProfilerArguments: Equatable, Sendable {
  public static let defaultPastDays = 4 * 365
  public static let defaultFutureDays = 365
  public static let defaultReferenceWindowDays = 31
  public static let defaultIterations = 3
  public static let defaultWarmupIterations = 1
  public static let maximumRangeDays = 10 * 366
  public static let maximumReferenceWindowDays = 365
  public static let maximumIterations = 25
  public static let maximumWarmupIterations = 10

  public let pastDays: Int
  public let futureDays: Int
  public let referenceWindowDays: Int
  public let iterations: Int
  public let warmupIterations: Int
  public let requestAccess: Bool
  public let showHelp: Bool

  public init(
    pastDays: Int = Self.defaultPastDays,
    futureDays: Int = Self.defaultFutureDays,
    referenceWindowDays: Int = Self.defaultReferenceWindowDays,
    iterations: Int = Self.defaultIterations,
    warmupIterations: Int = Self.defaultWarmupIterations,
    requestAccess: Bool = false,
    showHelp: Bool = false
  ) throws {
    typealias ArgumentError = CalendarLibraryProfilerArgumentsError
    guard pastDays >= 0 else {
      throw ArgumentError.negativeValue(option: "--past-days")
    }
    guard futureDays >= 0 else {
      throw ArgumentError.negativeValue(option: "--future-days")
    }
    guard pastDays <= Self.maximumRangeDays else {
      throw ArgumentError.optionAboveMaximum(option: "--past-days", maximum: Self.maximumRangeDays)
    }
    guard futureDays <= Self.maximumRangeDays else {
      throw ArgumentError.optionAboveMaximum(option: "--future-days", maximum: Self.maximumRangeDays)
    }
    guard pastDays > 0 || futureDays > 0 else {
      throw ArgumentError.zeroLengthRange
    }
    guard pastDays + futureDays <= Self.maximumRangeDays else {
      throw ArgumentError.rangeAboveMaximum(maximumDays: Self.maximumRangeDays)
    }
    guard referenceWindowDays > 0 else {
      throw ArgumentError.nonPositiveValue(option: "--reference-window-days")
    }
    guard referenceWindowDays <= Self.maximumReferenceWindowDays else {
      throw ArgumentError.optionAboveMaximum(option: "--reference-window-days", maximum: Self.maximumReferenceWindowDays)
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

    self.pastDays = pastDays
    self.futureDays = futureDays
    self.referenceWindowDays = referenceWindowDays
    self.iterations = iterations
    self.warmupIterations = warmupIterations
    self.requestAccess = requestAccess
    self.showHelp = showHelp
  }

  public init(commandLineArguments: [String]) throws {
    let options = try ProfilerOptions<CalendarLibraryProfilerArgumentsError>(
      commandLineArguments, integers: ["--past-days", "--future-days", "--reference-window-days", "--iterations", "--warmup"],
      flags: ["--request-access"], duplicate: CalendarLibraryProfilerArgumentsError.duplicateOption)
    try self.init(
      pastDays: options.integers["--past-days"] ?? Self.defaultPastDays,
      futureDays: options.integers["--future-days"] ?? Self.defaultFutureDays,
      referenceWindowDays: options.integers["--reference-window-days"] ?? Self.defaultReferenceWindowDays,
      iterations: options.integers["--iterations"] ?? Self.defaultIterations,
      warmupIterations: options.integers["--warmup"] ?? Self.defaultWarmupIterations,
      requestAccess: options.flags.contains("--request-access"),
      showHelp: options.showHelp)
  }

  public static let usage = """
    Usage: PalateCalendarLibraryProfiler [options]

      --past-days N              Include N days before launch (default: \(defaultPastDays))
      --future-days N            Include N days after launch (default: \(defaultFutureDays))
      --reference-window-days N  Independent EventKit window size (default: \(defaultReferenceWindowDays); maximum: \(maximumReferenceWindowDays))
      --iterations N             Measured A/B iterations (default: \(defaultIterations); maximum: \(maximumIterations))
      --warmup N                 Unmeasured A/B iterations (default: \(defaultWarmupIterations); maximum: \(maximumWarmupIterations))
      --request-access           Explicitly request Calendar access when status is notDetermined
      --help, -h                 Print this help

    The date range is capped at \(maximumRangeDays) total days. By default the profiler only
    checks current Calendar authorization and never displays a permission prompt.
    """
}
