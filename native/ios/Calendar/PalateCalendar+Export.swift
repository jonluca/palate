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
    var marker: String { CalendarExport.marker(for: visitID) }

    func adopting(_ event: EKEvent) -> Self {
      Self(
        visitID: visitID, calendarID: event.calendar?.calendarIdentifier ?? calendarID,
        title: event.title ?? title,
        startMs: startMs, eventID: event.calendarItemIdentifier)
    }

    func save(in db: SQLiteConnection) throws {
      try db.execute(
        "INSERT OR REPLACE INTO app_metadata(key,value) VALUES(?,?)", [.text(key), .json(self)])
    }

    func link(in db: SQLiteConnection) throws -> Bool {
      guard let eventID else { return false }
      try db.execute(
        """
        UPDATE visits SET calendarEventId=?,calendarEventTitle=?,exportedToCalendarId=?,updatedAt=?
        WHERE id=? AND (calendarEventId IS NULL OR calendarEventId=?)
        """,
        [
          .text(eventID), .text(title), .text(calendarID),
          .real(Date.now.timeIntervalSince1970 * 1000),
          .text(visitID), .text(eventID),
        ])
      guard db.changes == 1 else {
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

  private static func markedEvents(_ events: [EKEvent]) -> [String: [EKEvent]] {
    var byMarker: [String: [EKEvent]] = [:]
    for event in events {
      let marker = event.notes?.split(whereSeparator: \.isNewline).last {
        $0.hasPrefix(CalendarExport.markerPrefix)
      }
      if let marker { byMarker[String(marker), default: []].append(event) }
    }
    return byMarker
  }

  private func resolve(_ pending: [ExportIntent]) -> (found: [ExportIntent], missing: [String]) {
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
      guard let first = intents.lazy.map(\.startMs).min(), let last = intents.lazy.map(\.startMs).max() else {
        continue
      }
      let predicate = reader.predicateForEvents(
        withStart: Date(timeIntervalSince1970: (first - day) / 1000),
        end: Date(timeIntervalSince1970: (last + day) / 1000), calendars: nil)
      let byMarker = Self.markedEvents(reader.events(matching: predicate))
      for intent in intents {
        let candidates = byMarker[intent.marker] ?? []
        let original = candidates.filter { $0.calendar?.calendarIdentifier == intent.calendarID }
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
    return (found, missing)
  }

  private func reconcileExports(store: PalateStore) async throws {
    let pending = try await store.database.read { db in
      let decoder = JSONDecoder()
      return try db.rows("SELECT value FROM app_metadata WHERE key GLOB 'calendar_export_intent:*'") { row in
        guard let raw = row.string("value") else {
          throw StorageError("The saved calendar export could not be read.")
        }
        return try decoder.decode(ExportIntent.self, from: Data(raw.utf8))
      }
    }
    guard !pending.isEmpty else { return }
    let (resolved, absent) = resolve(pending)
    let changed = try await store.database.write { db in
      var changed = false
      for intent in resolved {
        if try intent.link(in: db) { changed = true }
      }
      try Self.clearIntents(absent, in: db)
      return changed || !absent.isEmpty
    }
    if changed {
      invalidate()
      await store.changed()
    }
  }

  private static let exportedEventIDs = """
    SELECT calendarEventId eventID FROM visits
    WHERE calendarEventId IS NOT NULL AND exportedToCalendarId IS NOT NULL
    UNION SELECT json_extract(value,'$.eventID') FROM app_metadata
    WHERE key GLOB 'calendar_export_intent:*' AND json_extract(value,'$.eventID') IS NOT NULL
    """

  func exportCounts(store: PalateStore) async throws -> (create: Int, remove: Int) {
    try await reconcileExportsIfNeeded(store: store)
    return try await store.database.read { db in
      let row = try db.first(
        """
        SELECT (SELECT COUNT(*) FROM visits v WHERE status='confirmed' AND restaurantId IS NOT NULL
            AND calendarEventId IS NULL AND NOT EXISTS(SELECT 1 FROM app_metadata
            WHERE key='calendar_export_intent:'||v.id)) pending,
        (SELECT COUNT(*) FROM (\(Self.exportedEventIDs))) exported
        """
      )
      return (row?.int("pending") ?? 0, row?.int("exported") ?? 0)
    }
  }

  enum ExportAction {
    case create(calendarID: String)
    case remove
  }

  func export(_ action: ExportAction, store: PalateStore) async throws -> String {
    guard !mutationInProgress else { throw CocoaError(.userCancelled) }
    guard Self.authorized else {
      throw StorageError("Allow calendar access before exporting visits.")
    }
    mutationInProgress = true
    defer { mutationInProgress = false }
    try await reconcileExports(store: store)
    let message = switch action {
    case .create(let id): try await createExports(calendar: id, store: store)
    case .remove: try await removeExports(store: store)
    }
    invalidate()
    await store.changed()
    return message
  }

  private func createExports(calendar: String, store: PalateStore) async throws -> String {
    // Use a dedicated store for this staged batch. Read-only matching can continue
    // against the shared EventKit store during the two SQLite durability boundaries.
    let writer = EKEventStore()
    guard Self.authorized, let destination = writer.calendar(withIdentifier: calendar),
      destination.allowedEntityTypes.contains(.event), destination.allowsContentModifications
    else { throw StorageError("Select a writable calendar with full calendar access.") }
    let timeZone = TimeZone.current
    let requests = try await store.database.write { db -> [(CalendarExport, ExportIntent)] in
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
        let request = CalendarExport(
          visitID: id, title: name, startMs: start, endMs: end, location: row.string("address"),
          visitNotes: row.string("notes"))
        try intent.save(in: db)
        return (request, intent)
      }
    }
    var staged: [ExportIntent] = []
    var failed: [(key: String, message: String)] = []
    for (request, var intent) in requests {
      do {
        guard let interval = request.interval else { throw StorageError("Invalid visit dates.") }
        let event = EKEvent(eventStore: writer)
        event.calendar = destination
        event.title = request.title
        event.startDate = interval.start
        event.endDate = interval.end
        event.location = request.location
        event.notes = request.notes
        event.timeZone = timeZone
        event.isAllDay = false
        event.alarms = []
        event.recurrenceRules = nil
        event.availability = .notSupported
        try writer.save(event, span: .thisEvent, commit: false)
        intent.eventID = event.calendarItemIdentifier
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
        try Self.clearIntents(failures.map(\.key), in: db)
      }
      if !receipts.isEmpty { try writer.commit() }
    } catch {
      writer.reset()
      throw error
    }
    try await store.database.write { db in
      for intent in receipts { _ = try intent.link(in: db) }
    }
    return "\(receipts.count) calendar events created."
      + (failures.isEmpty ? "" : " \(failures.count) failed. \(failures[0].message)")
  }

  private static func clearIntents(_ keys: [String], in db: SQLiteConnection) throws {
    guard !keys.isEmpty else { return }
    try db.execute("DELETE FROM app_metadata WHERE key IN (SELECT value FROM json_each(?))", [.json(keys)])
  }

  static func exportedEvents(_ db: SQLiteConnection) throws -> [String] {
    // Exports are single events. EventKit truncates milliseconds and a merge can
    // move the visit start, so an occurrence lookup can miss a live export.
    try db.rows(exportedEventIDs) { row in
      guard let id = row.string("eventID") else { throw StorageError("Missing calendar event ID.") }
      return id
    }
  }

  private func removeExports(store: PalateStore) async throws -> String {
    let requests = try await store.database.read { try Self.exportedEvents($0) }
    let writer = EKEventStore()
    guard Self.authorized else { throw StorageError("Full calendar access is required.") }
    let result = CalendarRemoval(requests) { id in
      guard !id.isEmpty else { throw StorageError("Missing calendar event ID.") }
      guard let event = writer.calendarItem(withIdentifier: id) as? EKEvent else { return .absent }
      guard !event.hasRecurrenceRules, !event.isDetached else {
        throw StorageError("The event is now part of a series.")
      }
      try writer.remove(event, span: .thisEvent, commit: false)
      return .pending
    } commit: {
      try writer.commit()
    } discard: {
      writer.reset()
    }
    let removed = result.removed
    if !removed.isEmpty {
      let ids = try SQLValue.json(removed)
      try await store.database.write { db in
        try db.execute(
          """
          UPDATE visits SET calendarEventId=NULL,calendarEventTitle=NULL,calendarEventLocation=NULL,
          calendarEventIsAllDay=NULL,exportedToCalendarId=NULL,updatedAt=?
          WHERE calendarEventId IN (SELECT value FROM json_each(?)) AND exportedToCalendarId IS NOT NULL
          """, [JournalWrite.now, ids])
        try db.execute(
          """
          DELETE FROM app_metadata WHERE key GLOB 'calendar_export_intent:*'
          AND json_extract(value,'$.eventID') IN (SELECT value FROM json_each(?))
          """, [ids])
      }
    }
    let failures = result.failures
    return "\(removed.count) calendar events removed."
      + (failures.isEmpty ? "" : " \(failures.count) failed. \(failures[0])")
  }
}
