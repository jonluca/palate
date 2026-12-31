import EventKit
import Foundation
import os
#if canImport(UIKit)
  import UIKit
#endif

actor PalateCalendar {
  static let shared = PalateCalendar()
  let events = EKEventStore()
  // Invalidation must also be visible synchronously inside the database transaction.
  private let revision = OSAllocatedUnfairLock(initialState: UUID())
  struct StaleEnrichment: LocalizedError {
    var errorDescription: String? { "The selected calendars changed or are unavailable. Try again." }
  }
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

  #if canImport(UIKit)
    func choices() -> [Choice] {
      guard Self.authorized else { return [] }
      let primary = events.defaultCalendarForNewEvents?.calendarIdentifier
      return available.map { calendar in
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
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
  #endif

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

  nonisolated func validateEnrichment(_ expected: String) throws {
    try Task.checkCancellation()
    guard context == expected, Self.authorized else { throw StaleEnrichment() }
  }

  // Input order resolves ties between equally good restaurant suggestions.
  private static let suggestionSnapshotSQL = """
    (SELECT json_group_array(json_object('id',id,'name',name)) FROM
     (SELECT m.id,m.name FROM visit_suggested_restaurants s JOIN michelin_restaurants m
      ON m.id=s.restaurantId WHERE s.visitId=v.id ORDER BY s.distance,s.rowid))
    """
  private static let currentVisitSQL = """
    v.id=? AND v.startTime=? AND v.endTime=? AND v.calendarEventId IS NULL
    AND NOT EXISTS(SELECT 1 FROM app_metadata WHERE key='calendar_export_intent:'||v.id)
    """

  private static func visitBindings(_ visit: CalendarMatchingVisit) -> [SQLValue] {
    [.text(visit.id), .real(visit.startTimeMs), .real(visit.endTimeMs)]
  }

  private static func recordMisses(
    _ visits: [CalendarMatchingVisit], context: String, at time: Double, in db: SQLiteConnection
  ) throws {
    let batchSize = 128
    for start in stride(from: 0, to: visits.count, by: batchSize) {
      try Task.checkCancellation()
      let batch = visits[start..<min(start + batchSize, visits.count)]
      let values = Array(repeating: "(?,?,?)", count: batch.count).joined(separator: ",")
      let parameters = batch.flatMap(Self.visitBindings) + [.text(context), .real(time)]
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

  typealias ReportProgress = @MainActor @Sendable (CalendarEnrichmentPlan.Progress) -> Void

  func enrich(
    store: PalateStore, requestPermission: Bool, progress: ReportProgress = { _ in }
  ) async throws {
    try Task.checkCancellation()
    if requestPermission, EKEventStore.authorizationStatus(for: .event) == .notDetermined {
      _ = try? await request()
    }
    guard Self.authorized else { return }
    try await reconcileExportsIfNeeded(store: store)
    // An EventKit change while reading invalidates the whole snapshot. Retry once
    // with the new selection, keeping the scan resumable if changes continue.
    for attempt in 0...1 {
      guard Self.authorized, Self.selectedIDs?.isEmpty != true else { return }
      do {
        try await link(store: store, key: context, progress: progress)
        return
      } catch is StaleEnrichment {
        if attempt == 1 { throw CancellationError() }
      }
    }
  }

  private func visitsNeedingEnrichment(store: PalateStore, key: String, now: Double) async throws
    -> [CalendarMatchingVisit]
  {
    // Fetch only the visit intervals before querying EventKit. Most old visits have no
    // overlapping event and their suggested restaurant names cannot affect that result.
    try await store.database.read { db in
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
        try Task.checkCancellation()
        guard let id = row.string("id"), let start = row.double("startTime"),
          let end = row.double("endTime")
        else { return }
        visits.append(.init(id: id, startTimeMs: start, endTimeMs: end))
      }
      return visits
    }
  }

  private func link(store: PalateStore, key: String, progress: ReportProgress) async throws {
    let now = Date.now.timeIntervalSince1970 * 1000
    let visits = try await visitsNeedingEnrichment(store: store, key: key, now: now)
    guard !visits.isEmpty else { return }
    let plan = try CalendarEnrichmentPlan(visits: visits)
    guard var matcher = try await matcher(for: plan, key: key, progress: progress) else { return }
    var misses: [CalendarMatchingVisit] = []
    var pending: [(CalendarMatchingVisit, String, CalendarVisitMatch)] = []
    let decoder = JSONDecoder()
    let pageSize = CalendarEnrichmentPlan.pageSize
    await progress(plan.matching(0))
    for start in stride(from: 0, to: visits.count, by: pageSize) {
      try validateEnrichment(key)
      let end = min(start + pageSize, visits.count)
      let possible = visits[start..<end].filter { visit in
        if matcher.overlaps(visit) { return true }
        misses.append(visit)
        return false
      }
      if !possible.isEmpty {
        // Keep a single SQLite read snapshot per page. Release the database
        // actor during ranking so foreground journal queries can proceed.
        let rows = try await store.database.read { db in
          try db.transaction(deferred: true) {
            try possible.compactMap { visit -> (CalendarMatchingVisit, String)? in
              try db.first(
                "SELECT \(Self.suggestionSnapshotSQL) suggestions FROM visits v WHERE \(Self.currentVisitSQL)",
                Self.visitBindings(visit)
              )?.string("suggestions").map { (visit, $0) }
            }
          }
        }
        for (var visit, json) in rows {
          try Task.checkCancellation()
          if json != "[]" {
            visit.suggestedRestaurants = try decoder.decode([CalendarMatchingRestaurant].self, from: Data(json.utf8))
          }
          if let match = matcher.match(visit) { pending.append((visit, json, match)) }
        }
      }
      await progress(plan.matching(end))
    }
    let matches = pending, missed = misses
    await progress(plan.saving)
    try validateEnrichment(key)
    let linked = try await store.database.write { db in
      try self.validateEnrichment(key)
      try Self.recordMisses(missed, context: key, at: now, in: db)
      var linked = false
      for (visit, snapshot, match) in matches {
        try Task.checkCancellation()
        try db.execute(
          """
          UPDATE visits AS v SET calendarEventId=?,calendarEventTitle=?,calendarEventLocation=?,calendarEventIsAllDay=0,
          suggestedRestaurantId=COALESCE(?,suggestedRestaurantId),updatedAt=?
          WHERE \(Self.currentVisitSQL) AND \(Self.suggestionSnapshotSQL)=?
          """,
          [
            .text(match.event.id), .text(match.event.title),
            match.event.location.map(SQLValue.text) ?? .null,
            match.suggestedRestaurantId.map(SQLValue.text) ?? .null, .real(now),
          ] + Self.visitBindings(visit) + [.text(snapshot)])
        linked = linked || db.changes > 0
      }
      try self.validateEnrichment(key)
      return linked
    }
    if linked { await store.changed() }
    await progress(CalendarEnrichmentPlan.finished)
  }
}
