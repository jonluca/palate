import ProfilerCore

enum CalendarBatchMutationProfilerStableDigest {
  static func outcomes(
    _ outcomes: [CalendarBatchMutationProfilerOutcome]
  ) -> String {
    var digest = ReportDigest()
    digest.add(UInt64(outcomes.count))
    for outcome in outcomes {
      digest.add(outcome.phase.rawValue)
      digest.add(outcome.requestIdentifier)
      digest.add(outcome.eventIdentifier)
      digest.add(outcome.status.rawValue)
    }
    return digest.finish()
  }

  static func finalEvents(
    _ events: some Collection<CalendarBatchMutationProfilerDataset.Event>
  ) -> String {
    var digest = ReportDigest()
    let sortedEvents = events.sorted()
    digest.add(UInt64(sortedEvents.count))
    for event in sortedEvents {
      digest.add(event.identifier)
      digest.add(event.title)
      digest.add(event.startMilliseconds)
      digest.add(event.endMilliseconds)
      digest.add(event.location)
      digest.add(event.notes)
    }
    return digest.finish()
  }
}
