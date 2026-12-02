import EventKit
import Foundation

extension PalateCalendar {
  private struct ExportIntent: Codable, Sendable {
    let visitID: String
    let calendarID: String
    let title: String
    let startMs: Double
    var eventID: String?

    var key: String { "calendar_export_intent:" + visitID }
    var marker: String { "[Palate Export] Visit ID: " + visitID }

    func adopting(_ event: EKEvent) -> Self {
      Self(
        visitID: visitID, calendarID: event.calendar.calendarIdentifier,
        title: event.title ?? title,
        startMs: startMs, eventID: event.calendarItemIdentifier)
    }

    func save(in db: SQLiteConnection) throws {
      let value = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
      try db.execute(
        "INSERT OR REPLACE INTO app_metadata(key,value) VALUES(?,?)", [.text(key), .text(value)])
    }

    func link(in db: SQLiteConnection) throws -> Bool {
      guard let eventID else { return false }
      let rows = try db.rows(
        """
        UPDATE visits SET calendarEventId=?,calendarEventTitle=?,exportedToCalendarId=?,updatedAt=?
        WHERE id=? AND (calendarEventId IS NULL OR calendarEventId=?) RETURNING id
        """,
        [
          .text(eventID), .text(title), .text(calendarID),
          .real(Date.now.timeIntervalSince1970 * 1000),
          .text(visitID), .text(eventID),
        ])
      guard !rows.isEmpty else {
        // If a visit disappeared or acquired another reservation while the calendar
        // was saving, retain this separate receipt so Remove Exported Events can undo it.
        try save(in: db)
        return false
      }
      try db.execute("DELETE FROM app_metadata WHERE key=?", [.text(key)])
      return true
    }
  }

  func reconcileExportsIfNeeded(store: PalateStore) async throws {
    guard !mutationInProgress, Self.authorized else { return }
    mutationInProgress = true
    defer { mutationInProgress = false }
    try await reconcileExports(store: store)
  }

  private func reconcileExports(store: PalateStore) async throws {
    let pending = try await store.database.read { db in
      try db.rows("SELECT value FROM app_metadata WHERE key GLOB 'calendar_export_intent:*'").map {
        row in
        guard let raw = row.string("value") else {
          throw StorageError("The saved calendar export could not be read.")
        }
        return try JSONDecoder().decode(ExportIntent.self, from: Data(raw.utf8))
      }
    }
    guard !pending.isEmpty else { return }
    let reader = EKEventStore()
    var found: [ExportIntent] = []
    var missing: [String] = []

    var needsMarker: [ExportIntent] = []
    for intent in pending {
      if let id = intent.eventID, let event = reader.calendarItem(withIdentifier: id) as? EKEvent {
        found.append(intent.adopting(event))
      } else {
        needsMarker.append(intent)
      }
    }
    // EventKit can change local identifiers after a full calendar sync. Query nearby
    // date ranges in batches and use the exact visit marker, including moved calendars.
    let day: Double = 86_400_000
    for (_, intents) in Dictionary(grouping: needsMarker, by: { floor($0.startMs / (28 * day)) }) {
      guard let first = intents.map(\.startMs).min(), let last = intents.map(\.startMs).max() else {
        continue
      }
      let predicate = reader.predicateForEvents(
        withStart: Date(timeIntervalSince1970: (first - day) / 1000),
        end: Date(timeIntervalSince1970: (last + day) / 1000), calendars: nil)
      var byMarker: [String: [EKEvent]] = [:]
      for event in reader.events(matching: predicate) {
        guard
          let marker = event.notes?.split(whereSeparator: \.isNewline).last(where: {
            $0.hasPrefix("[Palate Export] Visit ID: ")
          })
        else { continue }
        byMarker[String(marker), default: []].append(event)
      }
      for intent in intents {
        let candidates = byMarker[intent.marker] ?? []
        let original = candidates.filter { $0.calendar.calendarIdentifier == intent.calendarID }
        let preferred = original.isEmpty ? candidates : original
        if preferred.count == 1, let event = preferred.first {
          found.append(intent.adopting(event))
        } else if candidates.isEmpty, reader.calendar(withIdentifier: intent.calendarID) != nil {
          // The calendar is accessible and the staged write did not produce an event.
          missing.append(intent.key)
        }
        // An inaccessible destination or ambiguous copies remain pending.
      }
    }
    let resolved = found
    let absent = missing
    let changed = try await store.database.write { db in
      var changed = false
      for intent in resolved {
        if try intent.link(in: db) { changed = true }
      }
      for key in absent { try db.execute("DELETE FROM app_metadata WHERE key=?", [.text(key)]) }
      return changed || !absent.isEmpty
    }
    if changed {
      invalidate()
      await store.changed()
    }
  }

  func exportCounts(store: PalateStore) async throws -> (create: Int, remove: Int) {
    try await reconcileExportsIfNeeded(store: store)
    return try await store.database.read { db in
      let row = try db.rows(
        """
        SELECT (SELECT COUNT(*) FROM visits v WHERE status='confirmed' AND restaurantId IS NOT NULL
            AND calendarEventId IS NULL AND NOT EXISTS(SELECT 1 FROM app_metadata
            WHERE key='calendar_export_intent:'||v.id)) pending,
        (SELECT COUNT(*) FROM (
            SELECT calendarEventId FROM visits WHERE calendarEventId IS NOT NULL AND exportedToCalendarId IS NOT NULL
            UNION SELECT json_extract(value,'$.eventID') FROM app_metadata WHERE key GLOB 'calendar_export_intent:*'
            AND json_extract(value,'$.eventID') IS NOT NULL
        )) exported
        """
      ).first
      return (row?.int("pending") ?? 0, row?.int("exported") ?? 0)
    }
  }

