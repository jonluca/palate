public enum CalendarEventKitMutationProfilerSourcePlan {
  public struct Source: Equatable, Sendable {
    public let identifier: String
    public let isEligibleType: Bool
    public let isLocal: Bool
    public let hasVisibleWritableCalendar: Bool
    public let isDefault: Bool

    public init(
      identifier: String,
      isEligibleType: Bool,
      isLocal: Bool,
      hasVisibleWritableCalendar: Bool,
      isDefault: Bool
    ) {
      self.identifier = identifier
      self.isEligibleType = isEligibleType
      self.isLocal = isLocal
      self.hasVisibleWritableCalendar = hasVisibleWritableCalendar
      self.isDefault = isDefault
    }
  }

  public static func orderedIdentifiers(from sources: [Source]) -> [String] {
    func preference(_ source: Source) -> (Int, String) {
      let rank = source.isLocal ? 0 : (source.isDefault ? 1 : 2)
      return (rank, source.identifier)
    }
    var seen = Set<String>()
    return sources
      .filter { !$0.identifier.isEmpty && $0.isEligibleType && $0.hasVisibleWritableCalendar }
      .sorted { preference($0) < preference($1) }
      .compactMap { seen.insert($0.identifier).inserted ? $0.identifier : nil }
  }
}
