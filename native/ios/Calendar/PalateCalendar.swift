import EventKit
import Foundation
import UIKit

actor PalateCalendar {
  static let shared = PalateCalendar()
  let events = EKEventStore()
  var revision = UUID()
  var matchesCache: (key: String, date: Date, value: [CalendarCandidate])?
  var nameIndex: (version: String, names: [String: [String]])?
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
        id: calendar.calendarIdentifier, title: calendar.title, source: calendar.source.title,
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
    revision = UUID()
    matchesCache = nil
  }

  var available: [EKCalendar] {
    events.calendars(for: .event).filter {
      $0.type != .birthday && $0.source.sourceType != .birthdays
    }
  }

  var selectedIDs: [String]? { UserDefaults.standard.stringArray(forKey: "selectedCalendarIds") }
  var context: String {
    revision.uuidString + (selectedIDs?.sorted().joined(separator: "|") ?? "*")
  }

  func records(start: Double, end: Double) -> [CalendarMatchingEvent] {
    let selection = selectedIDs.map(Set.init)
    let calendars = available.filter { selection?.contains($0.calendarIdentifier) ?? true }
    guard !calendars.isEmpty, start < end else { return [] }
    let predicate = events.predicateForEvents(
      withStart: Date(timeIntervalSince1970: start / 1000),
      end: Date(timeIntervalSince1970: end / 1000), calendars: calendars)
    return events.events(matching: predicate).compactMap { event in
      guard !event.isAllDay, event.recurrenceRules?.isEmpty ?? true, let title = event.title,
        event.notes?.contains("[Palate Export] Visit ID: ") != true
      else { return nil }
      let record = CalendarMatchingEvent(
        id: event.calendarItemIdentifier,
        title: title.trimmingCharacters(in: .whitespacesAndNewlines),
        notes: event.notes, location: event.location,
        startDateMs: (event.startDate.timeIntervalSince1970 * 1000).rounded(),
        endDateMs: (event.endDate.timeIntervalSince1970 * 1000).rounded(), isAllDay: false,
        calendarTitle: event.calendar.title)
      return CalendarMatchingEventEvaluator.isEligible(record) ? record : nil
    }
  }

  // This exact ordered JSON is both the matcher's input and its optimistic write guard.
  private static let suggestionSnapshotSQL = """
    (SELECT json_group_array(json_array(id,name)) FROM
     (SELECT m.id,m.name FROM visit_suggested_restaurants s JOIN michelin_restaurants m
      ON m.id=s.restaurantId WHERE s.visitId=v.id ORDER BY s.distance,s.rowid))
    """
  private static let currentSnapshotSQL = """
    v.id=? AND v.startTime=? AND v.endTime=? AND v.calendarEventId IS NULL
    AND NOT EXISTS(SELECT 1 FROM app_metadata WHERE key='calendar_export_intent:'||v.id)
    AND \(suggestionSnapshotSQL)=?
    """

  func enrich(store: PalateStore, requestPermission: Bool) async throws {
    if requestPermission, EKEventStore.authorizationStatus(for: .event) == .notDetermined {
      _ = try? await request()
    }
    guard Self.authorized else { return }
    try await reconcileExportsIfNeeded(store: store)
    let key = context
    let now = Date.now.timeIntervalSince1970 * 1000
    let snapshots = try await store.database.read { db in
      try db.rows(
        """
        SELECT v.id,v.startTime,v.endTime,
        \(Self.suggestionSnapshotSQL) AS suggestions
        FROM visits v WHERE calendarEventId IS NULL
        AND NOT EXISTS (SELECT 1 FROM app_metadata WHERE key='calendar_export_intent:'||v.id)
        AND NOT EXISTS (SELECT 1 FROM calendar_enrichment_attempts a WHERE a.visitId=v.id AND a.context=?
         AND a.startTime=v.startTime AND a.endTime=v.endTime AND a.checkedAt BETWEEN ? AND ?)
        ORDER BY v.startTime DESC,v.rowid
        """, [.text(key), .real(now - 86_400_000), .real(now)]
      ).compactMap { row -> (visit: CalendarMatchingVisit, suggestions: String)? in
        guard let id = row.string("id"), let start = row.double("startTime"),
          let end = row.double("endTime"), let suggestions = row.string("suggestions")
        else { return nil }
        let pairs = try JSONDecoder().decode([[String]].self, from: Data(suggestions.utf8))
        let visit = CalendarMatchingVisit(
          id: id, startTimeMs: start, endTimeMs: end,
          suggestedRestaurants: pairs.compactMap {
            $0.count == 2 ? CalendarMatchingRestaurant(id: $0[0], name: $0[1]) : nil
          })
        return (visit, suggestions)
      }
    }
    guard !snapshots.isEmpty else { return }
    let visits = snapshots.map(\.visit)
    var seen = Set<String>()
    let windows = try CalendarVisitEventQueryWindowPlanner.windows(
      visits: visits, bufferMilliseconds: 1_800_000, coalescingGapMilliseconds: 86_400_000)
    let candidates = windows.flatMap { records(start: $0.startDateMs, end: $0.endDateMs) }.filter {
      seen.insert($0.id).inserted
    }
    let matches = Dictionary(
      uniqueKeysWithValues: CalendarMatcher.matchEligibleEvents(
        visits: visits, events: candidates
      ).map {
        ($0.visitId, $0)
      })
    try Task.checkCancellation()
    guard context == key else { return }
    let linked = try await store.database.write { db in
      var linked = false
      for (visit, suggestions) in snapshots {
        let params: [SQLValue] = [
          .text(visit.id), .real(visit.startTimeMs), .real(visit.endTimeMs), .text(suggestions),
        ]
        if let match = matches[visit.id] {
          let updated = try db.rows(
            """
            UPDATE visits AS v SET calendarEventId=?,calendarEventTitle=?,calendarEventLocation=?,calendarEventIsAllDay=0,
            suggestedRestaurantId=COALESCE(?,suggestedRestaurantId),updatedAt=?
            WHERE \(Self.currentSnapshotSQL) RETURNING id
            """,
            [
              .text(match.event.id), .text(match.event.title),
              match.event.location.map(SQLValue.text) ?? .null,
              match.suggestedRestaurantId.map(SQLValue.text) ?? .null, .real(now),
            ] + params)
          linked = linked || !updated.isEmpty
        } else {
          try db.execute(
            """
            INSERT OR REPLACE INTO calendar_enrichment_attempts(visitId,context,startTime,endTime,checkedAt)
            SELECT v.id,?,v.startTime,v.endTime,? FROM visits AS v WHERE \(Self.currentSnapshotSQL)
            """, [.text(key), .real(now)] + params)
        }
      }
      return linked
    }
    if linked { await store.changed() }
  }
}
