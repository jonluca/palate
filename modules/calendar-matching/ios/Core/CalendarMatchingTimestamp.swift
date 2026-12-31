enum CalendarMatchingTimestamp {
  /// ECMAScript Date's TimeClip range: 100,000,000 days on either side of the epoch.
  static let maximumAbsoluteMilliseconds = 8_640_000_000_000_000.0

  static func isSupported(_ value: Double) -> Bool {
    value.isFinite && abs(value) <= maximumAbsoluteMilliseconds
  }
}