  func export(to calendar: String?, store: PalateStore) async throws -> String {
    guard !mutationInProgress else { throw CocoaError(.userCancelled) }
    guard Self.authorized else {
      throw StorageError("Allow calendar access before exporting visits.")
    }
    mutationInProgress = true
    defer { mutationInProgress = false }
    try await reconcileExports(store: store)
    let message: String
    if let calendar {
      message = try await createExports(calendar: calendar, store: store)
    } else {
      message = try await removeExports(store: store)
    }
    invalidate()
    await store.changed()
    return message
  }

  private func createExports(calendar: String, store: PalateStore) async throws -> String {
    // Use a dedicated store for this staged batch. Read-only matching can continue
    // against the shared EventKit store during the two SQLite durability boundaries.
    let backend = CalendarEventKitMutationBackend(eventStore: EKEventStore())
    try backend.prepareCreateBatch(calendarID: calendar, timeZoneID: TimeZone.current.identifier)
    let requests = try await store.database.write {
      db -> [(CalendarExportMutation, ExportIntent)] in
      try db.rows(
        """
        SELECT v.id,r.name,v.startTime,v.endTime,r.address,v.notes FROM visits v JOIN restaurants r ON r.id=v.restaurantId
        WHERE v.status='confirmed' AND v.calendarEventId IS NULL
        AND NOT EXISTS(SELECT 1 FROM app_metadata WHERE key='calendar_export_intent:'||v.id)
        ORDER BY v.startTime DESC,v.id
        """
      ).compactMap { row in
        guard let id = row.string("id"), let name = row.string("name"),
          let start = row.double("startTime"),
          let end = row.double("endTime")
        else { return nil }
        let intent = ExportIntent(
          visitID: id, calendarID: calendar, title: name, startMs: start, eventID: nil)
        let notes = [row.string("notes").flatMap { $0.isEmpty ? nil : $0 }, intent.marker]
          .compactMap { $0 }
          .joined(separator: "\n\n")
        let request = CalendarExportMutation(
          requestID: id, title: name, startMs: start, endMs: end, location: row.string("address"),
          notes: notes)
        try intent.save(in: db)
        return (request, intent)
      }
    }
    var staged: [ExportIntent] = []
    var failed: [(key: String, message: String)] = []
    for (request, var intent) in requests {
      do {
        try request.validate()
        intent.eventID = try backend.createExportEvent(request)
        staged.append(intent)
      } catch { failed.append((intent.key, error.localizedDescription)) }
    }
    let receipts = staged
    let failures = failed
    do {
      // Preserve EventKit's identifier before commit so a moved or edited event can
      // also be adopted after a crash. Keep ambiguous commit outcomes for reconciliation.
      try await store.database.write { db in
        for intent in receipts { try intent.save(in: db) }
        for failure in failures {
          try db.execute("DELETE FROM app_metadata WHERE key=?", [.text(failure.key)])
        }
      }
      if !receipts.isEmpty { try backend.commitBatch() }
    } catch {
      backend.discardBatch()
      throw error
    }
    try await store.database.write { db in
      for intent in receipts { _ = try intent.link(in: db) }
    }
    return "\(receipts.count) calendar events created."
      + (failures.isEmpty ? "" : " \(failures.count) failed. \(failures[0].message)")
  }

  private func removeExports(store: PalateStore) async throws -> String {
    let requests = try await store.database.read { db in
      try db.rows(
        """
        SELECT eventID,min(startTime) startTime FROM (
        SELECT calendarEventId eventID,startTime FROM visits WHERE calendarEventId IS NOT NULL AND exportedToCalendarId IS NOT NULL
        UNION ALL SELECT json_extract(value,'$.eventID'),json_extract(value,'$.startMs')
        FROM app_metadata WHERE key GLOB 'calendar_export_intent:*' AND json_extract(value,'$.eventID') IS NOT NULL)
        GROUP BY eventID
        """
      ).compactMap { row -> CalendarDeleteMutation? in
        guard let id = row.string("eventID") else { return nil }
        return .init(
          requestID: id, eventID: id, instanceStartMs: row.double("startTime"), futureEvents: false)
      }
    }
    let executor = CalendarBatchMutationExecutor {
      CalendarEventKitMutationBackend(eventStore: EKEventStore())
    }
    let outcomes = try executor.deleteEvents(requests: requests)
    try await store.database.write { db in
      for outcome in outcomes where outcome.status == .deleted || outcome.status == .alreadyAbsent {
        try db.execute(
          """
          UPDATE visits SET calendarEventId=NULL,calendarEventTitle=NULL,calendarEventLocation=NULL,
          calendarEventIsAllDay=NULL,exportedToCalendarId=NULL,updatedAt=?
          WHERE calendarEventId=? AND exportedToCalendarId IS NOT NULL
          """, [.real(Date.now.timeIntervalSince1970 * 1000), .text(outcome.requestID)])
        try db.execute(
          "DELETE FROM app_metadata WHERE key GLOB 'calendar_export_intent:*' AND json_extract(value,'$.eventID')=?",
          [.text(outcome.requestID)])
      }
    }
    let failures = outcomes.filter { $0.errorCode != nil }
    return "\(outcomes.count-failures.count) calendar events removed."
      + (failures.isEmpty ? "" : " \(failures.count) failed. \(failures.first?.errorMessage ?? "")")
  }
}
