import Testing

@testable import CalendarMatchingCore

@Suite("Calendar matching runtime configuration")
struct CalendarMatchingRuntimeConfigurationTests {
  private typealias Configuration = CalendarMatchingRuntimeConfiguration

  @Test("Defaults retain the broad query strategy")
  func defaults() {
    let configuration = Configuration.resolve(environment: [:])
    #expect(configuration.queryStrategy == .broad)
    #expect(configuration.sparseCoalescingGapDays == 7)
    #expect(configuration.sparseCoalescingGapMilliseconds == 7 * 86_400_000)
  }

  @Test("Sparse queries accept integral, fractional and boundary gaps", arguments: [0.0, 0.5, 14, 365])
  func sparseOverrides(days: Double) {
    let configuration = Configuration.resolve(environment: [
      Configuration.queryStrategyEnvironmentKey: "sparse",
      Configuration.queryGapDaysEnvironmentKey: String(days),
    ])
    #expect(configuration.queryStrategy == .sparse)
    #expect(configuration.sparseCoalescingGapDays == days)
    #expect(configuration.sparseCoalescingGapMilliseconds == days * 86_400_000)
  }

  @Test("Invalid gap values fall back independently", arguments: ["-1", "365.0001", "nan", "infinity", "invalid"])
  func invalidGap(gap: String) {
    let configuration = Configuration.resolve(environment: [
      Configuration.queryStrategyEnvironmentKey: "sparse",
      Configuration.queryGapDaysEnvironmentKey: gap,
    ])
    #expect(configuration.queryStrategy == .sparse)
    #expect(configuration.sparseCoalescingGapDays == 7)
  }

  @Test("An invalid query strategy leaves a valid gap intact")
  func invalidStrategy() {
    let configuration = Configuration.resolve(environment: [
      Configuration.queryStrategyEnvironmentKey: "other",
      Configuration.queryGapDaysEnvironmentKey: "14",
    ])
    #expect(configuration.queryStrategy == .broad)
    #expect(configuration.sparseCoalescingGapDays == 14)
  }
}
