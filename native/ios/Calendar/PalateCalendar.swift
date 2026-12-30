import EventKit
import Foundation
import UIKit
import os

actor PalateCalendar {
  static let shared = PalateCalendar()
  let events = EKEventStore()
  // Invalidation must also be visible synchronously inside the database transaction.
  private let revision = OSAllocatedUnfairLock(initialState: UUID())
  private struct StaleEnrichment: Error {}
  var matchesCache: (key: String, date: Date, value: [CalendarCandidate])?
  var nameIndex: (key: Data, names: [String: [String]])?
  var mutationInProgress = false

  struct Choice: Identifiable, Sendable {
    let id: String
    let title: String
    let source: String
    let writable, primary: Bool
    let red, green, blue: Double
  }

  static var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

  func request() async throws -> Bool { try await events.requestFullAccessToEvents() }

  func choices() -> [Choice] {
    guard Self.authorized else { return [] }
    let primary = events.defaultCalendarForNewEvents?.calendarIdentifier
    return available.map { calendar in
      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      if let color = calendar.cgColor {
        UIColor(cgColor: color).getRed(&red, green: &green, blue: &blue, alpha: nil)
      }
      return Choice(
        id: calendar.calendarIdentifier, title: calendar.title, source: calendar.source?.title ?? "",
        writable: calendar.allowsContentModifications,
        primary: calendar.calendarIdentifier == primary,
        red: red, green: green, blue: blue)
    }
  }

  func resetJournal(store: PalateStore) async throws {
    guard !mutationInProgress else { throw StorageError("Wait for the calendar update to finish.") }
    mutationInProgress = true
    defer { mutationInProgress = false }
    invalidate()
    try await store.reset()
  }

  func invalidate() {
    revision.withLock { $0 = UUID() }
    matchesCache = nil
  }

  var available: [EKCalendar] {
    events.calendars(for: .event).filter {
      $0.type != .birthday && $0.source?.sourceType != .birthdays
    }
  }

  static var selectedIDs: Set<String>? {
    get { UserDefaults.standard.stringArray(forKey: "selectedCalendarIds").map(Set.init) }
    set {
      UserDefaults.standard.set(newValue.map { $0.sorted() }, forKey: "selectedCalendarIds")
      Task { await shared.invalidate() }
    }
  }

  nonisolated var context: String {
    revision.withLock { $0.uuidString } + (Self.selectedIDs?.sorted().joined(separator: "|") ?? "*")
  }

  private nonisolated func validateEnrichment(_ expected: String) throws {
    try Task.checkCancellation()
    guard context == expected, Self.authorized else { throw StaleEnrichment() }
  }

  private var selectedCalendars: [EKCalendar] {
    let selection = Self.selectedIDs
    return available.filter { selection?.contains($0.calendarIdentifier) ?? true }
  }

  private func rawEvents(start: Double, end: Double, calendars: [EKCalendar]) -> [EKEvent] {
    guard !calendars.isEmpty, start < end else { return [] }
    let predicate = events.predicateForEvents(
      withStart: Date(timeIntervalSince1970: start / 1000),
      end: Date(timeIntervalSince1970: end / 1000), calendars: calendars)
    return events.events(matching: predicate)
  }

  func records(start: Double, end: Double) -> [CalendarMatchingEvent] {
    rawEvents(start: start, end: end, calendars: selectedCalendars).compactMap(Self.record)
  }

  private static func record(_ event: EKEvent) -> CalendarMatchingEvent? {
    guard !event.isAllDay, event.recurrenceRules?.isEmpty ?? true, let title = event.title,
      let start = event.startDate, let end = event.endDate, start <= end,
      let calendar = event.calendar
    else { return nil }
    let notes = event.notes
    guard notes?.contains("[Palate Export] Visit ID: ") != true else { return nil }
    let record = CalendarMatchingEvent(
      id: event.calendarItemIdentifier,
      title: title.trimmingCharacters(in: .whitespacesAndNewlines),
      notes: notes, location: event.location,
      startDateMs: (start.timeIntervalSince1970 * 1000).rounded(),
      endDateMs: (end.timeIntervalSince1970 * 1000).rounded(), isAllDay: false,
      calendarTitle: calendar.title)
    return CalendarMatchingEventEvaluator.isEligible(record) ? record : nil
  }

  private struct Intervals {
    typealias Interval = (start: Double, end: Double)
    let merged: [Interval]
    init(_ intervals: [Interval]) {
      var result: [Interval] = []
      for interval in intervals.sorted(by: { $0.start < $1.start }) {
        if let previous = result.last, interval.start < previous.end {
          if interval.end > previous.end { result[result.count - 1].end = interval.end }
        } else {
          result.append(interval)
        }
      }
      merged = result
    }
    func overlaps(start: Double, end: Double) -> Bool {
      var low = 0
      var high = merged.count
      while low < high {
        let mid = low + (high - low) / 2
        if merged[mid].end <= start { low = mid + 1 } else { high = mid }
      }
      return low < merged.count && merged[low].start < end
    }
  }

  // Input order resolves ties between equally good restaurant suggestions.
  private static let suggestionSnapshotSQL = """
    (SELECT json_group_array(json_array(id,name)) FROM
     (SELECT m.id,m.name FROM visit_suggested_restaurants s JOIN michelin_restaurants m
      ON m.id=s.restaurantId WHERE s.visitId=v.id ORDER BY s.distance,s.rowid))
    """
  private static let currentVisitSQL = """
    v.id=? AND v.startTime=? AND v.endTime=? AND v.calendarEventId IS NULL
    AND NOT EXISTS(SELECT 1 FROM app_metadata WHERE key='calendar_export_intent:'||v.id)
    """

  private static func recordMisses(
    _ visits: [CalendarMatchingVisit], context: String, at time: Double, in db: SQLiteConnection
  ) throws {
    let batchSize = 128
    for start in stride(from: 0, to: visits.count, by: batchSize) {
      try Task.checkCancellation()
      let batch = visits[start..<min(start + batchSize, visits.count)]
      let values = Array(repeating: "(?,?,?)", count: batch.count).joined(separator: ",")
      var parameters: [SQLValue] = []
      parameters.reserveCapacity(batch.count * 3 + 2)
      for visit in batch {
        parameters.append(contentsOf: [
          .text(visit.id), .real(visit.startTimeMs), .real(visit.endTimeMs),
        ])
      }
      parameters.append(contentsOf: [.text(context), .real(time)])
      try db.execute(
        """
        WITH missed(id,startTime,endTime) AS (VALUES \(values))
        INSERT OR REPLACE INTO calendar_enrichment_attempts(visitId,context,startTime,endTime,checkedAt)
        SELECT v.id,?,v.startTime,v.endTime,? FROM missed JOIN visits v ON v.id=missed.id
          AND v.startTime=missed.startTime AND v.endTime=missed.endTime
        WHERE v.calendarEventId IS NULL
          AND NOT EXISTS(SELECT 1 FROM app_metadata WHERE key='calendar_export_intent:'||v.id)
        """, parameters)
    }
  }

  func enrich(store: PalateStore, requestPermission: Bool) async throws {
    if requestPermission, EKEventStore.authorizationStatus(for: .event) == .notDetermined {
      _ = try? await request()
    }
    guard Self.authorized else { return }
    try await reconcileExportsIfNeeded(store: store)
    let key = context
    let now = Date.now.timeIntervalSince1970 * 1000
    // Fetch only the visit intervals before querying EventKit. Most old visits have no
    // overlapping event and their suggested restaurant names cannot affect that result.
    let visits = try await store.database.read { db in
      var visits: [CalendarMatchingVisit] = []
      try db.forEach(
        """
        SELECT v.id,v.startTime,v.endTime FROM visits v WHERE calendarEventId IS NULL
        AND NOT EXISTS (SELECT 1 FROM app_metadata WHERE key='calendar_export_intent:'||v.id)
        AND NOT EXISTS (SELECT 1 FROM calendar_enrichment_attempts a WHERE a.visitId=v.id AND a.context=?
         AND a.startTime=v.startTime AND a.endTime=v.endTime AND a.checkedAt BETWEEN ? AND ?)
        ORDER BY v.startTime DESC,v.rowid
        """, [.text(key), .real(now - 86_400_000), .real(now)]
      ) { row in
        guard let id = row.string("id"), let start = row.double("startTime"),
          let end = row.double("endTime")
        else { return }
        visits.append(.init(id: id, startTimeMs: start, endTimeMs: end, suggestedRestaurants: []))
      }
      return visits
    }
    guard !visits.isEmpty else { return }
    let buffer = 1_800_000.0
    let windows = try CalendarVisitEventQueryWindowPlanner.windows(
      visits: visits, bufferMilliseconds: buffer, coalescingGapMilliseconds: 86_400_000)
    let calendars = selectedCalendars
    var seen = Set<String>()
    var candidates: [CalendarMatchingEvent] = []
    for window in windows {
      try Task.checkCancellation()
      let raw = rawEvents(start: window.startDateMs, end: window.endDateMs, calendars: calendars)
      // With one fetch, materialize only IDs that could overlap. With multiple fetches an
      // earlier non-overlapping occurrence of the same ID still determines the winner.
      let possibleIDs: Set<String>?
      if windows.count == 1 {
        let visitTimes = Intervals(visits.map { ($0.startTimeMs, $0.endTimeMs) })
        possibleIDs = Set(
          raw.compactMap { event -> String? in
            guard !event.isAllDay, let start = event.startDate, let end = event.endDate,
              visitTimes.overlaps(
                start: (start.timeIntervalSince1970 * 1000).rounded() - buffer,
                end: (end.timeIntervalSince1970 * 1000).rounded() + buffer)
            else { return nil }
            return event.calendarItemIdentifier
          })
      } else {
        possibleIDs = nil
      }
      for event in raw {
        guard possibleIDs?.contains(event.calendarItemIdentifier) ?? true,
          let record = Self.record(event), seen.insert(record.id).inserted
        else { continue }
        candidates.append(record)
      }
    }
    let matcher = CalendarMatcher(events: candidates, buffer: buffer, eligible: true)
    try Task.checkCancellation()
    guard context == key else { return }
    var possible: [CalendarMatchingVisit] = []
    var misses: [CalendarMatchingVisit] = []
    for visit in visits {
      if matcher.overlaps(visit) {
        possible.append(visit)
      } else {
        misses.append(visit)
      }
    }
    let missed = misses
    var detailed: [CalendarMatchingVisit] = []
    var snapshots: [Data: (CalendarMatchingVisit, String)] = [:]
    // Yield the journal actor between batches. Restaurant matching and JSON decoding
    // belong on the calendar actor, so a foreground journal read can proceed during ranking.
    let decoder = JSONDecoder()
    for start in stride(from: 0, to: possible.count, by: 128) {
      try Task.checkCancellation()
      let page = possible[start..<min(start + 128, possible.count)]
      let rows = try await store.database.read { db in
        try page.compactMap { visit -> (CalendarMatchingVisit, String)? in
          let params: [SQLValue] = [
            .text(visit.id), .real(visit.startTimeMs), .real(visit.endTimeMs),
          ]
          guard
            let json = try db.first(
              "SELECT \(Self.suggestionSnapshotSQL) suggestions FROM visits v WHERE \(Self.currentVisitSQL)",
              params
            )?.string("suggestions")
          else { return nil }
          return (visit, json)
        }
      }
      for (visit, json) in rows {
        let pairs = try decoder.decode([[String]].self, from: Data(json.utf8))
        detailed.append(
          .init(
            id: visit.id, startTimeMs: visit.startTimeMs, endTimeMs: visit.endTimeMs,
            suggestedRestaurants: pairs.compactMap {
              $0.count == 2 ? .init(id: $0[0], name: $0[1]) : nil
            }))
        snapshots[Data(visit.id.utf8)] = (visit, json)
      }
    }
    let matches = matcher.matches(detailed)
    let expected = snapshots
    try Task.checkCancellation()
    do {
      let linked = try await store.database.write { db in
        try self.validateEnrichment(key)
        try Self.recordMisses(missed, context: key, at: now, in: db)
        var linked = false
        for (index, match) in matches.enumerated() {
          if index.isMultiple(of: 128) { try Task.checkCancellation() }
          guard let (visit, snapshot) = expected[Data(match.visitId.utf8)] else { continue }
          try db.execute(
            """
            UPDATE visits AS v SET calendarEventId=?,calendarEventTitle=?,calendarEventLocation=?,calendarEventIsAllDay=0,
            suggestedRestaurantId=COALESCE(?,suggestedRestaurantId),updatedAt=?
            WHERE \(Self.currentVisitSQL) AND \(Self.suggestionSnapshotSQL)=?
            """,
            [
              .text(match.event.id), .text(match.event.title),
              match.event.location.map(SQLValue.text) ?? .null,
              match.suggestedRestaurantId.map(SQLValue.text) ?? .null, .real(now), .text(visit.id),
              .real(visit.startTimeMs), .real(visit.endTimeMs), .text(snapshot),
            ])
          linked = linked || db.changes > 0
        }
        try self.validateEnrichment(key)
        return linked
      }
      if linked { await store.changed() }
    } catch is StaleEnrichment { return }
  }
}
