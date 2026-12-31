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
    return Self.rawEvents(range, in: events, calendars: selectedCalendars).compactMap { event in
      guard !event.isAllDay, !event.hasRecurrenceRules, let title = Self.eligibleTitle(event),
        let start = event.startDate, let end = event.endDate, start <= end
      else { return nil }
      return Self.record(event, title: title, start: start, end: end)
    }
  }

  private static func eligibleTitle(_ event: EKEvent) -> String? {
    guard let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines),
      CalendarMatchingEventEvaluator.isEligibleTitle(title)
    else { return nil }
    return title
  }

  private static func record(_ event: EKEvent, title: String, start: Date, end: Date) -> CalendarMatchingEvent? {
    guard let calendar = event.calendar else { return nil }
    let notes = event.notes
    guard notes?.contains(CalendarExport.markerPrefix) != true else { return nil }
    return CalendarMatchingEvent(
      id: event.calendarItemIdentifier, title: title,
      notes: notes, location: event.location,
      startDateMs: (start.timeIntervalSince1970 * 1000).rounded(),
      endDateMs: (end.timeIntervalSince1970 * 1000).rounded(), isAllDay: false,
      calendarTitle: calendar.title)
  }

  // Reuse a store and its calendars across short queries. Only value snapshots
  // leave the reader, and a dense history can't retain years of EventKit objects.
  private actor EnrichmentReader {
    private lazy var store = EKEventStore()
    private var calendars: [EKCalendar] = []
    private var fetched = 0

    func read(
      _ batch: CalendarEnrichmentPlan.Batch, ids: Set<String>, includeGaps: Bool = false
    ) throws -> CalendarEnrichmentPlan.Page {
      try Task.checkCancellation()
      if fetched >= PalateCalendar.resetAfter {
        calendars.removeAll()
        store.reset()
        fetched = 0
      }
      if calendars.isEmpty {
        calendars = store.calendars(for: .event).filter { ids.contains($0.calendarIdentifier) }
        guard calendars.count == ids.count else { throw StaleEnrichment() }
      }
      return try autoreleasepool {
        let raw = PalateCalendar.rawEvents(batch.range, in: store, calendars: calendars)
        fetched += raw.count
        var page = CalendarEnrichmentPlan.Page()
        var eligible: [(window: Int, event: CalendarMatchingEvent)] = []
        for event in raw {
          try Task.checkCancellation()
          guard !event.isAllDay,
            let start = event.startDate, let end = event.endDate, start <= end
          else { continue }
          let from = start.timeIntervalSince1970 * 1000, to = end.timeIntervalSince1970 * 1000
          guard let window = batch.firstWindow(start: from, end: to) else { continue }
          if !includeGaps && !batch.coverage.overlaps(start: from, end: to) {
            page.skippedIDs.insert(event.calendarItemIdentifier)
            continue
          }
          // Check the flag only after pruning gaps, without loading recurrence rules.
          guard !event.hasRecurrenceRules, let title = PalateCalendar.eligibleTitle(event),
            let record = PalateCalendar.record(event, title: title, start: start, end: end)
          else { continue }
          eligible.append((window, record))
        }
        // Restore the original query order even if EventKit returned unsorted events.
        eligible.sort { $0.window < $1.window }
        page.events = eligible.map(\.event)
        return page
      }
    }
  }

  // EventKit queries spend time waiting on the calendar service. Let independent
  // ranges overlap, but keep the same overall budget for retained events.
  private static let readerCount = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))
  private static let resetAfter = min(2_048, 8_192 / readerCount)

  // Schedule the next range on whichever reader finishes first. Each store
  // has exactly one owner even if the group runs on different threads.
  private func read<Value: Sendable>(
    count: Int, key: String, progress: @MainActor @Sendable (Int) -> Void,
    operation: @escaping @Sendable (Int, Int) async throws -> Value
  ) async throws -> [Value] {
    await progress(0)
    return try await withThrowingTaskGroup(of: (Int, Int, Value).self) { group in
      var pages: [(Int, Value)] = []
      var free = Array(0..<min(Self.readerCount, count))
      var next = 0
      while pages.count < count {
        try validateEnrichment(key)
        while next < count, let worker = free.popLast() {
          group.addTask { [next] in
            try Task.checkCancellation()
            return (worker, next, try await operation(next, worker))
          }
          next += 1
        }
        guard let (worker, index, page) = try await group.next() else { break }
        free.append(worker)
        pages.append((index, page))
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
    let count = plan.batches.count
    let readers = (0..<min(Self.readerCount, count)).map { _ in EnrichmentReader() }
    var pages = try await read(count: count, key: key) { done in
      if done < count { progress(plan.reading(done)) }
    } operation: { index, worker in
      try await readers[worker].read(plan.batches[index], ids: ids)
    }
    for index in CalendarEnrichmentPlan.Page.needingDetails(pages) {
      try validateEnrichment(key)
      pages[index] = try await readers[0].read(plan.batches[index], ids: ids, includeGaps: true)
    }
    try validateEnrichment(key)
    await progress(plan.reading(count))
    var seen = Set<String>()
    let candidates = pages.flatMap { $0.events.filter { seen.insert($0.id).inserted } }
    return CalendarMatcher(eligibleEvents: candidates, buffer: CalendarEnrichmentPlan.buffer)
  }

  // A range owns its store and EventKit objects. Never share them between
  // tasks, and load notes and locations only for possible guide matches.
  private actor ImportPage {
    private let store: EKEventStore
    private let events: [Data: [EKEvent]]
    nonisolated let titles: Set<Data>

    init(_ range: CalendarEventQueryWindow, first: Bool, ids: Set<String>, excluded: Set<String>) throws {
      let reader = EKEventStore()
      let calendars = reader.calendars(for: .event).filter { ids.contains($0.calendarIdentifier) }
      guard calendars.count == ids.count else { throw StaleEnrichment() }
      var rows = [Data: [EKEvent]]()
      for event in PalateCalendar.rawEvents(range, in: reader, calendars: calendars) {
        try Task.checkCancellation()
        // Only the first range includes events already underway at its start.
        guard !event.isAllDay, !event.hasRecurrenceRules,
          first || (event.startDate?.timeIntervalSince1970 ?? -.infinity) * 1000 >= range.startDateMs,
          excluded.isEmpty || !excluded.contains(event.calendarItemIdentifier),
          let title = PalateCalendar.eligibleTitle(event)
        else { continue }
        rows[Data(title.utf8), default: []].append(event)
      }
      store = reader
      events = rows
      titles = Set(rows.keys)
    }

    func details(for selected: Set<Data>) throws -> [CalendarMatchingEvent] {
      var result: [CalendarMatchingEvent] = []
      for key in selected {
        guard let rows = events[key] else { continue }
        let title = String(decoding: key, as: UTF8.self)
        for event in rows {
          try Task.checkCancellation()
          guard let start = event.startDate, let end = event.endDate, start <= end,
            let record = PalateCalendar.record(event, title: title, start: start, end: end)
          else { continue }
          result.append(record)
        }
      }
      return result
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
    } operation: { index, _ in
      try ImportPage(ranges[index], first: index == 0, ids: ids, excluded: excluded)
    }
    let titles = pages.reduce(into: Set<Data>()) { $0.formUnion($1.titles) }
    let names = try await Self.titleNames(titles, progress: progress)
    let selected = Self.relevantTitles(names, guide: guide)
    guard !selected.isEmpty else { return [] }
    let details = try await read(count: pages.count, key: key) {
      progress(.readingDetails($0, pages.count))
    } operation: { index, _ in
      try await pages[index].details(for: selected)
    }
    return try Self.deduplicate(details.flatMap { $0 }.filter { $0.startDateMs <= end }, names: names)
  }
}
