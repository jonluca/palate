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

  private static func eligibleTitle(_ event: EKEvent) -> String? {
    // Asking for the actual rules can trigger a trip to the calendar daemon
    // for every single event. Check the flag before loading any details.
    guard !event.isAllDay, !event.hasRecurrenceRules,
      let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines),
      CalendarMatchingEventEvaluator.isEligibleTitle(title)
    else { return nil }
    return title
  }

  private static func record(_ event: EKEvent) -> CalendarMatchingEvent? {
    guard let title = eligibleTitle(event),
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

  // EventKit retains registered objects in each store. Limit that working set to
  // one range per reader. Only value snapshots may leave the reader's task.
  private static func read(
    _ batch: CalendarEnrichmentPlan.Batch, calendarIDs: Set<String>
  ) throws -> [CalendarMatchingEvent] {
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
      return eligible.map(\.event)
    }
  }

  // Keep the number of simultaneous EventKit queries bounded. Restore range
  // order after the reads, regardless of which worker finished first.
  private func read<Value: Sendable>(
    count: Int, key: String, progress: @MainActor @Sendable (Int) -> Void,
    operation: @escaping @Sendable (Int) async throws -> Value
  ) async throws -> [Value] {
    await progress(0)
    return try await withThrowingTaskGroup(of: (Int, Value).self) { group in
      var pages: [(Int, Value)] = []
      var next = 0
      while pages.count < count {
        try validateEnrichment(key)
        while next < count, next - pages.count < 4 {
          group.addTask { [next] in
            try Task.checkCancellation()
            return (next, try await operation(next))
          }
          next += 1
        }
        guard let page = try await group.next() else { break }
        pages.append(page)
        await progress(pages.count)
      }
      try validateEnrichment(key)
      return pages.sorted { $0.0 < $1.0 }.map(\.1)
    }
  }

  func matcher(
    for plan: CalendarEnrichmentPlan, key: String, progress: ReportProgress
  ) async throws -> CalendarMatcher? {
    let ids = Set(selectedCalendars.map(\.calendarIdentifier))
    guard !ids.isEmpty else { return nil }
    let pages = try await read(count: plan.batches.count, key: key) {
      progress(plan.reading($0))
    } operation: { index in
      try Self.read(plan.batches[index], calendarIDs: ids)
    }
    var seen = Set<String>()
    let candidates = pages.flatMap { $0.filter { seen.insert($0.id).inserted } }
    return CalendarMatcher(eligibleEvents: candidates, buffer: CalendarEnrichmentPlan.buffer)
  }

  // A range owns its store and EventKit objects. Never share them between
  // tasks, and load notes and locations only for possible guide matches.
  private actor ImportPage {
    private let store: EKEventStore
    private let events: [(title: Data, event: EKEvent)]
    nonisolated let titles: Set<Data>

    init(_ range: CalendarEventQueryWindow, first: Bool, ids: Set<String>, excluded: Set<String>) throws {
      let reader = EKEventStore()
      let calendars = reader.calendars(for: .event).filter { ids.contains($0.calendarIdentifier) }
      guard calendars.count == ids.count else { throw StaleEnrichment() }
      var rows: [(Data, EKEvent)] = []
      for event in PalateCalendar.rawEvents(range, in: reader, calendars: calendars) {
        try Task.checkCancellation()
        // Only the first range includes events already underway at its start.
        guard let start = event.startDate,
          first || start.timeIntervalSince1970 * 1000 >= range.startDateMs,
          !excluded.contains(event.calendarItemIdentifier),
          let title = PalateCalendar.eligibleTitle(event)
        else { continue }
        rows.append((Data(title.utf8), event))
      }
      store = reader
      events = rows
      titles = Set(rows.map(\.0))
    }

    func details(for selected: Set<Data>) throws -> [CalendarMatchingEvent] {
      try events.compactMap { row in
        try Task.checkCancellation()
        return selected.contains(row.title) ? PalateCalendar.record(row.event) : nil
      }
    }
  }

  func recentEvents(
    start: Double, end: Double, excluding excluded: Set<String>, guide: [String: [String]],
    progress: @escaping ReportImportProgress
  ) async throws -> [(event: CalendarMatchingEvent, name: String)] {
    let ids = Set(selectedCalendars.map(\.calendarIdentifier))
    guard !ids.isEmpty else { return [] }
    let key = context
    // Keep at most four stores alive while the guide filters the title set.
    let interval = (end - start) / 4
    let ranges = (0..<4).map { index in
      CalendarEventQueryWindow(
        startDateMs: start + Double(index) * interval,
        endDateMs: index == 3 ? end : start + Double(index + 1) * interval)
    }
    let pages = try await read(count: ranges.count, key: key) {
      progress(.readingRanges($0, ranges.count))
    } operation: { index in
      try ImportPage(ranges[index], first: index == 0, ids: ids, excluded: excluded)
    }
    let titles = pages.reduce(into: Set<Data>()) { $0.formUnion($1.titles) }
    let names = try await Self.titleNames(titles, progress: progress)
    let selected = Self.relevantTitles(names, guide: guide)
    guard !selected.isEmpty else { return [] }
    let details = try await read(count: pages.count, key: key) {
      progress(.readingDetails($0, pages.count))
    } operation: { index in
      try await pages[index].details(for: selected)
    }
    return try Self.deduplicate(details.flatMap { $0 }.filter { $0.startDateMs <= end }, names: names)
  }
}
