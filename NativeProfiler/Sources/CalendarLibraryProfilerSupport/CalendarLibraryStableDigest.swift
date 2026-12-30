import ProfilerCore

public enum CalendarLibraryStableDigest {
  public static func signature(for identities: Set<CalendarLibraryEventIdentity>) -> String {
    var digest = ReportDigest()
    for identity in identities.sorted() {
      digest.add(identity.calendarItemIdentifier)
      digest.add(identity.startDateMilliseconds)
      digest.add(identity.endDateMilliseconds)
    }
    return digest.finish()
  }
}
