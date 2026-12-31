import EventKit
import Foundation

extension PalateCalendar {
  private var selectedCalendars: [EKCalendar] {
    let selection = Self.selectedIDs
    return available.filter { selection?.contains($0.calendarIdentifier) ?? true }
  }

  private static func rawEvents(
    _ range: CalendarEventQueryWindow, in store: EKEventStore, calendars: [EKCalendar]
  ) -> [EKEvent] {
    guard !calendars.isEmpty, range.startDateMs < range.endDateMs else { return [] }
    let predicate = store.predicateForEvents(
      withStart: Date(timeIntervalSince1970: range.startDateMs / 1000),
      end: Date(timeIntervalSince1970: range.endDateMs / 1000), calendars: calendars)
    return store.events(matching: predicate)
  }

  func records(start: Double, end: Double) -> [CalendarMatchingEvent] {
    let range = CalendarEventQueryWindow(startDateMs: start, endDateMs: end)
    return Self.rawEvents(range, in: events, calendars: selectedCalendars).compactMap(Self.record)
  }

  private static func record(_ event: EKEvent) -> CalendarMatchingEvent? {
    // Asking for the actual rules can trigger a trip to the calendar daemon
    // for every single event. Check the flag before loading any details.
    guard !event.isAllDay, !event.hasRecurrenceRules,
      let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines),
      CalendarMatchingEventEvaluator.isEligibleTitle(title),
      let start = event.startDate, let end = event.endDate, start <= end,
      let calendar = event.calendar
    else { return nil }
    let notes = event.notes
    guard notes?.contains(CalendarExport.markerPrefix) != true else { return nil }
    return CalendarMatchingEvent(
      id: event.calendarItemIdentifier, title: title,
      notes: notes, location: event.location,
      startDateMs: (start.timeIntervalSince1970 * 1000).rounded(),
      endDateMs: (end.timeIntervalSince1970 * 1000).rounded(), isAllDay: false,
      calendarTitle: calendar.title)
  }

  private struct Page: Sendable {
    let index: Int
    let events: [CalendarMatchingEvent]
  }

  // EventKit retains registered objects in each store. Limit that working set to
  // one range per reader. Only value snapshots may leave the reader's task.
  private static func read(
    _ batch: CalendarEnrichmentPlan.Batch, index: Int, calendarIDs: Set<String>
  ) throws -> Page {
    try Task.checkCancellation()
    return try autoreleasepool {
      let reader = EKEventStore()
      let calendars = reader.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
      guard calendars.count == calendarIDs.count else { throw StaleEnrichment() }
      let raw = rawEvents(batch.range, in: reader, calendars: calendars)
      var eligible: [(window: Int, event: CalendarMatchingEvent)] = []
      for event in raw {
        try Task.checkCancellation()
        guard !event.isAllDay, let start = event.startDate, let end = event.endDate,
          let window = batch.firstWindow(
            start: start.timeIntervalSince1970 * 1000, end: end.timeIntervalSince1970 * 1000),
          let record = record(event)
        else { continue }
        eligible.append((window, record))
      }
      // Preserve the order of the original queries even if EventKit returns
      // an unsorted batch or a later task finishes first.
      eligible.sort { $0.window < $1.window }
      return Page(index: index, events: eligible.map(\.event))
    }
  }

  private func read(
    _ batches: [CalendarEnrichmentPlan.Batch], key: String,
    progress: @MainActor @Sendable (Int) -> Void
  ) async throws -> [Page] {
    let ids = Set(selectedCalendars.map(\.calendarIdentifier))
    guard !ids.isEmpty else { return [] }
    await progress(0)
    return try await withThrowingTaskGroup(of: Page.self) { group in
      var pages: [Page] = []
      var next = 0
      while pages.count < batches.count {
        try validateEnrichment(key)
        while next < batches.count, next - pages.count < 4 {
          group.addTask { [next] in
            try Self.read(batches[next], index: next, calendarIDs: ids)
          }
          next += 1
        }
        guard let page = try await group.next() else { break }
        pages.append(page)
        await progress(pages.count)
      }
      try validateEnrichment(key)
      return pages.sorted { $0.index < $1.index }
    }
  }

  func matcher(
    for plan: CalendarEnrichmentPlan, key: String, progress: ReportProgress
  ) async throws -> CalendarMatcher? {
    let pages = try await read(plan.batches, key: key) { progress(plan.reading($0)) }
    guard !pages.isEmpty else { return nil }
    var seen = Set<String>()
    let candidates = pages.flatMap { $0.events.filter { seen.insert($0.id).inserted } }
    return CalendarMatcher(eligibleEvents: candidates, buffer: CalendarEnrichmentPlan.buffer)
  }

  func recentEvents(start: Double, end: Double, progress: ReportImportProgress) async throws -> [CalendarMatchingEvent] {
    let interval = 60 * 86_400_000.0
    let batches = stride(from: start, to: end, by: interval).map { lower in
      let range = CalendarEventQueryWindow(startDateMs: lower, endDateMs: min(lower + interval, end))
      return CalendarEnrichmentPlan.Batch(range: range, windows: [range][...])
    }
    let pages = try await read(batches, key: context) { progress(.readingRanges($0, batches.count)) }
    // A long event can be returned on both sides of a range boundary.
    return pages.flatMap { page in
      page.events.filter { page.index == 0 || $0.startDateMs >= batches[page.index].range.startDateMs }
    }
  }
}
